import CryptoKit
import Darwin
import Foundation
import UniformTypeIdentifiers

// Shared with hostless tests. Only external changes and the attachment writer
// request layout. Gesture samples never mark the text dirty.
struct StampReflow {
    var suspended = false
    var pending = false
    var ticket: UUID?

    mutating func enqueue() -> UUID? {
        pending = true
        guard !suspended, ticket == nil else { return nil }
        ticket = UUID()
        return ticket
    }

    mutating func take(ready: Bool) -> Bool {
        guard pending, !suspended, ready else { return false }
        pending = false
        ticket = nil
        return true
    }
}

// A valid transparent PDF remains viewable by attachment-only clients.
// Placement belongs to the existing LWW attachment record, never the source photo.
struct DiaryStamp: Equatable {
    static let enabled = true
    enum Partition: Int { case ordinary, locked, vault }
    static func sources(_ rows: [Entry],account: Int,blocked: Set<String>,partition: Partition) -> [Entry] {
        let latest: [Entry]
        if partition == .ordinary {
            latest = BearyPeopleExposurePolicy.visibleEntries(rows,blockedIds: blocked)
        } else {
            let groups = Dictionary(grouping: rows,by: { $0.id ?? "" })
            latest = groups.compactMap { id, copies -> Entry? in
                guard !id.isEmpty, !blocked.contains(id),
                      let row = copies.max(by: { ($0.updatedAt ?? 0) < ($1.updatedAt ?? 0) }),
                      copies.filter({ ($0.updatedAt ?? 0) == (row.updatedAt ?? 0) }).count == 1,
                      partition == .vault ? row.isArchived : (row.isFaceLocked && !row.isArchived) else { return nil }
                return row
            }
        }
        return latest.filter { $0.authorId == account && $0.isMine != false && !$0.isSample && !$0.isPlaceholder }
            .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
    }
    static let prefix = "BearySticker1_"
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var angle: CGFloat
    var z: Int
    var name: String {
        let parts = [x,y,width,angle].map { String(Int(($0 * 10000).rounded())) }
        return Self.prefix + (parts + [String(z)]).joined(separator: "_") + ".pdf"
    }
    static func decode(_ name: String) -> Self? {
        guard name.hasPrefix(prefix), name.hasSuffix(".pdf"), name.utf8.count < 100 else { return nil }
        let fields = name.dropFirst(prefix.count).dropLast(4).split(separator: "_", omittingEmptySubsequences: false)
        let a = fields.compactMap { Int($0) }
        guard fields.count == 5, a.count == 5, (0...10000).contains(a[0]),
              (0...1000000000).contains(a[1]), (800...8500).contains(a[2]),
              (-31416...31416).contains(a[3]), (0...1000000000).contains(a[4]) else { return nil }
        return Self(x: CGFloat(a[0])/10000, y: CGFloat(a[1])/10000,
                    width: CGFloat(a[2])/10000, angle: CGFloat(a[3])/10000, z: a[4])
    }
}

extension BearyDiaryAttachment {
    func isPoseUpdate(from old: Self) -> Bool {
        guard old.diaryStamp != nil, diaryStamp != nil, let hash = contentHash, !hash.isEmpty,
              let time = updatedAt, time > (old.updatedAt ?? 0) else { return false }
        var baseline = self
        baseline.fileName = old.fileName
        baseline.updatedAt = old.updatedAt
        return baseline == old
    }
    var diaryStamp: DiaryStamp? { DiaryStamp.decode(fileName) }
}

// ===== 日记文件附件（2026-12-08 Li 定做；2026-12-20 严重3 接同步）=====
// 同步（2026-12-20）：独立 EntryAttachment 记录＋字节内容寻址
// 媒体腿（iCloud CKAsset／LAN 媒体会话按哈希），附件墓碑永不
// 清理；大附件只同步条显进度（附件腿在途即同步中），不弹窗
// 不加文案。只留本机篇附件不外发，暗格篇随篇同步。
// - 草稿和编辑检查点共享 beary_draft_attachments_-1/。文件可先于元数据落盘，
//   普通草稿恢复时不能按引用差集删除附件。
// - 发布成功后：文件搬进日记附件目录（beary_entry_attachments_<uid>/<entryId>/），
//   元数据写同目录 meta.json；详情页只读这里。
// - 编辑保存后：按编辑器终态重写 meta.json（新增的从草稿目录搬过来，
//   删掉的连文件一起删）；回收站彻底删除时整目录删掉。
// 容量口径：免费单份 ≤10MB（编辑器门，见 BearyPlusGate.freeAttachmentMaxBytes），
// 无合计上限（2026-12-13 Plus 阶段3修支C：定版只单份 10MB，旧合计 100MB
// 上限拆除，存量不删）；Plus 单份不限。
// 约束：部署目标 iOS 16、Swift 5——只用闭包回调，不用 async/await。

/// 单个文件附件（Codable：草稿 JSON 与 entry meta.json 共用）。
struct BearyDiaryAttachment: Codable, Equatable {
    /// 行内去重与删除键。
    var id: String
    /// 原始显示名（用户选的文件名，展示用）。
    var fileName: String
    /// 磁盘文件名（UUID + 原扩展名小写，与 fileName 脱钩防重名串文件）。
    var storedName: String
    /// 字节数（入库时实测，不信任 picker 元数据）。
    var size: Int
    /// MIME（UTType 推导；nil=未知，预览时按扩展名回落）。
    var mimeType: String?
    /// 字节 sha256（同步内容寻址；旧 meta 缺失，迁移播种补）。
    var contentHash: String? = nil
    /// 最后改动毫秒（同步 LWW；旧 meta 缺失，播种取文件 mtime）。
    var updatedAt: Int64? = nil

    /// 显示名：fileName 空白时回退磁盘名，不显空白行（N103）。
    var displayName: String { fileName.nonBlank ?? storedName.nonBlank ?? id }
}

/// Immutable local file receipt for editor preparation. The caller owns the
/// existing original clear ticket; this type never captures one or publishes
/// anything. Large reads/copies happen in private temporary storage.
final class BearyEditorPreparedFile {
    enum Stamp: Equatable, Codable {
        case absent
        case present(device: UInt64, inode: UInt64, mode: UInt16, bytes: Int64,
                     modifiedSeconds: Int, modifiedNanoseconds: Int,
                     changedSeconds: Int, changedNanoseconds: Int)
    }

    static func stamp(_ url: URL) -> Stamp? {
        guard url.isFileURL else { return nil }
        var info = stat()
        let result = url.path.withCString { Darwin.lstat($0, &info) }
        guard result == 0 else { return errno == ENOENT ? .absent : nil }
        let kind = info.st_mode & mode_t(S_IFMT)
        guard kind == mode_t(S_IFREG) || kind == mode_t(S_IFDIR) else { return nil }
        return .present(device: UInt64(info.st_dev), inode: UInt64(info.st_ino),
            mode: UInt16(info.st_mode), bytes: info.st_size,
            modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec,
            changedSeconds: info.st_ctimespec.tv_sec, changedNanoseconds: info.st_ctimespec.tv_nsec)
    }

    let source: URL
    let sourceStamp: Stamp
    let target: URL
    let targetStamp: Stamp
    let hash: String
    let bytes: Int64
    let temporary: URL?
    let temporaryStamp: Stamp?

    private init(source: URL, sourceStamp: Stamp, target: URL, targetStamp: Stamp,
                 hash: String, bytes: Int64, temporary: URL?, temporaryStamp: Stamp?) {
        self.source = source
        self.sourceStamp = sourceStamp
        self.target = target
        self.targetStamp = targetStamp
        self.hash = hash
        self.bytes = bytes
        self.temporary = temporary
        self.temporaryStamp = temporaryStamp
    }

    // A failed rollback can leave the only previous bytes in the swap slot.
    private var keepRecoveryFile = false

    deinit {
        if !keepRecoveryFile, let temporary,
           case let .present(d,i,_,_,_,_,_,_)? = Self.stamp(temporary),
           case let .present(dd,ii,_,_,_,_,_,_)? = temporaryStamp,
           d == dd && i == ii { _ = Darwin.unlink(temporary.path) }
    }

    static func hashFile(_ url: URL, isCurrent: () -> Bool, output: FileHandle? = nil) -> String? {
        guard isCurrent(), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        do {
            while isCurrent() {
                guard let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty else {
                    return isCurrent() ? hash.finalize().map { String(format: "%02x", $0) }.joined() : nil
                }
                hash.update(data: chunk)
                try output?.write(contentsOf: chunk)
            }
        } catch { return nil }
        return nil
    }

    static func prepare(source: URL, target: URL, allowReplacement: Bool,
                        stageBesideTarget: Bool = false, forceSwap: Bool = false,
                        beforeSync: (FileHandle) throws -> Void = { _ in },
                        isCurrent: () -> Bool) -> BearyEditorPreparedFile? {
        guard isCurrent(), let sourceStamp = stamp(source),
              case .present(_, _, let mode, let bytes, _, _, _, _) = sourceStamp,
              mode & UInt16(S_IFMT) == UInt16(S_IFREG),
              let targetStamp = stamp(target) else { return nil }
        if case .present(_, _, let mode, _, _, _, _, _) = targetStamp,
           mode & UInt16(S_IFMT) != UInt16(S_IFREG) { return nil }
        let temporary = stageBesideTarget
            ? target.deletingLastPathComponent().appendingPathComponent(".restore-" + UUID().uuidString)
            : BearyPaths.temporary.appendingPathComponent("beary-editor-" + UUID().uuidString)
        guard stamp(temporary) == .absent,
              FileManager.default.createFile(atPath: temporary.path, contents: nil) else { return nil }
        guard let output = try? FileHandle(forWritingTo: temporary) else {
            try? FileManager.default.removeItem(at: temporary)
            return nil
        }
        var retained = false
        defer {
            try? output.close()
            if !retained { try? FileManager.default.removeItem(at: temporary) }
        }
        guard let hash = hashFile(source, isCurrent: isCurrent, output: output) else { return nil }
        do {
            if stageBesideTarget {
                try beforeSync(output)
                try output.synchronize()
            }
            try output.close()
        } catch { return nil }
        guard stamp(source) == sourceStamp, let temporaryStamp = stamp(temporary),
              case .present(_, _, _, let copied, _, _, _, _) = temporaryStamp,
              copied == bytes, hashFile(temporary, isCurrent: isCurrent) == hash,
              stamp(temporary) == temporaryStamp else { return nil }
        if source == target || (!forceSwap && targetStamp != .absent && hashFile(target, isCurrent: isCurrent) == hash) {
            guard isCurrent(), stamp(target) == targetStamp else { return nil }
            return BearyEditorPreparedFile(source: source, sourceStamp: sourceStamp, target: target,
                targetStamp: targetStamp, hash: hash, bytes: bytes, temporary: nil, temporaryStamp: nil)
        }
        guard isCurrent(), stamp(target) == targetStamp,
              targetStamp == .absent || allowReplacement else { return nil }
        retained = true
        return BearyEditorPreparedFile(source: source, sourceStamp: sourceStamp, target: target,
            targetStamp: targetStamp, hash: hash, bytes: bytes, temporary: temporary, temporaryStamp: temporaryStamp)
    }

    func isUnchanged() -> Bool {
        Self.stamp(source) == sourceStamp && Self.stamp(target) == targetStamp
            && temporary.map { Self.stamp($0) == temporaryStamp } != false
    }

    // Permit system aliases above the application container, never links inside it.
    static func safeRestorePath(_ url: URL) -> Bool {
        guard url.isFileURL, !url.path.contains("\0"),
              !url.pathComponents.contains(".."), !url.pathComponents.contains(".") else { return false }
        var cursor = url
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        while cursor.path != "/" {
            if cursor.lastPathComponent == (home as NSString).lastPathComponent,
               cursor.resolvingSymlinksInPath().path == home { return true }
            guard stamp(cursor) != nil else { return false }
            cursor.deleteLastPathComponent()
        }
        return false
    }

    static func prepareRestore(source: URL, target: URL, forceSwap: Bool = false,
                               beforeSync: (FileHandle) throws -> Void = { _ in },
                               isCurrent: () -> Bool) -> BearyEditorPreparedFile? {
        guard isCurrent(), source != target, safeRestorePath(source), safeRestorePath(target),
              let before = stamp(target) else { return nil }
        do { try FileManager.ensureDirectory(at: target.deletingLastPathComponent()) }
        catch { return nil }
        guard safeRestorePath(target), stamp(target) == before,
              let plan = prepare(source: source, target: target, allowReplacement: true,
                                 stageBesideTarget: true, forceSwap: forceSwap, beforeSync: beforeSync, isCurrent: isCurrent),
              plan.targetStamp == before, plan.bytes > 0 else { return nil }
        return plan
    }

    // Stage outside the entry directory so preparation cannot change its stamp.
    // The new manifest itself is the swap slot. finishRestore owns its lifetime.
    static func prepareEditIndex(_ data: Data, target: URL, prior: Stamp) -> BearyEditorPreparedFile? {
        let slot = BearyPaths.temporary.appendingPathComponent("beary-editor-" + UUID().uuidString)
        guard safeRestorePath(target), safeRestorePath(slot), stamp(slot) == .absent,
              stamp(target) == prior else { return nil }
        if case .present(_, _, let mode, _, _, _, _, _) = prior,
           mode & UInt16(S_IFMT) != UInt16(S_IFREG) { return nil }
        do { try data.writeAtomically(to: slot) } catch { return nil }
        guard let staged = stamp(slot), staged != .absent,
              slot.isFileURL, FileManager.default.contents(atPath: slot.path) == data else {
            try? FileManager.default.removeItem(at: slot)
            return nil
        }
        return BearyEditorPreparedFile(source: slot, sourceStamp: staged, target: target,
            targetStamp: prior, hash: BearyCrypto.sha256Hex(data), bytes: Int64(data.count),
            temporary: slot, temporaryStamp: staged)
    }

    private var installedPair: (Stamp, Stamp)?

    func installRestore(isCurrent: () -> Bool) -> Bool {
        guard Self.safeRestorePath(source), Self.safeRestorePath(target),
              installedPair == nil, isCurrent(), isUnchanged() else { return false }
        guard let temporary else { return true }
        let replacing = targetStamp != .absent
        if replacing {
            guard renamex_np(temporary.path, target.path, UInt32(RENAME_SWAP)) == 0 else { return false }
            keepRecoveryFile = true
        } else {
            guard Darwin.link(temporary.path, target.path) == 0 else { return false }
            keepRecoveryFile = true
        }
        func sameFile(_ current: Stamp?, _ expected: Stamp?) -> Bool {
            guard case let .present(d, i, m, b, s, n, _, _)? = current,
                  case let .present(dd, ii, mm, bb, ss, nn, _, _)? = expected else { return false }
            return d == dd && i == ii && m == mm && b == bb && s == ss && n == nn
        }
        guard let installed = Self.stamp(target), let slot = Self.stamp(temporary),
              sameFile(installed, temporaryStamp),
              sameFile(slot, replacing ? targetStamp : temporaryStamp) else { return false }
        installedPair = (installed, slot)
        return true
    }

    var restoreIntact: Bool {
        guard let temporary else { return isUnchanged() }
        guard let pair = installedPair else { return false }
        return Self.stamp(target) == pair.0 && Self.stamp(temporary) == pair.1
    }

    // The original mutation claim drains before local clear. Only undo our
    // exact installed inode pair. Retain the old slot on ambiguous failure.
    @discardableResult
    func finishRestore(commit: Bool) -> Bool {
        guard let temporary, installedPair != nil else { return !keepRecoveryFile }
        guard Self.safeRestorePath(target), restoreIntact else { return false }
        if !commit {
            if targetStamp == .absent {
                guard Darwin.unlink(target.path) == 0 else { return false }
            } else {
                guard renamex_np(temporary.path, target.path, UInt32(RENAME_SWAP)) == 0 else { return false }
            }
        }
        if commit && targetStamp != .absent {
            guard Darwin.unlink(temporary.path) == 0 else { return false }
        }
        installedPair = nil
        keepRecoveryFile = false
        return true
    }

    func installIndexedRestore(meta: URL, prior: Stamp, isCurrent: () -> Bool) -> Bool {
        installRestore { isCurrent() && Self.stamp(meta) == prior }
    }

    // A conflict copy owns a new destination only. The final link cannot
    // replace a file created concurrently; retries can reuse exact bytes.
    func installConflictCopy() -> Bool {
        guard isUnchanged() else { return false }
        guard let temporary else { return true }
        guard targetStamp == .absent else { return false }
        do { try FileManager.ensureDirectory(at: target.deletingLastPathComponent()) }
        catch { return false }
        return Darwin.link(temporary.path, target.path) == 0
    }

    /// Strict final install: no hash, copy, or network under the clear claim.
    func install() -> Bool {
        guard isUnchanged() else { return false }
        guard let temporary else { return true }
        do {
            try FileManager.ensureDirectory(at: target.deletingLastPathComponent())
            try FileManager.replaceItemOrMove(at: temporary, to: target)
            return true
        } catch { return false }
    }
}

enum BearyDiaryAttachmentStore {

    /// meta 读-改-写串行锁（专家审计 09 一般1／14 N1）：
    /// 编辑保存（主线程 commitEditAttachments）与同步 apply
    /// （同步队列 applyRemoteAttachments）此前无锁并发，同步
    /// 拿旧快照合并写回会盖掉刚加的附件 meta，反之复活已删
    /// 项。递归锁：apply 内调 syncRecords/entryAttachments/
    /// writeMetaDirect、delete 内调 entryAttachments 记墓碑，
    /// 同线程重入不死锁；墓碑表另有 tombstoneLock，锁序恒
    /// metaLock → tombstoneLock，不反向嵌套。
    private static let metaLock = NSRecursiveLock()

    /// 免费本地单文件硬顶 100MB（编辑器另有免费单份 10MB 门；本顶只作
    /// store 层兜底，无合计上限）。
    static let maxSingleFileBytes: Int64 = 100 * 1024 * 1024

    /// 容量判定（纯逻辑）：Plus 不限；免费只看单文件硬顶，附件合计
    /// 不设上限（定版只单份 10MB，编辑器门在 BearyComposerMedia）。
    static func isWithinQuota(size: Int64, isPlus: Bool) -> Bool {
        if isPlus { return size > 0 }
        return size > 0 && size <= maxSingleFileBytes
    }

    /// 允许的文档扩展名（小写；图片走照片入口、音频走语音路，不进这里）。
    static let allowedExtensions: [String] = [
        "pdf", "txt", "rtf", "md",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx",
        "pages", "numbers", "keynote", "csv",
    ]

    /// 系统文件选择器用的类型列（扩展名解析不到的丢弃，不放宽成 data）。
    static func pickerContentTypes() -> [UTType] {
        allowedExtensions.compactMap { UTType(filenameExtension: $0) }
    }

    /// 扩展名是否允许（大小写不敏感；无扩展名不允许）。
    static func isAllowedExtension(_ fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return !ext.isEmpty && allowedExtensions.contains(ext)
    }

    /// 扩展名对应的 MIME（UTType 推导；推导不到为 nil）。
    static func mimeType(forFileName fileName: String) -> String? {
        let ext = (fileName as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return nil }
        return type.preferredMIMEType
    }

    // MARK: - 目录

    static let draftDirectoryName = "beary_draft_attachments"
    static let entryDirectoryName = "beary_entry_attachments"

    /// 草稿附件目录（单桶恒本地桶；nil 账号同归本地桶，不再恒失败）。
    static func draftDirectory(forAccount accountId: Int?, createDirectory: Bool = true) -> URL? {
        _ = accountId
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        let dir = base.appendingPathComponent("\(draftDirectoryName)_-1", isDirectory: true)
        if createDirectory, !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.ensureDirectory(at: dir)
        }
        return dir
    }

    /// 日记附件根目录（单桶恒本地桶；nil 账号同归本地桶）。
    static func entryRootDirectory(forAccount accountId: Int?, createDirectory: Bool = true) -> URL? {
        _ = accountId
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        let dir = base.appendingPathComponent("\(entryDirectoryName)_-1", isDirectory: true)
        if createDirectory, !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.ensureDirectory(at: dir)
        }
        return dir
    }

    /// 同步 id 共享判定（专家审计 09 主要3／20 一般5）：entryId／
    /// attachmentId 会进本地路径与云端记录名，远端记录不可信。
    /// 只认本机实际生成的 id 形状（数字、UUID、sample-1 一类
    /// 字母数字与 ._-），拒绝 /、..、首点与控制字符——路径穿越
    /// 在拼路径之前就挡掉，不靠各调用方自觉。
    static func isValidSyncId(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128,
              !id.hasPrefix("."), !id.contains("..") else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || scalar == "." || scalar == "_" || scalar == "-"
        }
    }

    /// 远端附件记录整条校验：id 合法、活项 storedName 合白名单
    /// 形状、哈希为 sha256 hex、大小非负。任一不合整条丢弃，
    /// 不写 meta、不记墓碑、也不随合并集再传播给对端。
    static func isValidSyncRecord(_ record: BearyAttachmentSyncRecord) -> Bool {
        guard isValidSyncId(record.attachmentId),
              isValidSyncId(record.entryId),
              record.size >= 0 else { return false }
        if record.attachmentId.hasPrefix(shelfPrefix) || record.storedName.hasPrefix("stlib1.") {
            return DiaryStamp.enabled && shelfItem(record) != nil
        }
        // 超 12 图溢出记录走自己的严格形状（描述符/id/哈希
        // 三方对齐才认），不套文档附件的 storedName 白名单；
        // 形状不合的溢出记录整条丢弃，同毒记录口径。
        if record.attachmentId.hasPrefix(overflowIdPrefix)
            || record.fileName.hasPrefix(overflowDescriptorPrefix) {
            guard let overflow = overflowMedia(of: record) else {
                return false
            }
            if record.deleted == 0 {
                return isContentHash(record.contentHash)
                    && record.size > 0
                    && (overflow.kind == .live
                        || record.contentHash == overflow.imageKey)
            }
            return record.contentHash.isEmpty
                || isContentHash(record.contentHash)
        }
        if record.deleted == 0 {
            guard isValidStoredNameShape(record.storedName),
                  record.contentHash.count == 64,
                  record.contentHash.allSatisfy({ $0.isHexDigit })
            else { return false }
        } else if !record.storedName.isEmpty {
            guard isValidStoredNameShape(record.storedName) else { return false }
        }
        return true
    }

    // MARK: - 超 12 图溢出独立记录（2026-12-21）

    /// CloudKit DiaryEntry 的 asset 槽位只有 image0-11/live0-11，
    /// 编辑器上限 9 图但导入/存量篇可超：第 13 张起的图与其实况
    /// 视频按附件式逐条走 EntryAttachment 独立记录（iCloud 与
    /// LAN 同一条附件腿），前 12 槽保留兼容旧包，本地图片清单
    /// 与字节永不截断。不新增 CloudKit 类型/字段：顺序与类型
    /// 编码进既有 fileName 字段（旧版开启加密时随 writeFields 整包
    /// 进 encPayload，明文时是既有字段），字节挂既有 asset。
    /// 旧版 App 不认 storedName 形状会整条丢弃溢出记录，前
    /// 12 张照常显示，不写坏附件 meta。
    static let overflowSlotCount = 12
    private static let overflowIdPrefix = "ovf-"
    private static let overflowDescriptorPrefix = "beary-overflow-v1:"

    enum OverflowMediaKind: String {
        case image
        case live
    }

    /// 溢出描述符解析结果：类型＋在 images 清单里的位置＋
    /// 所属静态图 key（顺序真相仍是 Entry.images 本身，
    /// 描述符只作对齐校验与类型区分）。
    struct OverflowMedia: Equatable {
        var kind: OverflowMediaKind
        var index: Int
        var imageKey: String
    }

    private static func isContentHash(_ hash: String) -> Bool {
        hash.count == 64 && hash.allSatisfy { $0.isHexDigit }
    }

    /// 溢出记录判定＋描述符解析：id、fileName 描述符、
    /// storedName 三处必须互相吻合（防远端伪造记录借溢出
    /// 通道往媒体缓存塞任意哈希字节或冒充文档附件）。
    static func overflowMedia(
        of record: BearyAttachmentSyncRecord) -> OverflowMedia? {
        let parts = record.fileName.split(
            separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4,
              record.fileName.hasPrefix(overflowDescriptorPrefix),
              let kind = OverflowMediaKind(rawValue: String(parts[1])),
              let index = Int(parts[2]), index >= overflowSlotCount,
              isContentHash(String(parts[3])) else { return nil }
        let imageKey = String(parts[3])
        let kindMark = kind == .image ? "i" : "l"
        guard record.attachmentId
                == "\(overflowIdPrefix)\(record.entryId)-\(kindMark)\(index)",
              record.storedName == "overflow-\(index).bin"
        else { return nil }
        return OverflowMedia(kind: kind, index: index, imageKey: imageKey)
    }

    static func isOverflowRecord(
        _ record: BearyAttachmentSyncRecord) -> Bool {
        overflowMedia(of: record) != nil
    }

    /// 一篇的溢出活记录：images 第 13 张起逐张一条，带实况
    /// 的再加一条 live。只在本机字节在位时发活记录（size
    /// 取实测）：本机缺字节时不发空壳记录冒充胜出，别的
    /// 设备有字节自会发。updatedAt 取篇的 updatedAt，篇
    /// 编辑后同 id 新哈希靠 LWW 收敛。
    static func overflowRecords(
        entryId: String, images: [String],
        liveVideos: [String: String]?, updatedAt: Int64,
        byteSize: (String) -> Int64?) -> [BearyAttachmentSyncRecord] {
        guard isValidSyncId(entryId),
              images.count > overflowSlotCount else { return [] }
        var records: [BearyAttachmentSyncRecord] = []
        for index in overflowSlotCount..<images.count {
            let imageKey = images[index]
            guard isContentHash(imageKey) else { continue }
            let candidates: [(OverflowMediaKind, String)] =
                [(.image, imageKey)]
                + (liveVideos?[imageKey].map { [(.live, $0)] } ?? [])
            for (kind, hash) in candidates {
                guard isContentHash(hash),
                      let size = byteSize(hash), size > 0 else { continue }
                let kindMark = kind == .image ? "i" : "l"
                records.append(BearyAttachmentSyncRecord(
                    attachmentId:
                        "\(overflowIdPrefix)\(entryId)-\(kindMark)\(index)",
                    entryId: entryId, contentHash: hash,
                    fileName: "\(overflowDescriptorPrefix)\(kind.rawValue):\(index):\(imageKey)",
                    storedName: "overflow-\(index).bin",
                    size: size, mimeType: "application/octet-stream",
                    updatedAt: updatedAt, deleted: 0))
            }
        }
        return records
    }

    /// 本机全部可同步篇的溢出记录（syncRecords 并入附件集）。
    /// 只留本机/已 purge 篇由 excluded 挡，待同步篇照常传播，示例篇
    /// 不外发（同日记腿 shouldPushEntry 口径）；暗格/上锁篇
    /// 随篇照常同步。字节在位判定走媒体缓存（内容寻址）。
    private static func localOverflowRecords(
        accountId: Int?, excludedEntryIds: Set<String>, strict: Bool)
        -> [BearyAttachmentSyncRecord]? {
        let entries: [Entry]
        if strict {
            guard let accountId, let owners = BearyEntrySyncStore.strictSyncOwners(accountId: accountId)
            else { return nil }
            entries = owners
        } else {
            entries = accountId.flatMap { BearyEntrySyncStore.loadReadableEntries(accountId: $0) } ?? []
        }
        var records: [BearyAttachmentSyncRecord] = []
        for entry in entries {
            guard let entryId = entry.id, !entryId.isEmpty,
                  !excludedEntryIds.contains(entryId),
                  entry.isSyncable, !entry.isSample,
                  let images = entry.images,
                  images.count > overflowSlotCount else { continue }
            records += overflowRecords(
                entryId: entryId, images: images,
                liveVideos: entry.liveVideos,
                updatedAt: Int64(entry.updatedAt ?? entry.createdAt ?? 0),
                byteSize: { hash in
                    guard let url = BearyCloudKitSync
                        .localMediaFileURL(forKey: hash),
                          let size = (try? FileManager.default
                            .attributesOfItem(atPath: url.path))?[.size]
                            as? NSNumber, size.int64Value > 0
                    else { return nil }
                    return size.int64Value
                })
        }
        return records
    }

    /// 单篇日记的附件目录（根目录/<entryId>/；不存在时不建，由写入方建）。
    /// entryId 先过 isValidSyncId，再 standardized 前缀复核，双重兜底。
    static func entryDirectory(entryId: String, accountId: Int?, createRootDirectory: Bool = true) -> URL? {
        guard let root = entryRootDirectory(forAccount: accountId, createDirectory: createRootDirectory),
              isValidSyncId(entryId) else { return nil }
        let dir = root.appendingPathComponent(entryId, isDirectory: true)
        guard dir.standardized.path.hasPrefix(root.standardized.path + "/")
        else { return nil }
        return dir
    }

    /// 磁盘文件名白名单：UUID + 允许的扩展名；其余（含 ../、/ 等路径穿越名）一律拒绝。
    /// 另校验最终路径仍在所属目录内（standardized 前缀比对），双重兜底。
    /// storedName 形状白名单（无目录上下文时用，如远端记录校验）。
    static func isValidStoredNameShape(_ name: String) -> Bool {
        guard !name.contains("/") else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else { return false }
        let stem = (name as NSString).deletingPathExtension
        return UUID(uuidString: stem) != nil
    }

    static func isAllowedStoredName(_ name: String, in directory: URL) -> Bool {
        guard isValidStoredNameShape(name) else { return false }
        let url = directory.appendingPathComponent(name)
        let dirPath = directory.standardized.path
        let filePath = url.standardized.path
        guard filePath.hasPrefix(dirPath + "/") else { return false }
        return true
    }

    // MARK: - 草稿期

    /// 添入草稿：校验类型／单文件上限，拷进草稿目录；任一失败返回 nil。
    /// sourceURL 是 picker 以 asCopy 给的临时拷贝，直接搬运，不读安全域。
    static func saveDraftFile(sourceURL: URL, fileName: String, accountId: Int?, isPlus: Bool = false,
                              clearTicket: BearyLocalClearDurableState.LocalMutationTicket?) -> BearyDiaryAttachment? {
        guard BearyLocalClearDurableState.acceptsLocalMutation(clearTicket),
              let prepared = prepareDraftFile(sourceURL: sourceURL,fileName: fileName,isPlus: isPlus) else { return nil }
        return prepared.publish(accountId: accountId,clearTicket: clearTicket)
    }

    // One installer for ordinary files and delayed sticker submissions. A prepared
    // copy is private until the short, non-overwriting rename is admitted.
    final class PreparedDraftFile {
        private let staged: URL
        let item: BearyDiaryAttachment
        fileprivate init(_ url: URL, _ attachment: BearyDiaryAttachment) {
            staged = url
            item = attachment
        }
        deinit { try? FileManager.default.removeItem(at: staged) }
        func publish(accountId: Int?,clearTicket: BearyLocalClearDurableState.LocalMutationTicket?,
                     source: BearyEntrySyncStore.RowSnapshot? = nil,
                     authorized: () -> Bool = { true }) -> BearyDiaryAttachment? {
            BearyLocalClearDurableState.withLocalMutation(clearTicket) { () -> BearyDiaryAttachment? in
                guard let dir = BearyDiaryAttachmentStore.draftDirectory(forAccount: accountId) else { return nil }
                let dest = dir.appendingPathComponent(item.storedName)
                func install() -> Bool {
                    renamex_np(staged.path,dest.path,UInt32(RENAME_EXCL)) == 0
                }
                if let source {
                    guard item.contentHash != nil, BearyPeoplePublicationFence.shared.installRefetch(
                        source: source,authorized: authorized,install: install) else { return nil }
                } else {
                    guard authorized() else { return nil }
                    do { try FileManager.default.moveItem(at: staged,to: dest) }
                    catch { return nil }
                }
                return item
            } ?? nil
        }
    }

    static func regularFileSize(at url: URL) -> Int64? {
        guard url.isFileURL, let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    static func prepareDraftFile(sourceURL: URL,fileName: String,isPlus: Bool = false) -> PreparedDraftFile? {
        guard isAllowedExtension(fileName), let sourceSize = regularFileSize(at: sourceURL),
              isWithinQuota(size: sourceSize, isPlus: isPlus) else { return nil }
        let ext = (fileName as NSString).pathExtension.lowercased()
        let storedName = UUID().uuidString + "." + ext
        // A private temporary copy pins the bytes before hashing. Neither this
        // large copy nor hashing holds the clear claim or touches the draft bucket.
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var handedOff = false
        defer { if !handedOff { try? FileManager.default.removeItem(at: staged) } }
        do { try FileManager.default.copyItem(at: sourceURL, to: staged) } catch { return nil }
        guard let size = regularFileSize(at: staged),
              isWithinQuota(size: size, isPlus: isPlus) else { return nil }
        let hash = fileHash(at: staged)
        handedOff = true
        return PreparedDraftFile(staged,BearyDiaryAttachment(id: UUID().uuidString,fileName: fileName,
            storedName: storedName,size: Int(size),mimeType: mimeType(forFileName: fileName),
            contentHash: hash,updatedAt: Int64(Date.nowMs)))
    }

    /// 草稿附件文件 URL（白名单校验＋目录前缀校验；不合规为 nil）。
    /// Restore the saved attachment references, not only the locally available bytes.
    /// A reference remains editor content until the user explicitly removes it.
    static func draftReferencesForEditor(_ items: [BearyDiaryAttachment]) -> [BearyDiaryAttachment] {
        var seen = Set<String>()
        return items.filter { item in
            (item.diaryStamp != nil || isValidStoredNameShape(item.storedName))
                && seen.insert(item.id).inserted
        }
    }

    static func draftFileURL(for item: BearyDiaryAttachment, accountId: Int?) -> URL? {
        guard let dir = draftDirectory(forAccount: accountId),
              isAllowedStoredName(item.storedName, in: dir) else { return nil }
        return dir.appendingPathComponent(item.storedName)
    }

    /// 删草稿附件文件（文件不在即成功，不报错）。
    static func deleteDraftFile(_ item: BearyDiaryAttachment, accountId: Int?) {
        guard let url = draftFileURL(for: item, accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 删一批草稿附件文件（草稿删篇时用）。
    static func deleteDraftFiles(_ items: [BearyDiaryAttachment], accountId: Int?) {
        for item in items {
            deleteDraftFile(item, accountId: accountId)
        }
    }

    // MARK: - 发布：草稿 → 日记

    /// 发布成功后调用：把草稿附件搬进日记目录并写 meta.json。
    /// 先搬文件、再写 meta；回搬运失败项（14 L1）：调用方凭它
    /// 保留草稿，绝不删草稿后附件字节成孤儿真丢。
    @discardableResult
    static func adoptDraftAttachments(_ items: [BearyDiaryAttachment], entryId: String, accountId: Int?) -> [BearyDiaryAttachment] {
        return commitEditAttachments(current: items, original: [], entryId: entryId, accountId: accountId)
    }

    static func permitsPublicationRetry(_ items: [BearyDiaryAttachment], entryId: String, accountId: Int?) -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard let tombstones = completeExportTombstones(),
              !tombstones.contains(where: { record in
                  record.entryId == entryId && items.contains { $0.id == record.attachmentId }
              }) else { return false }
        for item in entryAttachments(entryId: entryId, accountId: accountId) {
            guard let original = items.first(where: { $0.storedName == item.storedName }),
                  let source = draftFileURL(for: original, accountId: accountId),
                  let target = entryFileURL(for: item, entryId: entryId, accountId: accountId),
                  let hash = fileHash(at: source), fileHash(at: target) == hash else { return false }
        }
        return true
    }

    // MARK: - 日记附件（meta.json）

    static func entryMetaURL(entryId: String, accountId: Int?) -> URL? {
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId) else { return nil }
        return dir.appendingPathComponent("meta.json")
    }

    /// D23：meta 解码收口——信封／裸数组兼容、逐条容错；
    /// 有坏条时隔离原始 JSON，全坏回 nil 走原隔离／自愈口径。
    private static func decodeMetaItems(_ data: Data, beside url: URL?) -> [BearyDiaryAttachment]? {
        guard let decoded = BearyStoreSchema.decodeArray(
            BearyDiaryAttachment.self, from: data, decoder: JSONDecoder()) else { return nil }
        if !decoded.badRawItems.isEmpty {
            if let url { BearyStoreSchema.quarantineBadItems(decoded.badRawItems, beside: url) }
            if decoded.items.isEmpty { return nil }
        }
        return decoded.items
    }

    /// Full backup needs original metadata, not silently rebuilt display metadata.
    // Copy the editor's exact attachment list to a separate entry. Never
    // move, delete, or modify its original or draft files. A retry adopts only
    // matching destination bytes; no manifest is written for a partial list.
    // Distinct stable identity for an independently deletable attachment.
    // The display filename includes a sticker's placement, so preserve it verbatim.
    static func conflictAttachment(_ original: BearyDiaryAttachment, copyID: String) -> BearyDiaryAttachment? {
        guard isValidSyncId(copyID), isValidSyncId(original.id), isValidStoredNameShape(original.storedName) else { return nil }
        let material = Data(("beary-conflict-attachment-v1|" + copyID + "|" + original.id).utf8)
        var bytes = Array(SHA256.hash(data: material).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80 // RFC 9562 custom UUID v8
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let uuid = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        var copy = original
        copy.id = uuid.uuidString
        copy.storedName = copy.id + "." + (original.storedName as NSString).pathExtension.lowercased()
        guard copy.id != original.id, copy.storedName != original.storedName else { return nil }
        return copy
    }

    static func copyConflictAttachments(_ items: [BearyDiaryAttachment], from sourceID: String,
                                        to copyID: String, accountId: Int, readOnly: Bool,
                                        authorized: () -> Bool) -> Bool {
        if items.isEmpty { return completeExportAttachments(entryId: copyID, accountId: accountId)?.isEmpty == true }
        metaLock.lock(); defer { metaLock.unlock() }
        guard authorized(), sourceID != copyID,
              Set(items.map(\.id)).count == items.count,
              Set(items.map(\.storedName)).count == items.count,
              let dir = entryDirectory(entryId: copyID, accountId: accountId),
              let meta = entryMetaURL(entryId: copyID, accountId: accountId),
              BearyStoreSchema.mayWrite(to: meta),
              let metaStamp = BearyEditorPreparedFile.stamp(meta) else { return false }
        guard let sourceItems = completeExportAttachments(entryId: sourceID, accountId: accountId),
              let tombstones = completeExportTombstones() else { return false }
        var expected: [BearyDiaryAttachment] = []
        var plans: [BearyEditorPreparedFile] = []
        for item in items {
            guard authorized(), var copied = conflictAttachment(item, copyID: copyID),
                  let hash = item.contentHash?.lowercased(), !hash.isEmpty,
                  !tombstones.contains(where: { $0.attachmentId == copied.id }),
                  let destination = entryFileURL(for: copied, entryId: copyID, accountId: accountId) else { return false }
            let sourceProof = sourceItems.filter { $0.id == item.id || $0.storedName == item.storedName }
            let entryFile = entryFileURL(for: item, entryId: sourceID, accountId: accountId)
            let draftFile = draftFileURL(for: item, accountId: accountId)
            let candidates = [entryFile, draftFile].compactMap { $0 }
            let existing = candidates.filter { BearyEditorPreparedFile.stamp($0) != .absent }
            // An old manifest may omit its hash, but IDs, filename and size
            // must establish provenance, and the checkpoint hash proves bytes.
            if let entryFile, existing.contains(entryFile) {
                guard sourceProof.count == 1, let proof = sourceProof.first,
                      proof.id == item.id, proof.storedName == item.storedName,
                      proof.size == item.size,
                      proof.contentHash == nil || proof.contentHash?.lowercased() == hash else { return false }
            }
            guard let source = existing.first,
                  let plan = BearyEditorPreparedFile.prepare(source: source, target: destination,
                    allowReplacement: false, isCurrent: authorized), plan.bytes == Int64(item.size),
                  hash == plan.hash,
                  existing.dropFirst().allSatisfy({ BearyEditorPreparedFile.hashFile($0, isCurrent: authorized) == plan.hash }) else { return false }
            copied.contentHash = plan.hash
            expected.append(copied)
            plans.append(plan)
        }
        guard Set(expected.map(\.id)).count == expected.count,
              Set(expected.map(\.storedName)).count == expected.count,
              Set(expected.map(\.id)).isDisjoint(with: items.map(\.id)) else { return false }
        if metaStamp != .absent {
            guard completeExportAttachments(entryId: copyID, accountId: accountId) == expected,
                  plans.allSatisfy({ $0.temporary == nil && $0.isUnchanged() }) else { return false }
            return authorized()
        }
        guard !readOnly else { return false }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        guard Set(names).isSubset(of: Set(expected.map(\.storedName))),
              plans.allSatisfy({ $0.isUnchanged() }), authorized() else { return false }
        for plan in plans {
            guard authorized(), plan.installConflictCopy(),
                  BearyEditorPreparedFile.hashFile(plan.target, isCurrent: authorized) == plan.hash else { return false }
        }
        guard authorized(), BearyEditorPreparedFile.stamp(meta) == .absent,
              writeMeta(expected, entryId: copyID, accountId: accountId),
              completeExportAttachments(entryId: copyID, accountId: accountId) == expected else { return false }
        return authorized()
    }

    static func completeExportAttachments(entryId: String, accountId: Int?) -> [BearyDiaryAttachment]? {
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId, createRootDirectory: false) else { return nil }
        let url = dir.appendingPathComponent("meta.json")
        do {
            let data = try Data(contentsOf: url)
            return BearyStoreSchema.decodeArrayForCompleteExport(
                BearyDiaryAttachment.self, from: data, decoder: JSONDecoder())
        } catch let error as NSError
            where error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            do {
                let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
                return names.isEmpty ? [] : nil
            } catch let error as NSError
                where error.domain == NSCocoaErrorDomain
                    && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                return []
            } catch { return nil }
        } catch { return nil }
    }

    // Fallback rows are for display only. A read must never turn recovery
    // evidence into an authoritative primary for a later sync.
    static func entryAttachments(entryId: String, accountId: Int?) -> [BearyDiaryAttachment] {
        BearyPaths.restoreAdmission.withAttachmentRead { _ in
            readAndRepairAttachments(entryId: entryId, accountId: accountId)
        } ?? []
    }

    private static func readAndRepairAttachments(entryId: String, accountId: Int?) -> [BearyDiaryAttachment] {
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId),
              let url = entryMetaURL(entryId: entryId, accountId: accountId) else { return [] }
        if FileManager.default.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url),
               let items = decodeMetaItems(data, beside: url) {
                return items
            }
            // D23：高版本 meta 解不出不隔离、不自愈覆盖，只读保留；
            // 按目录重建只读展示，写路径由 writeMeta 守卫拒绝。
            if let data = try? Data(contentsOf: url),
               BearyStoreSchema.isNewerThanSupported(data) {
                return rebuildMetaFromDirectory(dir: dir, entryId: entryId, accountId: accountId)
            }
            if BearyAuxStoreGuard.quarantineFile(at: url) { bumpSyncCacheGeneration() }
        }
        let backup = BearyAuxStoreGuard.lastGoodURL(for: url)
        if let data = try? Data(contentsOf: backup),
           let rows = BearyStoreSchema.decodeArrayForCompleteExport(
                BearyDiaryAttachment.self, from: data, decoder: JSONDecoder()) { return rows }
        return rebuildMetaFromDirectory(dir: dir, entryId: entryId, accountId: accountId)
    }

    private static func rebuildMetaFromDirectory(dir: URL, entryId: String, accountId: Int?) -> [BearyDiaryAttachment] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var rebuilt: [(item: BearyDiaryAttachment, modified: Date)] = []
        for name in names where isAllowedStoredName(name, in: dir) {
            let fileURL = dir.appendingPathComponent(name)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                  let size = (attrs[.size] as? NSNumber)?.intValue else { continue }
            let modified = (attrs[.modificationDate] as? Date) ?? Date.distantPast
            rebuilt.append((
                item: BearyDiaryAttachment(
                    id: (name as NSString).deletingPathExtension,
                    fileName: name,
                    storedName: name,
                    size: size,
                    mimeType: mimeType(forFileName: name)),
                modified: modified))
        }
        rebuilt.sort {
            if $0.modified != $1.modified { return $0.modified < $1.modified }
            return $0.item.storedName < $1.item.storedName
        }
        return rebuilt.map { $0.item }
    }

    // Read only the primary index. The normal display reader may rebuild
    // metadata from orphan bytes, which cannot prove restore ownership.
    static func withRestoreLocks(_ work: () -> Bool) -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        tombstoneLock.lock()
        defer { tombstoneLock.unlock() }
        return work()
    }

    // Caller holds both locks until the primary writer finishes.
    static func restoreTarget(for item: BearyDiaryAttachment, entryId: String, accountId: Int) -> URL? {
        if item.id.hasPrefix(shelfPrefix) {
            return DiaryStamp.enabled ? shelfURL(item, entry: entryId, account: accountId) : nil
        }
        return entryFileURL(for: item, entryId: entryId, accountId: accountId)
    }

    // Called with the attachment writer locks, before adding anything to the journal.
    static func libraryTarget(_ meta: URL, entry: String, account: Int,
                              incoming: [BearyDiaryAttachment])
        -> (BearyEditorPreparedFile.Stamp, [BearyDiaryAttachment])? {
        guard DiaryStamp.enabled, BearyEditorPreparedFile.safeRestorePath(meta),
              let prior = BearyEditorPreparedFile.stamp(meta), BearyStoreSchema.mayWrite(to: meta),
              var rows = readLibraryIndex(meta, entry: entry, account: account),
              BearyEditorPreparedFile.stamp(meta) == prior else { return nil }
        for item in incoming {
            guard shelfAccount(item, entry: entry) == account else { return nil }
            if let existing = rows.first(where: { $0.id == item.id }) {
                guard existing == item || (existing.updatedAt ?? 0) < (item.updatedAt ?? 0) else { return nil }
                rows.removeAll { $0.id == item.id }
            }
            rows.append(item)
        }
        return (prior, rows)
    }

    static func collectRestoreAttachment(_ plans: [(BearyDiaryAttachment, BearyEditorPreparedFile)],
                                  entryId: String, accountId: Int, isCurrent: () -> Bool,
                                  journal: BearyRestoreJournal) -> Bool {
        let shelf = plans.filter { $0.0.id.hasPrefix(shelfPrefix) }
        let ordinary = plans.filter { !$0.0.id.hasPrefix(shelfPrefix) }
        guard !plans.isEmpty, isCurrent() else { return false }
        for (_, file) in ordinary where file.temporary != nil && file.targetStamp != .absent {
            guard file.isUnchanged(), preserveBeforeReplacement(file.target, entry: entryId, account: accountId),
                  file.isUnchanged(), isCurrent() else { return false }
        }
        if !shelf.isEmpty {
            // Global authority failures are never downgraded to an optional skip.
            guard journal.owner == accountId, journal.ids.contains(entryId),
                  journal.publicationToken == nil, isCurrent(), permitsShelfWrite(entryId, accountId),
                  let dir = shelfFolder(entryId, accountId),
                  let proof = restoreDeletionProofLocked(),
                  journal.deletionProof == nil || journal.deletionProof == proof else { return false }
            let meta = dir.appendingPathComponent("meta.json")
            let target = libraryTarget(meta, entry: entryId, account: accountId,
                                       incoming: shelf.map { $0.0 })
            guard isCurrent(), permitsShelfWrite(entryId, accountId),
                  restoreDeletionProofLocked() == proof else { return false }
            guard let (prior, rows) = target else {
                guard journal.kind == .day || journal.kind == .trash else { return false }
                journal.omittedLibraries.insert(entryId)
                if ordinary.isEmpty { return isCurrent() }
                return collectOrdinaryRestore(ordinary, entryId: entryId, accountId: accountId,
                                              isCurrent: isCurrent, journal: journal)
            }
            // Once admitted, a changed source, target or ticket aborts the whole transaction.
            for (item, file) in shelf {
                guard isCurrent(), shelfURL(item, entry: entryId, account: accountId) == file.target,
                      item.contentHash == file.hash, Int(exactly: file.bytes) == item.size,
                      file.targetStamp == .absent || file.temporary == nil else { return false }
            }
            let input = dir.appendingPathComponent(".restore-index-" + UUID().uuidString)
            journal.retainInput(input)
            guard let data = BearyStoreSchema.encodeArray(rows, encoder: JSONEncoder()),
                  decodeMetaItems(data, beside: nil) == rows else { return false }
            do { try data.writeAtomically(to: input) } catch { return false }
            guard let index = BearyEditorPreparedFile.prepareRestore(source: input, target: meta,
                        forceSwap: true, isCurrent: isCurrent), index.targetStamp == prior else { return false }
            journal.deletionProof = proof
            for (_, file) in shelf { journal.indexChecks[file.target] = (meta, prior) }
            journal.media.append(contentsOf: shelf.map { $0.1 })
            journal.media.append(index)
        }
        if ordinary.isEmpty { return !shelf.isEmpty }
        return collectOrdinaryRestore(ordinary, entryId: entryId, accountId: accountId,
                                      isCurrent: isCurrent, journal: journal)
    }

    private static func collectOrdinaryRestore(_ plans: [(BearyDiaryAttachment, BearyEditorPreparedFile)],
                                  entryId: String, accountId: Int, isCurrent: () -> Bool,
                                  journal: BearyRestoreJournal) -> Bool {
        guard isCurrent(), !plans.isEmpty,
              let dir = entryDirectory(entryId: entryId, accountId: accountId),
              let meta = entryMetaURL(entryId: entryId, accountId: accountId),
              BearyEditorPreparedFile.safeRestorePath(meta),
              let prior = BearyEditorPreparedFile.stamp(meta),
              BearyStoreSchema.mayWrite(to: meta) else { return false }
        var rows: [BearyDiaryAttachment] = []
        if prior == .absent {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
                  !names.contains(where: { isAllowedStoredName($0, in: dir) }),
                  BearyEditorPreparedFile.stamp(BearyAuxStoreGuard.lastGoodURL(for: meta)) == .absent
            else { return false }
        } else {
            guard let data = try? Data(contentsOf: meta),
                  let decoded = BearyStoreSchema.decodeArrayForCompleteExport(
                    BearyDiaryAttachment.self, from: data, decoder: JSONDecoder()) else { return false }
            rows = decoded
        }
        guard Set(rows.map(\.id)).count == rows.count,
              Set(rows.map { $0.storedName.lowercased() }).count == rows.count,
              rows.allSatisfy({ isValidSyncId($0.id) && isAllowedStoredName($0.storedName, in: dir) }) else { return false }
        guard let deleted = completeExportTombstonesLocked() else { return false }
        for (incoming, file) in plans {
            guard isValidSyncId(incoming.id),
                  !deleted.contains(where: {
                      $0.attachmentId == incoming.id && $0.updatedAt >= (incoming.updatedAt ?? 0)
                  }),
                  entryFileURL(for: incoming, entryId: entryId, accountId: accountId) == file.target,
                  incoming.contentHash == nil || incoming.contentHash == file.hash,
                  let size = Int(exactly: file.bytes),
                  !rows.contains(where: { $0.storedName.lowercased() == incoming.storedName.lowercased()
                      && $0.id != incoming.id }) else { return false }
            var item = incoming
            item.size = size
            item.contentHash = file.hash
            if let index = rows.firstIndex(where: { $0.id == item.id }) {
                guard rows[index].storedName.lowercased() == item.storedName.lowercased()
                        || file.targetStamp == .absent || file.temporary == nil,
                      (rows[index].updatedAt ?? 0) <= (item.updatedAt ?? 0) else { return false }
                rows[index] = item
            } else {
                guard file.targetStamp == .absent || file.temporary == nil else { return false }
                rows.append(item)
            }
        }
        guard let data = BearyStoreSchema.encodeArray(rows, encoder: JSONEncoder()),
              decodeMetaItems(data, beside: nil) == rows else { return false }
        let input = dir.appendingPathComponent(".restore-index-" + UUID().uuidString)
        journal.retainInput(input)
        do { try data.writeAtomically(to: input) } catch { return false }
        guard let index = BearyEditorPreparedFile.prepareRestore(source: input, target: meta, forceSwap: true, isCurrent: isCurrent),
              index.targetStamp == prior else { return false }
        guard let proof = restoreDeletionProofLocked() else { return false }
        journal.deletionProof = proof
        for (_, file) in plans { journal.indexChecks[file.target] = (meta, prior) }
        journal.media.append(contentsOf: plans.map { $0.1 })
        journal.media.append(index)
        return true
    }

    static func restoreAttachment(_ plans: [(BearyDiaryAttachment, BearyEditorPreparedFile)],
                                  entryId: String, accountId: Int, isCurrent: () -> Bool,
                                  journal: BearyRestoreJournal, commit: () -> Bool) -> Bool {
        withRestoreLocks {
            guard collectRestoreAttachment(plans, entryId: entryId, accountId: accountId,
                                           isCurrent: isCurrent, journal: journal) else { return false }
            var done = false
            defer { journal.finish(done) }
            if journal.kind == .retry {
                guard let index = journal.media.popLast(), journal.begin(index, current: isCurrent),
                      index.installRestore(isCurrent: isCurrent), index.restoreIntact,
                      commit(), index.finishRestore(commit: true) else { return false }
            } else if !commit() { return false }
            done = true
            refreshRestoreIndexes(journal)
            return true
        }
    }

    static func refreshRestoreIndexes(_ journal: BearyRestoreJournal) {
        for plan in journal.media where plan.target.lastPathComponent == "meta.json" {
            if let data = try? Data(contentsOf: plan.target), BearyCrypto.sha256Hex(data) == plan.hash {
                BearyAuxStoreGuard.saveLastGood(data, for: plan.target)
            }
        }
        bumpSyncCacheGeneration()
    }

    /// 写 meta.json（原子写）＋同数据 last-good；回读校验
    /// 解得出才算写成。目录不存在时建。
    @discardableResult
    private static func writeMeta(_ items: [BearyDiaryAttachment], entryId: String, accountId: Int?) -> Bool {
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId) else { return false }
        return writeManifest(items,in: dir)
    }
    private static func writeManifest(_ items: [BearyDiaryAttachment],in dir: URL) -> Bool {
        let metaURL = dir.appendingPathComponent("meta.json")
        guard BearyStoreSchema.mayWrite(to: metaURL),
              let data = BearyStoreSchema.encodeArray(items, encoder: JSONEncoder()) else { return false }
        do {
            try FileManager.ensureDirectory(at: dir)
            try data.writeAtomically(to: metaURL)
        } catch {
            return false
        }
        guard let roundTripped = try? Data(contentsOf: metaURL),
              decodeMetaItems(roundTripped, beside: nil) == items
        else { return false }
        BearyAuxStoreGuard.saveLastGood(data, for: metaURL)
        bumpSyncCacheGeneration()
        return true
    }

    /// 写某篇日记的附件列。空数组是「用户删光附件」的终态：
    /// 只删旧 meta 列出的文件——绝不删整
    /// 目录：目录里可能有 meta 损坏时隔离保留的原文件、或
    /// meta 没列出的现存字节，删目录即不可逆丢字节（旧口径
    /// 正是 meta 损坏回空后编辑保存删掉整目录）。旧 meta
    /// 损坏/缺失但目录重建出附件时，空写入直接中止，附件
    /// 与字节原样保留。目录里什么都不剩（无隔离文件、无
    /// 字节）时才顺手删空目录不留空壳。
    /// 被移除的附件记墓碑（同步传播、永不清理），新项
    /// 播种哈希/时间；原始 meta 损坏/缺失而目录有字节时
    /// 不记墓碑——自愈/重建出的项不是用户删除，记了会
    /// 让对端误删仍在的附件。
    static func saveEntryAttachments(_ items: [BearyDiaryAttachment], entryId: String, accountId: Int?) {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId) else { return }
        // D23：高版本 meta 整篇只读——记墓碑／删字节／写 meta 一律不做，
        // 免得 meta 没改、墓碑先把对端附件删了。
        if let metaURL = entryMetaURL(entryId: entryId, accountId: accountId),
           !BearyStoreSchema.mayWrite(to: metaURL) { return }
        // 先判原始 meta 可不可信（读守卫一跑就会隔离/自愈/
        // 重建并写回 meta，事后分不清）：meta 或 last-good
        // 解得出、或 meta 缺失且目录无附件字节，才是可信列；
        // 损坏/缺失而有字节时 previous 是自愈/重建项，不是
        // 用户删的，不记墓碑，空终态也中止（见下）。
        let rawMetaURL = entryMetaURL(entryId: entryId, accountId: accountId)
        func decodable(_ url: URL?) -> Bool {
            guard let url, let data = try? Data(contentsOf: url) else { return false }
            return decodeMetaItems(data, beside: nil) != nil
        }
        let metaExists = rawMetaURL.map {
            FileManager.default.fileExists(atPath: $0.path)
        } ?? false
        let hasBytes = FileManager.default.fileNames(in: dir)
            .contains { isAllowedStoredName($0, in: dir) }
        let metaTrustworthy = decodable(rawMetaURL)
            || decodable(rawMetaURL.map { BearyAuxStoreGuard.lastGoodURL(for: $0) })
            || (!metaExists && !hasBytes)
        let previous = entryAttachments(entryId: entryId, accountId: accountId)
        let keptIds = Set(items.map { $0.id })
        let lost = previous.filter { old in
            !items.contains { $0.id == old.id && $0.diaryStamp != nil && $0.storedName == old.storedName && ($0.contentHash == old.contentHash || old.contentHash == nil) }
        }
        guard retainedBeforeRemoval(previous,removing: Set(lost.map(\.id)),entry: entryId,account: accountId) else { return }
        for removed in previous
        where metaTrustworthy && !keptIds.contains(removed.id) {
            // 删前播种：旧 meta 无哈希时按字节实算，墓碑
            // 带哈希对端才能按内容删字节，不留孤儿。
            guard recordAttachmentTombstone(
                seededItem(removed, entryId: entryId,
                           accountId: accountId),
                entryId: entryId) else { return }
        }
        if items.isEmpty {
            // meta 不可信时 previous 已隔离/自愈/重建：
            // 空终态多半来自损坏回空，中止写入，附件与
            // 字节原样保留（墓碑上面已跳过）。
            guard metaTrustworthy else { return }
            guard let metaURL = entryMetaURL(entryId: entryId, accountId: accountId) else { return }
            if FileManager.default.fileExists(atPath: metaURL.path),
               let data = try? Data(contentsOf: metaURL),
               let listed = decodeMetaItems(data, beside: metaURL) {
                // meta 本就解得出：空终态是用户明确删光，只删
                // meta 列出的文件；目录里未列出的字节与隔离
                // 文件一律保留（未列出字节下次读按重建找回）。
                for item in listed {
                    if let url = entryFileURL(for: item, entryId: entryId, accountId: accountId) {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
            } else {
                // meta 损坏或缺失：先隔离+自愈/重建；重建出
                // 附件说明空终态多半来自损坏回空，中止写入，
                // 附件与字节原样保留。
                let onDisk = entryAttachments(entryId: entryId, accountId: accountId)
                guard onDisk.isEmpty else { return }
            }
            // D23：高版本 meta 不删（只读不写含删除）。
            guard BearyStoreSchema.mayWrite(to: metaURL) else { return }
            try? FileManager.default.removeItem(at: metaURL)
            try? FileManager.default.removeItem(at: BearyAuxStoreGuard.lastGoodURL(for: metaURL))
            let remaining = FileManager.default.fileNames(in: dir)
            if remaining.isEmpty {
                try? FileManager.default.removeItem(at: dir)
            }
            return
        }
        // 写前先过一遍读守卫：旧 meta 损坏时隔离+自愈/重建，
        // 不拿新列直接盖掉坏 meta（原 meta 须先隔离保留）。
        _ = entryAttachments(entryId: entryId, accountId: accountId)
        let seeded = items.map { seededItem($0, entryId: entryId, accountId: accountId) }
        if writeMeta(seeded, entryId: entryId, accountId: accountId),
           DiaryStamp.enabled, let accountId, seeded.contains(where: { $0.diaryStamp != nil }) {
            _ = retainStickers(seeded,entry: entryId,account: accountId)
        }
    }

    /// 补齐哈希/时间（旧 meta 迁移播种）：哈希按字节实算，
    /// 时间缺失取文件 mtime、再缺取现在。
    static func seededItem(_ item: BearyDiaryAttachment, entryId: String,
                           accountId: Int?) -> BearyDiaryAttachment {
        var item = item
        let url = entryFileURL(for: item, entryId: entryId, accountId: accountId)
        if item.contentHash == nil, let url {
            item.contentHash = fileHash(at: url)
        }
        if item.updatedAt == nil {
            let modified = url.flatMap {
                FileManager.default.modificationDate(at: $0)
            }
            item.updatedAt = Int64((modified ?? Date()).timeIntervalSince1970 * 1000)
        }
        return item
    }

    static func fileHash(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            // 读错误与 EOF 严格区分：吞错回部分哈希会把错
            // 哈希播种进 meta 持久化，后续缺字节判定全错。
            while let chunk = try handle.read(upToCount: 1024 * 1024),
                  !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 日记附件文件 URL（白名单校验＋目录前缀校验；不合规为 nil）。
    static func entryFileURL(for item: BearyDiaryAttachment, entryId: String, accountId: Int?) -> URL? {
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId),
              isAllowedStoredName(item.storedName, in: dir) else { return nil }
        return dir.appendingPathComponent(item.storedName)
    }

    /// 编辑保存后调用：按编辑器终态重写某篇的附件列。
    /// current = 终态列，original = 保存前读到的列。
    /// 终态有、原列无的项从草稿目录搬过来；原列有、终态无的项连文件一起删；
    /// 两边都有的项不动。最后写 meta.json。
    @discardableResult
    static func commitEditAttachments(current: [BearyDiaryAttachment], original: [BearyDiaryAttachment], entryId: String, accountId: Int?) -> [BearyDiaryAttachment] {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard !current.isEmpty || !original.isEmpty else { return [] }
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId),
              let metaURL = entryMetaURL(entryId: entryId, accountId: accountId),
              BearyStoreSchema.mayWrite(to: metaURL) else { return current + original }
        let originalIds = Set(original.map(\.id))
        let currentIds = Set(current.map(\.id))
        let knownNames = Set((current + original).map(\.storedName))
        let onDisk = entryAttachments(entryId: entryId, accountId: accountId)
        guard retainedBeforeRemoval(onDisk,removing: Set(onDisk.filter { old in
            (originalIds.contains(old.id) || knownNames.contains(old.storedName)) &&
            !current.contains { $0.id == old.id && $0.storedName == old.storedName &&
                $0.contentHash == old.contentHash && $0.diaryStamp != nil }
        }.map(\.id)),entry: entryId,account: accountId) else { return current + original }
        let preserved = onDisk.filter {
            !originalIds.contains($0.id) && !currentIds.contains($0.id)
                && !knownNames.contains($0.storedName)
        }
        let removed = original.filter { !currentIds.contains($0.id) }
        // Copy rather than move until every sidecar commits.
        for item in current where !originalIds.contains(item.id) {
            guard let source = draftFileURL(for: item, accountId: accountId),
                  let dest = entryFileURL(for: item, entryId: entryId, accountId: accountId),
                  FileManager.default.fileExists(atPath: source.path),
                  let sourceHash = fileHash(at: source) else { return current }
            if fileHash(at: dest) == sourceHash { continue }
            let temp = dir.appendingPathComponent(".commit-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temp) }
            do {
                try FileManager.ensureDirectory(at: dir)
                try FileManager.default.copyItem(at: source, to: temp)
                guard fileHash(at: temp) == sourceHash else { return current }
                try FileManager.replaceItemOrMove(at: temp, to: dest)
            } catch { return current }
        }
        let seededRemoved = removed.map { seededItem($0, entryId: entryId, accountId: accountId) }
        let expected = (current + preserved).map { seededItem($0, entryId: entryId, accountId: accountId) }
        guard writeMeta(expected, entryId: entryId, accountId: accountId) else {
            return current + original
        }
        if DiaryStamp.enabled, let accountId, expected.contains(where: { $0.diaryStamp != nil }) {
            _ = retainStickers(expected,entry: entryId,account: accountId)
        }
        for item in seededRemoved {
            guard recordAttachmentTombstone(item, entryId: entryId) else { return current + original }
            if let url = entryFileURL(for: item, entryId: entryId, accountId: accountId),
               FileManager.default.fileExists(atPath: url.path) {
                do { try FileManager.default.removeItem(at: url) }
                catch { return current + original }
            }
        }
        return []
    }

    /// Ephemeral evidence of effects actually applied by this editor,
    /// not admission authority. The original document clear ticket remains
    /// the only mutation ticket. A later intent may use this evidence only
    /// with the same entry and original attachment baseline.
    final class EditAttachmentEffects {
        struct Snapshot {
            let entryId: String
            let original: [BearyDiaryAttachment]
            let revision: UInt64
            let added: [BearyDiaryAttachment]
            let removed: [BearyDiaryAttachment]
        }
        private let lock = NSLock()
        private var entryId: String?
        private var original: [BearyDiaryAttachment] = []
        private var revision: UInt64 = 0
        private var added: [String: BearyDiaryAttachment] = [:]
        private var removed: [String: BearyDiaryAttachment] = [:]

        func snapshot(entryId: String, original: [BearyDiaryAttachment]) -> Snapshot? {
            lock.lock()
            defer { lock.unlock() }
            if let owner = self.entryId, owner != entryId || self.original != original { return nil }
            return Snapshot(entryId: entryId, original: original, revision: revision,
                added: Array(added.values), removed: Array(removed.values))
        }

        func record(_ item: BearyDiaryAttachment, added: Bool, from snapshot: Snapshot) {
            lock.lock()
            defer { lock.unlock() }
            if let owner = entryId, owner != snapshot.entryId || original != snapshot.original { return }
            entryId = snapshot.entryId
            original = snapshot.original
            if added { self.added[item.id] = item } else { removed[item.id] = item }
            revision &+= 1
        }

        func matches(_ snapshot: Snapshot) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return revision == snapshot.revision
                && (entryId == nil || (entryId == snapshot.entryId && original == snapshot.original))
        }

        func reset() {
            lock.lock()
            defer { lock.unlock() }
            entryId = nil
            original = []
            added = [:]
            removed = [:]
            revision &+= 1
        }
    }

    struct PreparedEditAttachments {
        let entryId: String
        let accountId: Int?
        let expected: [BearyDiaryAttachment]
        let removed: [BearyDiaryAttachment]
        let stamps: [URL: BearyEditorPreparedFile.Stamp]
        let files: [BearyEditorPreparedFile]
        let hasChanges: Bool
        let effects: EditAttachmentEffects
        let effectSnapshot: EditAttachmentEffects.Snapshot
        let restoredIds: Set<String>
        var replacementIndex: BearyEditorPreparedFile? = nil
    }

    /// Strict, read-only preparation. Never invoke entryAttachments here:
    /// that reader can repair metadata. An incomplete/damaged manifest is
    /// not proof of absence and must not authorize an editor overwrite.
    static func prepareEditAttachments(current: [BearyDiaryAttachment], original: [BearyDiaryAttachment],
                                       entryId: String, accountId: Int?,
                                       priorRemoved: [BearyDiaryAttachment],
                                       effects: EditAttachmentEffects,
                                       effectSnapshot: EditAttachmentEffects.Snapshot,
                                       isCurrent: () -> Bool) -> PreparedEditAttachments? {
        guard isCurrent(), effects.matches(effectSnapshot),
              effectSnapshot.entryId == entryId, effectSnapshot.original == original else { return nil }
        if current.isEmpty && original.isEmpty && effectSnapshot.added.isEmpty {
            return PreparedEditAttachments(entryId: entryId, accountId: accountId, expected: [],
                removed: [], stamps: [:], files: [], hasChanges: false,
                effects: effects, effectSnapshot: effectSnapshot, restoredIds: [])
        }
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId, createRootDirectory: false),
              let draft = draftDirectory(forAccount: accountId, createDirectory: false) else { return nil }
        let meta = dir.appendingPathComponent("meta.json")
        var stamps: [URL: BearyEditorPreparedFile.Stamp] = [:]
        func observe(_ url: URL) -> Bool {
            guard let value = BearyEditorPreparedFile.stamp(url) else { return false }
            if let existing = stamps[url] { return existing == value }
            stamps[url] = value
            return true
        }
        let lastGood = BearyAuxStoreGuard.lastGoodURL(for: meta)
        guard observe(dir), observe(meta), observe(lastGood),
              Set(current.map(\.id)).count == current.count,
              Set(original.map(\.id)).count == original.count,
              Set(current.map(\.storedName)).count == current.count,
              Set(original.map(\.storedName)).count == original.count else { return nil }
        let old = Dictionary(uniqueKeysWithValues: original.map { ($0.id, $0) })
        let currentIds = Set(current.map(\.id))
        let incoming = Dictionary(uniqueKeysWithValues: current.filter { old[$0.id] == nil }.map { ($0.id, $0) })
        let ownedAdded = Dictionary(uniqueKeysWithValues: effectSnapshot.added.map { ($0.id, $0) })
        let ownedRemoved = Dictionary(uniqueKeysWithValues: effectSnapshot.removed.map { ($0.id, $0) })
        let ownedToRemove = effectSnapshot.added.filter { !currentIds.contains($0.id) && old[$0.id] == nil }
        let knownNames = Set((current + original + effectSnapshot.added).map(\.storedName))
        // An interrupted first manifest write can leave exact incoming
        // attachment files but no meta or last-good. Only those specific
        // names are eligible; every such file must later prove equality to
        // the original editor's staged source. Corrupt/unknown metadata or
        // unrecognized directory contents still refuse publication.
        let onDisk: [BearyDiaryAttachment]
        let unmanifestedNames: Set<String>
        if let manifest = completeExportAttachments(entryId: entryId, accountId: accountId) {
            onDisk = manifest
            unmanifestedNames = []
        } else {
            guard original.isEmpty, stamps[meta] == .absent, stamps[lastGood] == .absent,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
                  !names.isEmpty, Set(names).isSubset(of: Set(incoming.values.map(\.storedName) + ownedToRemove.map(\.storedName))) else { return nil }
            onDisk = []
            unmanifestedNames = Set(names)
        }
        guard Set(onDisk.map(\.id)).count == onDisk.count,
              Set(onDisk.map(\.storedName)).count == onDisk.count else { return nil }
        let diskById = Dictionary(uniqueKeysWithValues: onDisk.map { ($0.id, $0) })
        // Metadata comparison allows only legacy missing hash/time being
        // filled; any previously known value must match. The actual file hash
        // is checked below before accepting a filled hash.
        func sameIdentity(_ a: BearyDiaryAttachment, _ b: BearyDiaryAttachment) -> Bool {
            a.id == b.id && a.storedName == b.storedName && a.fileName == b.fileName
                && a.size == b.size && a.mimeType == b.mimeType
                && (a.contentHash == nil || a.contentHash?.lowercased() == b.contentHash?.lowercased())
                && (a.updatedAt == nil || a.updatedAt == b.updatedAt)
        }
        guard onDisk.allSatisfy({ item in
            if let prior = old[item.id] { return sameIdentity(prior, item) }
            if let intended = incoming[item.id] { return sameIdentity(intended, item) }
            if let applied = ownedAdded[item.id] { return sameIdentity(applied, item) }
            return !knownNames.contains(item.storedName)
        }) else { return nil }
        let preserved = onDisk.filter { old[$0.id] == nil && incoming[$0.id] == nil && ownedAdded[$0.id] == nil }
        let removals = original.filter { !currentIds.contains($0.id) } + ownedToRemove
        let removedNames = Set(removals.map(\.storedName))
        guard current.allSatisfy({ !removedNames.contains($0.storedName) }) else { return nil }
        var copies: [BearyEditorPreparedFile] = []
        func seeded(_ item: BearyDiaryAttachment, at url: URL, hash: String? = nil) -> BearyDiaryAttachment? {
            guard isCurrent(), observe(url) else { return nil }
            var item = item
            if item.contentHash == nil {
                item.contentHash = hash ?? (stamps[url] == .absent ? nil : BearyEditorPreparedFile.hashFile(url, isCurrent: isCurrent))
                if stamps[url] != .absent, item.contentHash == nil { return nil }
            }
            if item.updatedAt == nil {
                item.updatedAt = Int64((FileManager.default.modificationDate(at: url) ?? Date()).timeIntervalSince1970 * 1000)
            }
            return item
        }
        var expected: [BearyDiaryAttachment] = []
        var removed: [BearyDiaryAttachment] = []
        var restoredIds = Set<String>()
        func verifiesBytes(_ item: BearyDiaryAttachment, at target: URL) -> Bool {
            guard observe(target), let hash = item.contentHash,
                  case .present(_, _, let mode, let bytes, _, _, _, _)? = stamps[target],
                  mode & UInt16(S_IFMT) == UInt16(S_IFREG), bytes == Int64(item.size) else { return false }
            return BearyEditorPreparedFile.hashFile(target, isCurrent: isCurrent) == hash.lowercased()
        }
        for item in current + preserved {
            guard isAllowedStoredName(item.storedName, in: dir) else { return nil }
            let target = dir.appendingPathComponent(item.storedName)
            if old[item.id] == nil && currentIds.contains(item.id) {
                if diskById[item.id] == nil, let removed = ownedRemoved[item.id] {
                    guard sameIdentity(item, removed),
                          let tombstones = completeExportTombstones(),
                          !tombstones.contains(where: { $0.attachmentId == item.id }) else { return nil }
                    restoredIds.insert(item.id)
                }
                guard isAllowedStoredName(item.storedName, in: draft),
                      let proof = BearyEditorPreparedFile.prepare(source: draft.appendingPathComponent(item.storedName),
                        target: target, allowReplacement: false, isCurrent: isCurrent),
                      proof.bytes == Int64(item.size),
                      item.contentHash == nil || item.contentHash?.lowercased() == proof.hash else { return nil }
                if let existing = diskById[item.id] {
                    guard existing.contentHash?.lowercased() == proof.hash,
                          proof.temporary == nil, proof.targetStamp != .absent else { return nil }
                    expected.append(existing)
                } else {
                    if unmanifestedNames.contains(item.storedName) {
                        guard proof.temporary == nil, proof.targetStamp != .absent else { return nil }
                    }
                    guard let seededItem = seeded(item, at: target, hash: proof.hash) else { return nil }
                    expected.append(seededItem)
                }
                copies.append(proof)
            } else {
                if old[item.id] != nil, diskById[item.id] == nil {
                    // A removed row can only be restored if this editor
                    // actually removed it, its bytes still exist unchanged,
                    // and no deletion tombstone was committed.
                    guard let applied = ownedRemoved[item.id], sameIdentity(item, applied),
                          verifiesBytes(applied, at: target),
                          let tombstones = completeExportTombstones(),
                          !tombstones.contains(where: { $0.attachmentId == item.id }) else { return nil }
                    restoredIds.insert(item.id)
                    expected.append(applied)
                    continue
                }
                let actual = diskById[item.id] ?? item
                if let prior = old[item.id], prior != item, prior.diaryStamp != nil || item.diaryStamp != nil {
                    // Only pose and LWW time may change. Preserve the existing writer's
                    // disk CAS, file stamps, clear guard and commit ordering.
                    guard item.isPoseUpdate(from: prior), actual == prior,
                          verifiesBytes(prior, at: target) else { return nil }
                    expected.append(item)
                    continue
                }
                if item.contentHash == nil, let filled = actual.contentHash {
                    guard observe(target), BearyEditorPreparedFile.hashFile(target, isCurrent: isCurrent) == filled.lowercased() else { return nil }
                }
                guard let seededItem = seeded(actual, at: target) else { return nil }
                expected.append(seededItem)
            }
        }
        for item in removals {
            guard isAllowedStoredName(item.storedName, in: dir) else { return nil }
            let target = dir.appendingPathComponent(item.storedName)
            let prior = priorRemoved.first { sameIdentity(item, $0) }
            let actual = diskById[item.id] ?? ownedRemoved[item.id] ?? prior ?? item
            guard observe(target), let seededItem = seeded(actual, at: target) else { return nil }
            if stamps[target] != .absent {
                // Every surviving removal target needs real current bytes,
                // not only a stale manifest hash. Unknown changed bytes are
                // preserved rather than tombstoned/deleted by this intent.
                if diskById[item.id] == nil, actual.contentHash == nil { return nil }
                guard verifiesBytes(seededItem, at: target) else { return nil }
            }
            removed.append(seededItem)
        }
        guard isCurrent(), stamps.allSatisfy({ BearyEditorPreparedFile.stamp($0.key) == $0.value }),
              copies.allSatisfy({ $0.isUnchanged() }) else { return nil }
        var index: BearyEditorPreparedFile?
        if !copies.isEmpty && !removed.isEmpty {
            guard BearyStoreSchema.mayWrite(to: meta), let prior = stamps[meta],
                  let data = BearyStoreSchema.encodeArray(expected, encoder: JSONEncoder()),
                  decodeMetaItems(data, beside: nil) == expected,
                  let staged = BearyEditorPreparedFile.prepareEditIndex(data, target: meta, prior: prior),
                  isCurrent() else { return nil }
            index = staged
        }
        return PreparedEditAttachments(entryId: entryId, accountId: accountId, expected: expected,
            removed: removed, stamps: stamps, files: copies, hasChanges: true,
            effects: effects, effectSnapshot: effectSnapshot, restoredIds: restoredIds, replacementIndex: index)
    }

    /// Hold the existing metadata lock across primary admission and the
    /// prepared sidecar commit; no new clear claim or large byte I/O inside.
    static func withPreparedEditAttachments<T>(_ plan: PreparedEditAttachments,
                                               commit: () -> T) -> T? {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard plan.effects.matches(plan.effectSnapshot),
              plan.stamps.allSatisfy({ BearyEditorPreparedFile.stamp($0.key) == $0.value }),
              plan.files.allSatisfy({ $0.isUnchanged() }) else { return nil }
        if let index = plan.replacementIndex {
            guard index.isUnchanged(), BearyStoreSchema.mayWrite(to: index.target),
                  plan.files.allSatisfy({ file in
                      BearyEditorPreparedFile.safeRestorePath(file.source)
                          && BearyEditorPreparedFile.safeRestorePath(file.target)
                          && plan.expected.contains(where: {
                              $0.storedName == file.target.lastPathComponent && $0.contentHash?.lowercased() == file.hash
                          })
                  }) else { return nil }
            tombstoneLock.lock()
            let ready = replacementTombstonesLocked(plan) != nil
            tombstoneLock.unlock()
            guard ready else { return nil }
        }
        return commit()
    }

    // Caller holds metaLock, then tombstoneLock. Rebuild against the live ledger
    // at publication, never write the pre-primary preview over concurrent changes.
    private static func replacementTombstonesLocked(_ plan: PreparedEditAttachments) -> [BearyAttachmentSyncRecord]? {
        guard !BearyPaths.restoreAdmission.blocked, isValidSyncId(plan.entryId),
              BearyStoreSchema.mayWrite(defaultsData: UserDefaults.standard.data(forKey: tombstoneKey)),
              var rows = completeExportTombstonesLocked(),
              !rows.contains(where: { plan.restoredIds.contains($0.attachmentId) }) else { return nil }
        for item in plan.removed {
            guard isValidSyncId(item.id) else { return nil }
            rows = mergingRemoval(item, entryId: plan.entryId, into: rows)
        }
        guard BearyStoreSchema.encodeArray(rows, encoder: JSONEncoder()) != nil else { return nil }
        return rows
    }

    private static func publishReplacement(_ plan: PreparedEditAttachments,
                                           index: BearyEditorPreparedFile, dir: URL) -> Bool {
        tombstoneLock.lock()
        defer { tombstoneLock.unlock() }
        guard let rows = replacementTombstonesLocked(plan),
              plan.removed.allSatisfy({ item in
                  let url = dir.appendingPathComponent(item.storedName)
                  guard let prior = plan.stamps[url] else { return false }
                  return BearyEditorPreparedFile.stamp(url) == prior
              }) else { return false }

        var committed = false
        var installed: [(BearyEditorPreparedFile, BearyDiaryAttachment)] = []
        defer {
            // Never remove installed bytes if the manifest rollback is uncertain.
            let restored = index.finishRestore(commit: committed)
            for (file, _) in installed.reversed() {
                file.finishRestore(commit: committed || !restored)
            }
        }
        for file in plan.files {
            guard let item = plan.expected.first(where: { $0.storedName == file.target.lastPathComponent }),
                  item.contentHash?.lowercased() == file.hash,
                  file.installRestore(isCurrent: { true }) else { return false }
            installed.append((file, item))
        }
        guard installed.allSatisfy({ $0.0.restoreIntact }),
              index.installRestore(isCurrent: { true }),
              index.target.isFileURL, let bytes = FileManager.default.contents(atPath: index.target.path),
              decodeMetaItems(bytes, beside: nil) == plan.expected, index.restoreIntact,
              saveAttachmentTombstonesLocked(rows) else { return false }
        committed = true
        BearyAuxStoreGuard.saveLastGood(bytes, for: index.target)
        bumpSyncCacheGeneration()
        for (_, item) in installed {
            plan.effects.record(item, added: true, from: plan.effectSnapshot)
        }
        return true
    }

    static func commitPreparedEditAttachments(_ plan: PreparedEditAttachments) -> Bool {
        guard plan.hasChanges else { return true }
        guard let dir = entryDirectory(entryId: plan.entryId, accountId: plan.accountId),
              let metaURL = entryMetaURL(entryId: plan.entryId, accountId: plan.accountId),
              BearyStoreSchema.mayWrite(to: metaURL) else { return false }
        if plan.removed.contains(where: { $0.diaryStamp != nil }) {
            let account = plan.accountId
            guard let existing = completeExportAttachments(entryId: plan.entryId,accountId: account),
                  retainedBeforeRemoval(existing,removing: Set(plan.removed.map(\.id)),entry: plan.entryId,account: account) else { return false }
        }
        if let index = plan.replacementIndex {
            guard index.target == metaURL, publishReplacement(plan, index: index, dir: dir) else { return false }
        } else {
            for file in plan.files {
                guard file.install(),
                      let item = plan.expected.first(where: { $0.storedName == file.target.lastPathComponent }),
                      item.contentHash?.lowercased() == file.hash else { return false }
                plan.effects.record(item, added: true, from: plan.effectSnapshot)
            }
            let manifestWritten: Bool
            if plan.restoredIds.isEmpty {
                manifestWritten = writeMeta(plan.expected, entryId: plan.entryId, accountId: plan.accountId)
            } else {
                // The existing lock order is metaLock -> tombstoneLock. Refuse
                // restoring a row if a real deletion won; these local proofs
                // never revoke a remote/local tombstone or guess its absence.
                tombstoneLock.lock()
                if let tombstones = completeExportTombstonesLocked(),
                   !tombstones.contains(where: { plan.restoredIds.contains($0.attachmentId) }) {
                    manifestWritten = writeMeta(plan.expected, entryId: plan.entryId, accountId: plan.accountId)
                } else {
                    manifestWritten = false
                }
                tombstoneLock.unlock()
            }
            guard manifestWritten else { return false }
        }
        if DiaryStamp.enabled, let account = plan.accountId, plan.expected.contains(where: { $0.diaryStamp != nil }) {
            _ = retainStickers(plan.expected,entry: plan.entryId,account: account)
        }
        for item in plan.removed {
            plan.effects.record(item, added: false, from: plan.effectSnapshot)
        }
        for item in plan.removed {
            guard isAllowedStoredName(item.storedName, in: dir),
                  plan.replacementIndex != nil || recordAttachmentTombstone(item, entryId: plan.entryId) else { return false }
            let url = dir.appendingPathComponent(item.storedName)
            guard let stamp = plan.stamps[url], BearyEditorPreparedFile.stamp(url) == stamp else { return false }
            if stamp != .absent {
                do { try FileManager.default.removeItem(at: url) }
                catch { return false }
            }
        }
        return true
    }

    #if DEBUG
    // Test fixture cleanup only. Production purges require a verified ledger.
    @discardableResult
    static func deleteEntryAttachments(entryId: String, accountId: Int?) -> Bool {
        deleteEntryAttachmentsForVerifiedPurge(entryId: entryId, accountId: accountId) { true }
    }
    #endif

    // Enumerate only canonical account roots, never infer ownership by hash.
    struct PurgeMedia {
        let ordinary: Set<String>
        let shelf: Set<String>
        let foreign: Set<String>
        var residual: Set<String> { ordinary.union(shelf) }
        func unproven(known: Set<String>) -> Set<String> {
            ordinary.subtracting(known).union(foreign)
        }
    }

    static func purgeMedia(account: Int) -> PurgeMedia? {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard let root = entryRootDirectory(forAccount: account,createDirectory: false),
              let names = directoryMembers(root) else { return nil }
        let ordinary = Set(names.filter { isValidSyncId($0) })
        var mine = Set<String>(), foreign = Set<String>()
        for name in names where name.hasPrefix(".sticker-library-") {
            guard let owner = shelfOwner(name),
                  let rows = directoryMembers(root.appendingPathComponent(name)) else { return nil }
            if owner == account { mine.formUnion(rows) } else { foreign.formUnion(rows) }
        }
        return PurgeMedia(ordinary: ordinary, shelf: mine, foreign: foreign)
    }

    private static func directoryMembers(_ dir: URL) -> [String]? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: dir.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { return nil }
            return try FileManager.default.contentsOfDirectory(atPath: dir.path)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            [NSFileNoSuchFileError,NSFileReadNoSuchFileError].contains(error.code) { return [] }
        catch { return nil }
    }

    private static func shelfOwner(_ name: String) -> Int? {
        let prefix = ".sticker-library-"
        guard name.hasPrefix(prefix), let id = Int(name.dropFirst(prefix.count)),
              name == prefix + String(id) else { return nil }
        return id
    }

    // A shared diary tombstone is never authority over another owner's shelf.
    private static func purgeTerminalShelves(_ entry: String,_ account: Int?,_ allowed: () -> Bool) -> Bool {
        guard allowed(), let account else { return false }
        return purgeShelf(entry, account, allowed) && allowed()
    }

    /// LAN peer purge is acknowledged only once attachment tombstones are
    /// verified and the directory is gone. A malformed table or metadata
    /// never authorizes deleting bytes (the owner purge remains retryable).
    static func deleteEntryAttachmentsForVerifiedPurge(
        entryId: String, accountId: Int?, mayRemove: () -> Bool
    ) -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId, createRootDirectory: false),
              let items = completeExportAttachments(entryId: entryId, accountId: accountId) else { return false }
        // Preserve unknown files, quarantines, symlinks and divergent
        // recovery copies; a valid but incomplete meta is not proof.
        let names: [String]
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
            guard attrs[.type] as? FileAttributeType == .typeDirectory else { return false }
            names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        } catch let error as NSError
            where error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return items.isEmpty && mayRemove() && purgeTerminalShelves(entryId,accountId,mayRemove)
        } catch { return false }
        let metaName = "meta.json"
        let backupName = metaName + ".lastgood"
        let storedNames = Set(items.map { $0.storedName })
        guard storedNames.count == items.count,
              items.allSatisfy({ isValidSyncId($0.id) && $0.size >= 0 && isAllowedStoredName($0.storedName, in: dir) }),
              Set(names).isSubset(of: storedNames.union([metaName, backupName])) else { return false }
        if names.contains(backupName) {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(backupName)),
                  BearyStoreSchema.decodeArrayForCompleteExport(
                    BearyDiaryAttachment.self, from: data, decoder: JSONDecoder()) == items else { return false }
        }
        var verifiedHashes: [String: String] = [:]
        for name in names {
            let file = dir.appendingPathComponent(name)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                  attrs[.type] as? FileAttributeType == .typeRegular else { return false }
            if let item = items.first(where: { $0.storedName == name }) {
                guard (attrs[.size] as? NSNumber)?.int64Value == Int64(item.size),
                      let hash = fileHash(at: file),
                      item.contentHash?.isEmpty != false || item.contentHash == hash else { return false }
                verifiedHashes[name] = hash
            }
        }
        if !items.isEmpty {
            tombstoneLock.lock()
            defer { tombstoneLock.unlock() }
            let defaults = UserDefaults.standard
            let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: tombstoneKey)
            guard let existing = completeExportTombstonesLocked(),
                  existing.allSatisfy({ $0.deleted != 0 }) else { return false }
            if let backup = defaults.object(forKey: backupKey) {
                guard let data = backup as? Data,
                      BearyStoreSchema.decodeArrayForCompleteExport(
                        BearyAttachmentSyncRecord.self, from: data, decoder: JSONDecoder()) == existing else { return false }
            }
            let attachmentIds = Set(items.map { $0.id })
            guard attachmentIds.count == items.count,
                  !existing.contains(where: { attachmentIds.contains($0.attachmentId) && $0.entryId != entryId }),
                  mayRemove() else { return false }
            let additions = items.map { item -> BearyAttachmentSyncRecord in
                let hash = verifiedHashes[item.storedName]
                    ?? item.contentHash.flatMap { $0.isEmpty ? nil : $0 }
                    ?? existing.first { $0.attachmentId == item.id && !$0.contentHash.isEmpty }?.contentHash ?? ""
                return BearyAttachmentSyncRecord(
                    attachmentId: item.id, entryId: entryId, contentHash: hash,
                    fileName: item.fileName, storedName: item.storedName,
                    size: Int64(item.size), mimeType: item.mimeType,
                    updatedAt: Int64(Date.nowMs), deleted: 1)
            }
            let merged = BearyAttachmentSyncRecord.merge(local: existing, remote: additions)
                .filter { $0.deleted != 0 }
            guard mayRemove(), saveAttachmentTombstonesLocked(merged, authorized: mayRemove), defaults.synchronize(),
                  completeExportTombstonesLocked() == merged,
                  let backup = defaults.data(forKey: backupKey),
                  BearyStoreSchema.decodeArrayForCompleteExport(
                    BearyAttachmentSyncRecord.self, from: backup, decoder: JSONDecoder()) == merged
            else { return false }
        }
        // Never recursively delete the directory: a backup import may
        // publish a new file outside this lock. Remove only proven paths;
        // rmdir then refuses any newly appeared unknown/recovery bytes.
        guard mayRemove() else { return false }
        do {
            for (name, hash) in verifiedHashes {
                let file = dir.appendingPathComponent(name)
                guard mayRemove(), fileHash(at: file) == hash else { return false }
                guard mayRemove(), file.path.withCString({ Darwin.unlink($0) }) == 0 else { return false }
            }
            guard mayRemove(),
                  let remaining = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
                  Set(remaining).isSubset(of: [metaName, backupName]) else { return false }
            // Backup first: a failed primary deletion is retryable without
            // a recovery-only directory that would need manual inspection.
            for name in [backupName, metaName] where remaining.contains(name) {
                let file = dir.appendingPathComponent(name)
                guard mayRemove(), let data = try? Data(contentsOf: file),
                      BearyStoreSchema.decodeArrayForCompleteExport(
                        BearyDiaryAttachment.self, from: data, decoder: JSONDecoder()) == items
                else { return false }
                guard mayRemove(), file.path.withCString({ Darwin.unlink($0) }) == 0 else { return false }
            }
            guard mayRemove() else { return false }
            let result = dir.path.withCString { Darwin.rmdir($0) }
            guard result == 0 || errno == ENOENT else { return false }
            bumpSyncCacheGeneration()
            return purgeTerminalShelves(entryId,accountId,mayRemove)
        } catch { return false }
    }

    /// 撤销某台设备的附件副本：与永久删除不同，绝不记录同步墓碑，
    /// 否则墓碑回传会删掉保留在原设备的附件。
    @discardableResult
    static func revokeEntryAttachmentReplica(entryId: String, accountId: Int?) -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId) else { return false }
        do {
            guard directoryMembers(dir) != nil, purgeShelf(entryId,accountId,{ true }) else { return false }
            var info = stat()
            if lstat(dir.path,&info) == 0 {
                try FileManager.default.removeItem(at: dir)
                bumpSyncCacheGeneration()
            }
            return lstat(dir.path,&info) != 0 && errno == ENOENT
        } catch {
            return false
        }
    }

    // MARK: - 同步集（2026-12-20 严重3）

    /// 附件墓碑表键（attachmentId -> 记录 JSON；永不清理）。
    private static let tombstoneKey = "beary.attachment.tombstones.-1"
    private static let tombstoneLock = NSLock()

    // A generation invalidates an in-flight receipt. It never certifies
    // cached rows: each new inventory must observe the primary itself.
    private static let syncCacheLock = NSLock()
    private static var syncCacheGeneration = 0

    private static func bumpSyncCacheGeneration() {
        syncCacheLock.withLock { syncCacheGeneration += 1 }
    }

    static func completeExportTombstones() -> [BearyAttachmentSyncRecord]? {
        tombstoneLock.lock()
        defer { tombstoneLock.unlock() }
        return completeExportTombstonesLocked()
    }

    static func restoreDeletionProofLocked() -> String? {
        guard completeExportTombstonesLocked() != nil else { return nil }
        return BearyCrypto.sha256Hex(UserDefaults.standard.data(forKey: tombstoneKey) ?? Data())
    }

    private static func completeExportTombstonesLocked() -> [BearyAttachmentSyncRecord]? {
        let defaults = UserDefaults.standard
        guard let value = defaults.object(forKey: tombstoneKey) else {
            return BearyAuxStoreGuard.hasExportRecoveryEvidence(forKey: tombstoneKey) ? nil : []
        }
        guard let data = value as? Data else { return nil }
        return BearyStoreSchema.decodeArrayForCompleteExport(
            BearyAttachmentSyncRecord.self, from: data, decoder: JSONDecoder())
    }

    static func attachmentTombstones() -> [BearyAttachmentSyncRecord] {
        tombstoneLock.lock()
        defer { tombstoneLock.unlock() }
        return attachmentTombstonesLocked()
    }

    /// 调用方须已持 tombstoneLock（NSLock 非递归，读-改-写
    /// 全程持锁靠这组 Locked 助手避免重入死锁）。
    private static func attachmentTombstonesLocked()
        -> [BearyAttachmentSyncRecord] {
        guard !BearyPaths.restoreAdmission.blocked else { return [] }
        // 损坏守卫（专家审计 20 主要9）：键在却整份解不出与真没有
        // 严格区分——此前回空后下一次记墓碑整表覆盖，已删附件
        // 墓碑全丢、远端活项复活。整份损坏先隔离、last-good 自愈；
        // 双坏回空但原值已隔离保留，写侧 mayOverwrite 拦覆盖。
        // D23：解码走 decodeArray（信封／裸数组兼容、逐条容错），
        // 好墓碑不被一条坏拖垮；全条皆坏按整份损坏走隔离，
        // 不 salvage 成空表。
        guard UserDefaults.standard.object(forKey: tombstoneKey) != nil
        else { return [] }
        if let data = UserDefaults.standard.data(forKey: tombstoneKey),
           let decoded = BearyStoreSchema.decodeArray(
            BearyAttachmentSyncRecord.self, from: data, decoder: JSONDecoder()),
           !(decoded.items.isEmpty && !decoded.badRawItems.isEmpty) {
            return decoded.items
        }
        // D23 高版本墓碑表解不出是版本问题不是损坏：不隔离、
        // 不自愈覆盖，原值保留，写侧 mayWrite 拒绝（只读）。
        if let data = UserDefaults.standard.data(forKey: tombstoneKey),
           BearyStoreSchema.isNewerThanSupported(data) {
            return []
        }
        BearyAuxStoreGuard.quarantineDefaultsValue(forKey: tombstoneKey)
        if BearyAuxStoreGuard.restoreDefaultsLastGood(
            forKey: tombstoneKey, validate: {
                guard let decoded = BearyStoreSchema.decodeArray(
                    BearyAttachmentSyncRecord.self, from: $0, decoder: JSONDecoder())
                else { return false }
                return !(decoded.items.isEmpty && !decoded.badRawItems.isEmpty)
            }),
           let data = UserDefaults.standard.data(forKey: tombstoneKey),
           let records = BearyStoreSchema.decodeArray(
            BearyAttachmentSyncRecord.self, from: data, decoder: JSONDecoder())?.items {
            return records
        }
        return []
    }

    @discardableResult
    private static func saveAttachmentTombstones(
        _ records: [BearyAttachmentSyncRecord]) -> Bool {
        tombstoneLock.lock()
        defer { tombstoneLock.unlock() }
        return saveAttachmentTombstonesLocked(records)
    }

    @discardableResult
    private static func saveAttachmentTombstonesLocked(
        _ records: [BearyAttachmentSyncRecord], authorized: () -> Bool = { true }) -> Bool {
        guard !BearyPaths.restoreAdmission.blocked else { return false }
        // D23：高版本墓碑表只读不写（含清空删除）。
        guard BearyStoreSchema.mayWrite(
            defaultsData: UserDefaults.standard.data(forKey: tombstoneKey)) else { return false }
        if records.isEmpty {
            UserDefaults.standard.removeObject(forKey: tombstoneKey)
            BearyAuxStoreGuard.clearDefaultsGuard(forKey: tombstoneKey)
            bumpSyncCacheGeneration()
            return true
        }
        // 写前守卫：现有值整份损坏时隔离并中止本次覆盖
        // （20 主要9）；校验走 decodeArray 认信封格式，
        // 逐条可 salvage 的不算整份损坏、放行写回。
        guard BearyAuxStoreGuard.mayOverwriteDefaultsValue(
            forKey: tombstoneKey, validate: {
                guard let decoded = BearyStoreSchema.decodeArray(
                    BearyAttachmentSyncRecord.self, from: $0, decoder: JSONDecoder())
                else { return false }
                return !(decoded.items.isEmpty && !decoded.badRawItems.isEmpty)
            }),
              let data = BearyStoreSchema.encodeArray(records, encoder: JSONEncoder()) else {
            return false
        }
        guard authorized() else { return false }
        UserDefaults.standard.set(data, forKey: tombstoneKey)
        BearyAuxStoreGuard.saveDefaultsLastGood(data, forKey: tombstoneKey)
        bumpSyncCacheGeneration()
        return true
    }

    @discardableResult
    static func recordAttachmentTombstone(
        _ item: BearyDiaryAttachment, entryId: String) -> Bool {
        // 非法 id 不记墓碑：墓碑会同步传播，毒记录不进表。
        guard isValidSyncId(item.id), isValidSyncId(entryId) else { return false }
        // 读-改-写全程同一把锁：并发删除各读旧快照再写回
        // 会互相覆盖丢墓碑，已删附件同步后复活。
        tombstoneLock.lock()
        defer { tombstoneLock.unlock() }
        let existing = attachmentTombstonesLocked()
        return saveAttachmentTombstonesLocked(mergingRemoval(item, entryId: entryId, into: existing))
    }

    private static func mergingRemoval(_ item: BearyDiaryAttachment, entryId: String,
                                       into existing: [BearyAttachmentSyncRecord]) -> [BearyAttachmentSyncRecord] {
        // 空哈希（旧 meta 删文件后补不回）不覆盖已记的
        // 真哈希：同 id 墓碑的哈希是内容身份，已知不丢。
        let hash = item.contentHash.flatMap {
            $0.isEmpty ? nil : $0
        } ?? existing.first {
            $0.attachmentId == item.id && !$0.contentHash.isEmpty
        }?.contentHash ?? ""
        let tombstone = BearyAttachmentSyncRecord(
            attachmentId: item.id, entryId: entryId,
            contentHash: hash,
            fileName: item.fileName, storedName: item.storedName,
            size: Int64(item.size), mimeType: item.mimeType,
            updatedAt: Int64(Date.nowMs),
            deleted: 1)
        let merged = BearyAttachmentSyncRecord.merge(
            local: existing, remote: [tombstone])
        return merged.filter { $0.deleted != 0 }
    }

    /// 本机同步全集：各篇 meta 活项（播种哈希/时间并写回）
    /// ＋墓碑。excludedEntryIds 为只留本机/已
    /// purge 篇，其附件与墓碑都不外发。
    // PDF export can read only the exact admitted primary diary's explicit
    // sticker attachments. Never inspect the sticker shelf, drafts, recovery
    // copies, generic media cache or any network source.
    struct PDFSticker {
        let pose: DiaryStamp
        let bytes: Data
    }
    struct PDFStickerProof {
        fileprivate let account: Int
        fileprivate let admittedIDs: Set<String>
        fileprivate let revision: UUID
        fileprivate let ticket: BearyLocalClearDurableState.LocalMutationTicket
        fileprivate let generation: Int

        var current: Bool {
            guard BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                  BearyDiaryAttachmentStore.metaLock.try() else { return false }
            defer { BearyDiaryAttachmentStore.metaLock.unlock() }
            return BearyPaths.restoreAdmission.withAttachmentRead(matching: revision) { _ in
                BearyDiaryAttachmentStore.syncCacheLock.withLock {
                    BearyDiaryAttachmentStore.syncCacheGeneration == generation
                }
            } == true
        }

        func read(entryId: String, authorized: () -> Bool) -> [PDFSticker]? {
            guard admittedIDs.contains(entryId), authorized(), current,
                  BearyDiaryAttachmentStore.metaLock.try() else { return nil }
            defer { BearyDiaryAttachmentStore.metaLock.unlock() }
            let gate = BearyPaths.restoreAdmission
            guard gate.beginAttachmentRead(matching: revision) != nil else { return nil }
            defer { gate.endAttachmentRead() }
            guard authorized(), current,
                  let dir = BearyDiaryAttachmentStore.entryDirectory(entryId:entryId,accountId:account,
                                                                      createRootDirectory:false) else { return nil }
            let meta = dir.appendingPathComponent("meta.json")
            func regularOrAbsent(_ url: URL, directory: Bool) -> Bool {
                do {
                    let values = try url.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.isDirectoryKey])
                    return values.isSymbolicLink != true && (directory ? values.isDirectory == true : values.isRegularFile == true)
                } catch let error as CocoaError {
                    return error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
                } catch { return false }
            }
            guard regularOrAbsent(dir,directory:true), regularOrAbsent(meta,directory:false),
                  let stamp = BearyEditorPreparedFile.stamp(meta),
                  let items = BearyDiaryAttachmentStore.completeExportAttachments(entryId:entryId,accountId:account),
                  Set(items.map(\.id)).count == items.count,
                  BearyEditorPreparedFile.stamp(meta) == stamp else { return nil }
            var result: [PDFSticker] = [], total = 0
            for item in items {
                // The canonical placement filename is the only sticker role
                // token. A malformed sticker marker is not an absent sticker.
                guard item.fileName.hasPrefix(DiaryStamp.prefix) else { continue }
                guard !item.id.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix),
                      let pose = item.diaryStamp, let hash = item.contentHash,
                      BearyCloudKitSync.isCanonicalPrivateMediaHash(hash),
                      item.size > 0, item.size < 8_000_000, result.count < 32,
                      item.size <= (32 << 20)-total,
                      BearyDiaryAttachmentStore.isAllowedStoredName(item.storedName,in:dir),
                      item.storedName.lowercased().hasSuffix(".pdf"),
                      authorized(), current else { return nil }
                let url = dir.appendingPathComponent(item.storedName)
                guard let values = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize == item.size,
                      let handle = try? FileHandle(forReadingFrom:url) else { return nil }
                var data = Data()
                do {
                    defer { try? handle.close() }
                    while data.count < item.size {
                        guard authorized(), current,
                              let chunk = try handle.read(upToCount:min(item.size-data.count,1 << 20)),
                              !chunk.isEmpty else { return nil }
                        data.append(chunk)
                    }
                    guard (try handle.read(upToCount:1) ?? Data()).isEmpty else { return nil }
                } catch { return nil }
                guard data.count == item.size, BearyCrypto.sha256Hex(data) == hash,
                      authorized(), current else { return nil }
                result.append(PDFSticker(pose:pose,bytes:data)); total += data.count
            }
            guard authorized(), current, BearyEditorPreparedFile.stamp(meta) == stamp else { return nil }
            return result.sorted { $0.pose.z < $1.pose.z }
        }
    }
    static func capturePDFStickerProof(account: Int, admittedIDs: Set<String>) -> PDFStickerProof? {
        guard let ticket = BearyLocalClearDurableState.captureLocalMutation(),
              let revision = BearyPaths.restoreAdmission.beginAttachmentRead() else { return nil }
        defer { BearyPaths.restoreAdmission.endAttachmentRead() }
        guard metaLock.try() else { return nil }
        defer { metaLock.unlock() }
        let receipt = PDFStickerProof(account:account,admittedIDs:admittedIDs,revision:revision,ticket:ticket,
                                     generation:syncCacheLock.withLock { syncCacheGeneration })
        return receipt.current ? receipt : nil
    }

    struct TransportInventory {
        let account: Int
        let records: [BearyAttachmentSyncRecord]
        let proof: BearyEntrySync.DiaryAdmission
        let revision: UUID
        let ticket: BearyLocalClearDurableState.LocalMutationTicket
        let generation: Int

        var current: Bool {
            BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                && BearyPaths.restoreAdmission.withAttachmentRead(matching: revision) { _ in
                    proof.current && syncCacheLock.withLock { syncCacheGeneration == generation }
                } == true
        }

        func stage(_ record: BearyAttachmentSyncRecord,
                   authorized: () -> Bool) -> BearyEditorPreparedFile? {
            guard current, record.deleted == 0, proof.permits(.attachment, record.entryId),
                  records.contains(record), authorized() else { return nil }
            let gate = BearyPaths.restoreAdmission
            guard gate.beginAttachmentRead(matching: revision) != nil else { return nil }
            defer { gate.endAttachmentRead() }
            var receipt: (URL, BearyEditorPreparedFile.Stamp)?
            if record.attachmentId.hasPrefix(shelfPrefix) {
                guard let folder = shelfFolder(record.entryId, account) else { return nil }
                let meta = folder.appendingPathComponent("meta.json")
                guard let before = BearyEditorPreparedFile.stamp(meta), before != .absent,
                      let rows = shelfItems(record.entryId, account),
                      rows.contains(where: { shelfWire($0, record.entryId) == record }),
                      BearyEditorPreparedFile.stamp(meta) == before else { return nil }
                receipt = (meta, before)
            } else if !isOverflowRecord(record) {
                guard let dir = entryDirectory(entryId: record.entryId, accountId: account, createRootDirectory: false)
                else { return nil }
                let meta = dir.appendingPathComponent("meta.json")
                guard let before = BearyEditorPreparedFile.stamp(meta), before != .absent,
                      let rows = primaryTransportRows(directory: dir, entryId: record.entryId,
                          current: { current && authorized() }),
                      rows.contains(record), BearyEditorPreparedFile.stamp(meta) == before else { return nil }
                receipt = (meta, before)
            }
            return stageTransportFile(admission: gate, revision: revision,
                hash: record.contentHash, size: record.size,
                resolve: { presentByteURL(record, accountId: account) },
                current: {
                    current && authorized() &&
                        receipt.map { BearyEditorPreparedFile.stamp($0.0) == $0.1 } != false
                })
        }
    }

    // The resolver runs only under the original inventory revision. CK and
    // LAN retain the same verified private copy, never the live pathname.
    static func stageTransportFile(admission: BearyRestoreAdmission, revision: UUID,
                                   hash: String, size: Int64, resolve: () -> URL?,
                                   current: () -> Bool) -> BearyEditorPreparedFile? {
        guard BearyCloudKitSync.isContentHash(hash), size >= 0,
              admission.beginAttachmentRead(matching: revision) != nil else { return nil }
        defer { admission.endAttachmentRead() }
        guard current(), let source = resolve(), BearyEditorPreparedFile.safeRestorePath(source),
              let file = BearyEditorPreparedFile.prepare(source: source,
                  target: BearyPaths.temporary.appendingPathComponent(UUID().uuidString),
                  allowReplacement: false, isCurrent: current),
              file.bytes == size, file.hash == hash, file.temporary != nil,
              file.isUnchanged(), current() else { return nil }
        return file
    }

    // Read the primary before resolving any payload. Never seed the store,
    // quarantine, restore last-good, or use a display/cache result here.
    static func primaryTransportRows(directory: URL, entryId: String,
                                     incoming: [BearyAttachmentSyncRecord] = [],
                                     current: () -> Bool) -> [BearyAttachmentSyncRecord]? {
        typealias File = BearyEditorPreparedFile
        let meta = directory.appendingPathComponent("meta.json")
        guard current(), isValidSyncId(entryId), File.safeRestorePath(directory),
              let folder = File.stamp(directory), let primary = File.stamp(meta) else { return nil }
        func valid() -> Bool {
            current() && File.stamp(directory) == folder && File.stamp(meta) == primary
        }
        if primary == .absent {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
                  valid() else { return nil }
            // Only apply may already have installed the first incoming bytes.
            // They are not local rows. Never infer an ID from a file name.
            for name in names {
                guard isAllowedStoredName(name, in: directory),
                      let row = incoming.first(where: {
                          $0.entryId == entryId && $0.deleted == 0 && $0.storedName == name
                              && isValidSyncRecord($0) && !isOverflowRecord($0)
                      }) else { return nil }
                let url = directory.appendingPathComponent(name)
                guard let before = File.stamp(url),
                      case .present(_, _, let mode, _, _, _, _, _) = before,
                      mode & UInt16(S_IFMT) == UInt16(S_IFREG),
                      File.hashFile(url, isCurrent: valid) == row.contentHash,
                      File.stamp(url) == before, valid() else { return nil }
            }
            return []
        }
        guard case .present(_, _, let mode, _, _, _, _, _) = primary,
              mode & UInt16(S_IFMT) == UInt16(S_IFREG),
              let raw = try? Data(contentsOf: meta),
              let items = BearyStoreSchema.decodeArrayForCompleteExport(
                BearyDiaryAttachment.self, from: raw, decoder: JSONDecoder()), valid(),
              Set(items.map { $0.id }).count == items.count,
              Set(items.map { $0.storedName.lowercased() }).count == items.count else { return nil }
        var result: [BearyAttachmentSyncRecord] = []
        for item in items {
            guard valid(), isValidSyncId(item.id), item.size >= 0,
                  isAllowedStoredName(item.storedName, in: directory) else { return nil }
            var digest = item.contentHash
            var version = item.updatedAt
            if digest == nil || version == nil {
                let file = directory.appendingPathComponent(item.storedName)
                guard File.safeRestorePath(file), let stamp = File.stamp(file),
                      case .present(_, _, let mode, let size, let seconds, let nanos, _, _) = stamp,
                      mode & UInt16(S_IFMT) == UInt16(S_IFREG), size == Int64(item.size),
                      let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                      (attrs[.referenceCount] as? NSNumber)?.intValue == 1,
                      let hash = File.hashFile(file, isCurrent: valid),
                      digest == nil || digest == hash, File.stamp(file) == stamp, valid() else { return nil }
                digest = hash
                if version == nil {
                    guard seconds > 0, seconds < Int.max / 1000 else { return nil }
                    version = Int64(seconds * 1000 + nanos / 1_000_000)
                }
            }
            guard let digest, let version, version >= 0 else { return nil }
            let row = BearyAttachmentSyncRecord(attachmentId: item.id, entryId: entryId,
                contentHash: digest, fileName: item.fileName, storedName: item.storedName,
                size: Int64(item.size), mimeType: item.mimeType, updatedAt: version, deleted: 0)
            guard isValidSyncRecord(row), !isOverflowRecord(row) else { return nil }
            result.append(row)
        }
        guard valid(), (try? Data(contentsOf: meta)) == raw, valid() else { return nil }
        return result
    }

    static func transportInventory(accountId: Int, proof: BearyEntrySync.DiaryAdmission) -> TransportInventory? {
        let admission = BearyPaths.restoreAdmission
        guard let ticket = BearyLocalClearDurableState.captureLocalMutation(),
              let revision = admission.beginAttachmentRead() else { return nil }
        defer { admission.endAttachmentRead() }
        let generation = syncCacheLock.withLock { syncCacheGeneration }
        func current() -> Bool {
            proof.current && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                && syncCacheLock.withLock { generation == syncCacheGeneration }
        }
        guard current(), let records = primaryRecords(accountId: accountId, excluded: proof.excluded, strict: true,
            includes: { proof.permits(.attachment, $0) }, current: current), current() else { return nil }
        let result = TransportInventory(account: accountId, records: records, proof: proof,
            revision: revision, ticket: ticket, generation: generation)
        return result.current ? result : nil
    }

    private static func primaryRecords(accountId: Int?, excluded: Set<String>, strict: Bool = false,
                                       incoming: [String: [BearyAttachmentSyncRecord]] = [:],
                                       includes: (String) -> Bool, current: () -> Bool)
        -> [BearyAttachmentSyncRecord]? {
        typealias File = BearyEditorPreparedFile
        guard current(), let root = entryRootDirectory(forAccount: accountId, createDirectory: false),
              File.safeRestorePath(root), let stamp = File.stamp(root),
              let deleted = completeExportTombstones() else { return nil }
        var records: [BearyAttachmentSyncRecord] = []
        if stamp != .absent {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return nil }
            for id in names where isValidSyncId(id) && !excluded.contains(id) && includes(id) {
                guard current(), let rows = primaryTransportRows(
                    directory: root.appendingPathComponent(id, isDirectory: true),
                    entryId: id, incoming: incoming[id] ?? [], current: current) else { return nil }
                records += rows
            }
        }
        guard Set(records.map { $0.attachmentId }).count == records.count,
              current(), let overflow = localOverflowRecords(accountId: accountId, excludedEntryIds: excluded, strict: strict),
              File.stamp(root) == stamp, current() else { return nil }
        if DiaryStamp.enabled, let accountId {
            guard let library = shelfRecords(accountId, excluded: excluded, includes: includes, current: current),
                  current(), File.stamp(root) == stamp else { return nil }
            records += library
        }
        records += deleted.filter { isValidSyncRecord($0) && !excluded.contains($0.entryId) && includes($0.entryId) }
        records += overflow.filter { includes($0.entryId) }
        return BearyAttachmentSyncRecord.merge(local: records, remote: [])
    }

    // Compatibility for local callers only. No outbound path accepts this fallback.
    static func syncRecords(accountId: Int?, excludedEntryIds: Set<String>) -> [BearyAttachmentSyncRecord] {
        BearyPaths.restoreAdmission.withAttachmentRead { _ in
            primaryRecords(accountId: accountId, excluded: excludedEntryIds,
                           includes: { _ in true }, current: { true }) ?? []
        } ?? []
    }

    /// 合并远端全集落本机：活项写 meta（字节由 transport
    /// 先行落盘，缺字节项 meta 照写、详情读不到文件时按
    /// 缺失处理，下轮补字节），墓碑删 meta 项与字节并记
    /// 本机墓碑表。回合并集；任一落盘失败回 nil，调用方
    /// 必须记失败重试，绝不把没落盘当同步成功。
    @discardableResult
    static func applyRemoteAttachments(
        _ remote: [BearyAttachmentSyncRecord], accountId: Int?,
        excludedEntryIds: Set<String>, inventory: TransportInventory? = nil) -> [BearyAttachmentSyncRecord]? {
        let interval = BearyPerf.begin(BearyPerf.Name.syncAttachmentApply)
        defer { BearyPerf.end(interval) }
        let admission = BearyPaths.restoreAdmission
        guard admission.beginAttachmentRead() != nil else { return nil }
        defer { admission.endAttachmentRead() }
        if let inventory {
            guard inventory.account == accountId, inventory.current,
                  inventory.proof.excluded == excludedEntryIds else { return nil }
        }
        func admitted(_ id: String) -> Bool {
            inventory?.proof.permits(.attachment, id) ?? true
        }
        guard let barriers = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId ?? -1) else { return nil }
        let excludedEntryIds = excludedEntryIds.union(barriers.filter { $0.value == .purge }.keys)
        for record in remote where record.attachmentId.hasPrefix(shelfPrefix) && !excludedEntryIds.contains(record.entryId) {
            guard DiaryStamp.enabled, let accountId, let item = shelfItem(record),
                  shelfAccount(item,entry: record.entryId) == accountId else { return nil }
        }
        let remote = remote.filter { admitted($0.entryId) }.map { BearyClockClamp.attachment($0) }
        let generation = syncCacheLock.withLock { syncCacheGeneration }
        func currentGeneration() -> Bool {
            inventory?.current != false && syncCacheLock.withLock { generation == syncCacheGeneration }
        }
        // Verify the original primary and any first-install files before
        // taking the writer lock. A conflicting writer invalidates the scan.
        guard let local = primaryRecords(accountId: accountId, excluded: excludedEntryIds,
            strict: inventory != nil, incoming: Dictionary(grouping: remote, by: { $0.entryId }),
            includes: admitted, current: currentGeneration) else { return nil }
        metaLock.lock()
        defer { metaLock.unlock() }
        guard currentGeneration() else { return nil }
        // D24：入库前钳未来时间戳（合并算法不动）。
        var merged = BearyAttachmentSyncRecord.merge(
            local: local, remote: remote.filter {
                isValidSyncRecord($0)
                    && !excludedEntryIds.contains($0.entryId)
            })
        // 溢出记录与本机篇清单对账：篇已编辑到该位置不再是
        // 这张图（删图/重排/降到 12 张内）且本机篇不旧于记录
        // 时，活记录转墓碑随墓碑表下一轮传播，云端/对端旧
        // 字节记录收敛删除；本机篇更旧时记录可能来自尚未
        // 到达的新版篇，不动它。字节本身留在媒体缓存不删
        // （内容寻址，别篇可能共用同一哈希）。
        if let accountId,
           let entries = BearyEntrySyncStore.loadReadableEntries(
               accountId: accountId) {
            var entryById: [String: Entry] = [:]
            for entry in entries {
                if let id = entry.id { entryById[id] = entry }
            }
            merged = merged.map { record in
                guard record.deleted == 0,
                      let overflow = overflowMedia(of: record),
                      let entry = entryById[record.entryId],
                      Int64(entry.updatedAt ?? entry.createdAt ?? 0)
                        >= record.updatedAt else { return record }
                let images = entry.images ?? []
                let stillCurrent = overflow.index < images.count
                    && images[overflow.index] == overflow.imageKey
                    && (overflow.kind == .image
                        || entry.liveVideos?[overflow.imageKey]
                            == record.contentHash)
                guard !stillCurrent else { return record }
                // 同槽位已被新图/新实况占住时不转墓碑：新活
                // 记录同 id、同 updatedAt 靠 LWW 覆盖旧活，
                // 转墓碑会在同毫秒 tie-break 里反杀新图
                // （本机新字节暂缺位时尤其）。只在槽位已空
                // （删图降到该位置之外、或实况已移除）时墓碑。
                let slotOccupied = overflow.index < images.count
                    && (overflow.kind == .image
                        || entry.liveVideos?[images[overflow.index]]
                            != nil)
                guard !slotOccupied else { return record }
                var tombstone = record
                tombstone.deleted = 1
                tombstone.updatedAt = max(
                    record.updatedAt,
                    Int64(entry.updatedAt ?? entry.createdAt ?? 0))
                return tombstone
            }
        }
        // 远端宣称 size 不可信：字节已验真在位的活项以实测
        // 校正后再落 meta／回合并集，显示与下一轮推回都用
        // 真值，不把错 size 写进 meta 永久挂着（R3 01 S-02）。
        merged = merged.map {
            correctingSize($0, accountId: accountId)
        }
        // Remote tombstones (including old clients) must not escape to the
        // tombstone table before all affected placement receipts succeed.
        let ordinary = merged.filter { !isOverflowRecord($0) && !$0.attachmentId.hasPrefix(shelfPrefix) }
        guard preflightRemoteRemovals(ordinary,accountId: accountId) else { return nil }
        // 墓碑表全量覆盖时保留排除篇的本地墓碑：它们不
        // 外发但永不清理，删了取消排除后远端附件会复活。
        // 读保留集＋合并＋写回同一把锁，与并发记墓碑不
        // 互相覆盖（同 recordAttachmentTombstone 口径）。
        let mergedOwners = Set(merged.map { $0.entryId })
        tombstoneLock.lock()
        guard syncCacheLock.withLock({ syncCacheGeneration == generation }),
              let existing = completeExportTombstonesLocked() else {
            tombstoneLock.unlock()
            return nil
        }
        let keptExcluded = existing.filter {
            excludedEntryIds.contains($0.entryId) || !mergedOwners.contains($0.entryId)
        }
        var ok = saveAttachmentTombstonesLocked(
            BearyAttachmentSyncRecord.merge(
                local: keptExcluded,
                remote: merged.filter { $0.deleted != 0 }))
        tombstoneLock.unlock()
        guard ok else { return nil }
        // 溢出记录只带字节、不进附件 meta（详情页附件列表
        // 不该出现日记图片）；墓碑已在上面并入墓碑表。
        let members = merged.filter { $0.attachmentId.hasPrefix(shelfPrefix) }
        for (entry,records) in Dictionary(grouping: members,by: { $0.entryId }) {
            guard let accountId, mergeShelf(records,entry: entry,account: accountId) else { return nil }
        }
        let metaMerged = ordinary
        let byEntry = Dictionary(grouping: metaMerged, by: { $0.entryId })
        for (entryId, entryRecords) in byEntry {
            let live = entryRecords.filter { $0.deleted == 0 }
            guard let dir = entryDirectory(entryId: entryId, accountId: accountId, createRootDirectory: false),
                  let stamp = BearyEditorPreparedFile.stamp(dir.appendingPathComponent("meta.json"))
            else { return nil }
            let current: [BearyDiaryAttachment]
            if stamp == .absent {
                current = []
            } else {
                guard let original = completeExportAttachments(entryId: entryId, accountId: accountId)
                else { return nil }
                current = original
            }
            var items = live.map {
                BearyDiaryAttachment(
                    id: $0.attachmentId, fileName: $0.fileName,
                    storedName: $0.storedName, size: Int($0.size),
                    mimeType: $0.mimeType, contentHash: $0.contentHash,
                    updatedAt: $0.updatedAt)
            }
            // 同步飞行期本机刚加的附件不在 merged 里（14 N1）：
            // current 里 merged 未提及、字节在位的新项保留，不被
            // 旧 merged 覆盖成孤儿；已删项字节不在，不复活。
            let mentionedIds = Set(entryRecords.map { $0.attachmentId })
            for item in current where !mentionedIds.contains(item.id) {
                if let url = entryFileURL(
                    for: item, entryId: entryId, accountId: accountId),
                   let size = (try? FileManager.default
                       .attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
                   size.intValue == item.size {
                    items.append(item)
                }
            }
            // 没变化的篇不重写 meta（原子写+回读+last-good 全套）；
            // 直写 meta 不走 saveEntryAttachments：合并终态
            // 不是用户删除，不重复记墓碑。
            let unchanged = items.sorted { $0.id < $1.id }
                == current.sorted { $0.id < $1.id }
            if !unchanged, !writeMetaDirect(
                items, entryId: entryId, accountId: accountId) {
                ok = false
                continue
            }
            for record in entryRecords where record.deleted != 0 {
                if let item = current.first(where: { $0.id == record.attachmentId }),
                   !items.contains(where: { $0.storedName == item.storedName }),
                   let url = entryFileURL(
                    for: item, entryId: entryId, accountId: accountId) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
        return ok ? merged : nil
    }

    @discardableResult
    private static func writeMetaDirect(
        _ items: [BearyDiaryAttachment], entryId: String,
        accountId: Int?) -> Bool {
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId),
              let metaURL = entryMetaURL(entryId: entryId, accountId: accountId)
        else { return false }
        if items.isEmpty {
            // 空终态同 saveEntryAttachments 止血口径：墓碑
            // 文件调用方已逐项删，这里只删 meta 与
            // last-good，隔离文件与未列出字节保留，目录
            // 空了才删；目录本不存在即已达终态。
            guard FileManager.default.fileExists(atPath: dir.path)
            else { return true }
            guard BearyStoreSchema.mayWrite(to: metaURL) else { return false }
            try? FileManager.default.removeItem(at: metaURL)
            try? FileManager.default.removeItem(
                at: BearyAuxStoreGuard.lastGoodURL(for: metaURL))
            let remaining = FileManager.default.fileNames(in: dir)
            if remaining.isEmpty {
                try? FileManager.default.removeItem(at: dir)
            }
            return !FileManager.default.fileExists(atPath: metaURL.path)
        }
        // 非空走 writeMeta：原子写＋last-good＋回读校验，
        // 与本机写同口径，不再直写绕过附属 store 守卫。
        return writeMeta(items, entryId: entryId, accountId: accountId)
    }

    /// 字节在位判定（第 2 组增量化）：meta 已存 contentHash＋size，
    /// 常态只 stat 存在＋size 对得上即在位，不再每轮整文件哈希
    /// 全部附件。装入路径 installAttachmentFile/Bytes 的验哈希
    /// 保留——推错字节对端装入时仍会被哈希拦下；同 size 损坏
    /// 不再靠每轮哈希自愈，换来同步轮从读全部字节降到 stat。
    /// size 是 contentHash 的派生值、远端宣称不可信（R3 审计
    /// 01 S-02）：size 对不上但文件在位时整文件验哈希，哈希
    /// 对得上即字节在位（宣称 size 写错不许让附件腿每轮判
    /// 缺字节整腿失败）；哈希对不上仍按缺字节。验哈希只在
    /// size 不符的异常路径跑，常态仍是 stat。
    static func presentByteURL(
        _ record: BearyAttachmentSyncRecord, accountId: Int?) -> URL? {
        // 溢出字节住媒体缓存（内容寻址，显示按图 key 读），
        // 不住附件目录。
        let url: URL?
        if record.attachmentId.hasPrefix(shelfPrefix) {
            guard DiaryStamp.enabled, let accountId, let item = shelfItem(record),
                  let url = shelfURL(item,entry: record.entryId,account: accountId),
                  fileHash(at: url) == record.contentHash else { return nil }
            return url
        }
        if isOverflowRecord(record) {
            url = BearyCloudKitSync.localMediaFileURL(
                forKey: record.contentHash)
        } else {
            let item = BearyDiaryAttachment(
                id: record.attachmentId, fileName: record.fileName,
                storedName: record.storedName, size: Int(record.size),
                mimeType: record.mimeType)
            url = entryFileURL(
                for: item, entryId: record.entryId, accountId: accountId)
        }
        guard let url,
              let size = (try? FileManager.default
                  .attributesOfItem(atPath: url.path))?[.size]
                  as? NSNumber
        else { return nil }
        if size.int64Value == record.size { return url }
        return fileHash(at: url) == record.contentHash ? url : nil
    }

    /// 以实测字节数校正记录 size（远端宣称不可信，见
    /// presentByteURL）：字节验真在位才校正，缺字节／哈希
    /// 不符原样返回，不拿损坏文件的长度冒充真值。校正后
    /// 的记录随 meta 落盘，下一轮同步以本机校正版推回对端
    /// 收敛（merge 同戳不比 size，见 BearySyncTransport）。
    static func correctingSize(
        _ record: BearyAttachmentSyncRecord, accountId: Int?
    ) -> BearyAttachmentSyncRecord {
        guard record.deleted == 0,
              let url = presentByteURL(record, accountId: accountId),
              let size = (try? FileManager.default
                  .attributesOfItem(atPath: url.path))?[.size]
                  as? NSNumber, size.int64Value != record.size
        else { return record }
        var corrected = record
        corrected.size = size.int64Value
        return corrected
    }

    /// 本机缺字节的活项（文件不在或 size 对不上）。
    static func missingByteRecords(
        _ records: [BearyAttachmentSyncRecord], accountId: Int?)
        -> [BearyAttachmentSyncRecord] {
        BearyPerf.measure(BearyPerf.Name.syncAttachmentMissing) {
            records.filter {
                $0.deleted == 0 && presentByteURL($0, accountId: accountId) == nil
            }
        }
    }

    /// 字节落盘（验哈希后原子换入附件目录）。
    @discardableResult
    static func installAttachmentBytes(
        _ data: Data, record: BearyAttachmentSyncRecord,
        accountId: Int?) -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard let barriers = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId ?? -1),
              barriers[record.entryId] != .purge else { return false }
        guard BearyCrypto.sha256Hex(data) == record.contentHash else {
            return false
        }
        if record.attachmentId.hasPrefix(shelfPrefix) {
            return DiaryStamp.enabled && installShelf(data,record,accountId)
        }
        if isOverflowRecord(record) {
            // 溢出字节装入媒体缓存（哈希即文件名，装入验哈希）。
            let temp = BearyPaths.temporary.appendingPathComponent(
                "beary-overflow-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temp) }
            do { try data.writeAtomically(to: temp) }
            catch { return false }
            return BearyCloudKitSync.installMediaFile(
                from: temp, expectedHash: record.contentHash)
        }
        let item = BearyDiaryAttachment(
            id: record.attachmentId, fileName: record.fileName,
            storedName: record.storedName, size: Int(record.size),
            mimeType: record.mimeType)
        guard let dir = entryDirectory(
                entryId: record.entryId, accountId: accountId),
              let url = entryFileURL(
                for: item, entryId: record.entryId, accountId: accountId),
              preserveBeforeReplacement(url,entry: record.entryId,account: accountId)
        else { return false }
        do {
            try FileManager.ensureDirectory(at: dir)
            try data.writeAtomically(to: url)
            return true
        } catch {
            return false
        }
    }

    /// 本机字节文件（推对端用，大附件不进内存；在位判定走 stat，
    /// 对端装入时验哈希，见 presentByteURL）。
    static func attachmentFileURL(
        _ record: BearyAttachmentSyncRecord, accountId: Int?) -> URL? {
        presentByteURL(record, accountId: accountId)
    }

    /// 字节文件落盘（验哈希后拷贝换入，大附件不进内存）。
    @discardableResult
    // Only link to an absent name. Never replace the bytes of an incumbent
    // reader before metadata CAS. A divergent same-name revision is a conflict.
    static func commitDAVDocuments(account:Int,id:String,prior:[BearyDiaryAttachment],
                                   priorDeletes:[BearyAttachmentSyncRecord],records:[BearyAttachmentSyncRecord],
                                   files:[String:URL],authorized:() -> Bool) -> Bool {
        let ordinary = records.filter { !isOverflowRecord($0) }
        let live = ordinary.filter { $0.deleted == 0 }
        let desired = live.map { BearyDiaryAttachment(id:$0.attachmentId,fileName:$0.fileName,storedName:$0.storedName,
            size:Int($0.size),mimeType:$0.mimeType,contentHash:$0.contentHash,updatedAt:$0.updatedAt) }
        guard authorized(),records.allSatisfy({ $0.entryId == id && isValidSyncRecord($0) }),
              Set(desired.map(\.storedName)).count == desired.count,
              Set(prior.map(\.id)).isSubset(of:Set(ordinary.map(\.attachmentId))) else { return false }
        metaLock.lock();defer { metaLock.unlock() }
        guard let existing = completeExportAttachments(entryId:id,accountId:account),existing == prior || existing == desired,
              let dir = entryDirectory(entryId:id,accountId:account),authorized() else { return false }
        for item in existing {
            guard let url = entryFileURL(for:item,entryId:id,accountId:account),let h = item.contentHash,
                  BearyCloudKitSync.verifyMediaFile(at:url,expectedHash:h,expectedSize:Int64(item.size)) else { return false }
        }
        tombstoneLock.lock();defer { tombstoneLock.unlock() }
        guard let all = completeExportTombstonesLocked() else { return false }
        let deleted = records.filter { $0.deleted != 0 }
        let before = priorDeletes.filter { $0.entryId == id },now = all.filter { $0.entryId == id }
        let target = BearyAttachmentSyncRecord.merge(local:before,remote:deleted)
        guard now == before || now.sorted(by:{ $0.attachmentId < $1.attachmentId }) == target,
              all.allSatisfy({ d in d.entryId == id || !records.contains(where:{ $0.attachmentId == d.attachmentId }) }),authorized() else { return false }
        if existing.isEmpty && !desired.isEmpty {
            guard writeMeta([],entryId:id,accountId:account) else { return false }
        }
        for item in desired {
            guard authorized(),let h = item.contentHash,let input = files[h],
                  let dest = entryFileURL(for:item,entryId:id,accountId:account),isAllowedStoredName(item.storedName,in:dir) else { return false }
            if !FileManager.default.fileExists(atPath:dest.path) {
                guard !existing.contains(where:{ $0.storedName == item.storedName }),
                      input.path.withCString({ src in dest.path.withCString { dst in clonefile(src,dst,UInt32(CLONE_NOFOLLOW)) } }) == 0 else { return false }
            }
            guard DAVRestoreJournal.syncFile(dest),BearyCloudKitSync.verifyMediaFile(at:dest,expectedHash:h,expectedSize:Int64(item.size)) else { return false }
        }
        let merged = BearyAttachmentSyncRecord.merge(local:all,remote:deleted)
        guard authorized(),completeExportTombstonesLocked() == all,
              merged == all || (saveAttachmentTombstonesLocked(merged) && UserDefaults.standard.synchronize()),
              completeExportTombstonesLocked() == merged,authorized(),
              completeExportAttachments(entryId:id,accountId:account) == existing,
              existing == desired || writeMeta(desired,entryId:id,accountId:account),
              completeExportAttachments(entryId:id,accountId:account) == desired else { return false }
        return authorized()
    }
    static func installAttachmentFile(
        from source: URL, record: BearyAttachmentSyncRecord,
        accountId: Int?) -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard let barriers = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId ?? -1),
              barriers[record.entryId] != .purge else { return false }
        guard fileHash(at: source) == record.contentHash else { return false }
        if record.attachmentId.hasPrefix(shelfPrefix) {
            guard DiaryStamp.enabled, shelfItem(record) != nil,
                  let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  Int64(size) == record.size, let bytes = try? Data(contentsOf: source) else { return false }
            return installShelf(bytes,record,accountId)
        }
        if isOverflowRecord(record) {
            return BearyCloudKitSync.installMediaFile(
                from: source, expectedHash: record.contentHash)
        }
        let item = BearyDiaryAttachment(
            id: record.attachmentId, fileName: record.fileName,
            storedName: record.storedName, size: Int(record.size),
            mimeType: record.mimeType)
        guard let dir = entryDirectory(
                entryId: record.entryId, accountId: accountId),
              let url = entryFileURL(
                for: item, entryId: record.entryId, accountId: accountId),
              preserveBeforeReplacement(url,entry: record.entryId,account: accountId)
        else { return false }
        do {
            try FileManager.ensureDirectory(at: dir)
            let temp = dir.appendingPathComponent(
                ".install-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: source, to: temp)
            try FileManager.replaceItemOrMove(at: temp, to: url)
            return true
        } catch {
            return false
        }
    }

    /// 本机字节（推对端用；哈希对不上不推）。
    static func attachmentData(
        _ record: BearyAttachmentSyncRecord, accountId: Int?) -> Data? {
        if record.attachmentId.hasPrefix(shelfPrefix) {
            guard let url = presentByteURL(record,accountId: accountId), let bytes = try? Data(contentsOf: url),
                  BearyCrypto.sha256Hex(bytes) == record.contentHash else { return nil }
            return bytes
        }
        if isOverflowRecord(record) {
            guard let data = BearyCloudKitSync.localMediaData(
                    forKey: record.contentHash),
                  BearyCrypto.sha256Hex(data) == record.contentHash
            else { return nil }
            return data
        }
        let item = BearyDiaryAttachment(
            id: record.attachmentId, fileName: record.fileName,
            storedName: record.storedName, size: Int(record.size),
            mimeType: record.mimeType)
        guard let url = entryFileURL(
            for: item, entryId: record.entryId, accountId: accountId),
              let data = try? Data(contentsOf: url),
              BearyCrypto.sha256Hex(data) == record.contentHash
        else { return nil }
        return data
    }

    // MARK: - 片5：本地桶（-1）附件并入账号
    //
    // 已发布篇附件目录（beary_entry_attachments_-1/<entryId>/，
    // meta.json 随目录走）整目录拷贝，目标已有同篇目录优先不覆盖；
    // 草稿附件文件一并拷贝——草稿腿只搬草稿与图片，不拷则并入账号
    // 的草稿丢附件。拷贝式并入、源不清，全部成功后由条目腿调
    // clearLocalBucketSource 清已发布篇源目录（草稿附件源不清：
    // 草稿腿成败独立，源草稿若还在 -1 桶，附件须跟着留）。
    // 任一拷贝失败返回 false，源保留下次登录重试（幂等）。

    /// 单桶迁移：存量账号附件（已发布篇目录＋草稿附件文件）拷入单桶，
    /// 目标同名优先，源不删。
    @discardableResult
    static func mergeLegacyBucket(from sourceAccountId: Int, excludingEntryIds: Set<String>,
                                  phase: BearyLegacyMediaProof.Phase = .publish) -> Bool {
        let targetId = BearyEntrySyncStore.localBucketAccountId
        if sourceAccountId == targetId { return true }
        guard let base = BearyPaths.restoredStoreRoot else { return false }
        return BearyLegacyMediaProof.transferChildren(
            from: base.appendingPathComponent("\(entryDirectoryName)_\(sourceAccountId)", isDirectory: true),
            to: base.appendingPathComponent("\(entryDirectoryName)_\(targetId)", isDirectory: true),
            kind: .directory, excluding: excludingEntryIds, phase: phase)
            && BearyLegacyMediaProof.transferChildren(
                from: base.appendingPathComponent("\(draftDirectoryName)_\(sourceAccountId)", isDirectory: true),
                to: base.appendingPathComponent("\(draftDirectoryName)_\(targetId)", isDirectory: true),
                kind: .regular, phase: phase)
    }

    @discardableResult
    static func mergeLocalBucket(into targetAccountId: Int, excludingEntryIds: Set<String>) -> Bool {
        let sourceAccountId = BearyEntrySyncStore.localBucketAccountId
        if targetAccountId == sourceAccountId { return true }
        guard targetAccountId != sourceAccountId else { return false }
        var ok = true
        // 已发布篇附件：逐篇目录拷贝。
        if let sourceRoot = entryRootDirectory(forAccount: sourceAccountId),
           FileManager.default.fileExists(atPath: sourceRoot.path) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: sourceRoot.path),
                  let targetRoot = entryRootDirectory(forAccount: targetAccountId) else { return false }
            for name in names where !excludingEntryIds.contains(name) {
                let sourceDir = sourceRoot.appendingPathComponent(name, isDirectory: true)
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: sourceDir.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let destination = targetRoot.appendingPathComponent(name, isDirectory: true)
                if FileManager.default.fileExists(atPath: destination.path) { continue }
                do {
                    try FileManager.ensureDirectory(at: targetRoot)
                    try FileManager.default.copyItem(at: sourceDir, to: destination)
                } catch {
                    // 半截目录删掉，免重试时被“目标已有”跳过成残缺附件。
                    try? FileManager.default.removeItem(at: destination)
                    ok = false
                }
            }
        }
        // 草稿附件：逐文件拷贝，目标同名优先。
        if let sourceDraftDir = draftDirectory(forAccount: sourceAccountId),
           FileManager.default.fileExists(atPath: sourceDraftDir.path) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: sourceDraftDir.path),
                  let targetDraftDir = draftDirectory(forAccount: targetAccountId) else { return false }
            for name in names {
                let destination = targetDraftDir.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: destination.path) { continue }
                do {
                    try FileManager.ensureDirectory(at: targetDraftDir)
                    try FileManager.default.copyItem(
                        at: sourceDraftDir.appendingPathComponent(name), to: destination)
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    ok = false
                }
            }
        }
        return ok
    }

    /// 并入全部成功后清源：删 -1 桶已发布篇附件根目录
    /// （草稿附件目录不在此列，见上）。
    static func clearLocalBucketSource() {
        // 单桶后 -1 即活桶，清源等于删活数据；保留空实现防旧调用误删。
    }
}

// Library copies are distinct attachments, scoped to a source for exclusion,
// authorization and purge. The unsupported storedName is deliberately NOT a
// normal UUID.pdf. Old decoders cannot turn it into a second diary placement.
extension BearyDiaryAttachmentStore {
    // Under metaLock, never re-create a purged owner from a delayed byte
    // callback, a historical manifest, or a backup restore.
    private static func permitsShelfWrite(_ entry: String, _ account: Int) -> Bool {
        guard let records = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: account) else { return false }
        return records[entry] != .purge && !BearyLocalClearDurableState.hasUnresolved
    }

    private static func mergeShelf(_ records: [BearyAttachmentSyncRecord],entry: String,account: Int) -> Bool {
        guard permitsShelfWrite(entry,account), let dir = shelfFolder(entry,account), let old = shelfItems(entry,account) else { return false }
        let union = BearyAttachmentSyncRecord.merge(local: old.map { shelfWire($0,entry) },remote: records)
        let items = union.compactMap { shelfItem($0) }
        guard items.count == union.count, items.allSatisfy({ shelfAccount($0,entry: entry) == account }) else { return false }
        return old == items || writeManifest(items,in: dir)
    }
    static func restoreShelf(_ item: BearyDiaryAttachment,from source: URL,entry: String,account: Int) -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard DiaryStamp.enabled, shelfAccount(item,entry: entry) == account else { return false }
        let record = BearyClockClamp.attachment(shelfWire(item,entry))
        return installAttachmentFile(from: source,record: record,accountId: account)
            && mergeShelf([record],entry: entry,account: account)
    }
    private static func purgeShelf(_ entry: String,_ account: Int?,_ allowed: () -> Bool) -> Bool {
        guard let account else { return !DiaryStamp.enabled }
        guard let dir = shelfFolder(entry,account) else { return false }
        do {
            let parent = try FileManager.default.attributesOfItem(atPath: dir.deletingLastPathComponent().path)
            guard parent[.type] as? FileAttributeType == .typeDirectory else { return false }
            let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
            guard attrs[.type] as? FileAttributeType == .typeDirectory else { return false }
            #if DEBUG
            if Thread.current.threadDictionary["BearyPurgeFailurePath"] as? String == dir.path { return false }
            #endif
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            // Primary wins normal reads. A previous last-good generation is
            // independent evidence of ownership, never a veto on erasure.
            // Also accept a hash-verified orphan from a crash before meta.
            for name in names {
                let url = dir.appendingPathComponent(name)
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attrs[.type] as? FileAttributeType == .typeRegular else { return false }
                if name.hasSuffix(".pdf") {
                    let digest = String(name.dropLast(4))
                    guard isContentHash(digest), fileHash(at: url) == digest else { return false }
                } else {
                    guard ["meta.json","meta.json.lastgood"].contains(name),
                          let items = BearyStoreSchema.decodeArrayForCompleteExport(
                            BearyDiaryAttachment.self,from: try Data(contentsOf: url),decoder: JSONDecoder()),
                          items.allSatisfy({ shelfAccount($0,entry: entry) == account }) else { return false }
                }
            }
            for name in names.filter({ $0.hasSuffix(".pdf") }) + names.filter({ !$0.hasSuffix(".pdf") }).sorted(by: >) {
                guard allowed() else { return false }
                guard dir.appendingPathComponent(name).path.withCString({ Darwin.unlink($0) }) == 0 else { return false }
            }
            guard allowed(), dir.path.withCString({ Darwin.rmdir($0) }) == 0 else { return false }
            bumpSyncCacheGeneration()
            return true
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            [NSFileNoSuchFileError,NSFileReadNoSuchFileError].contains(error.code) {
            // Distinguish actual absence from permission or I/O failure.
            var info = stat()
            return lstat(dir.path,&info) != 0 && errno == ENOENT
        } catch { return false }
    }
    static let shelfPrefix = "stlib1-"
    static let shelfFormat = "beary.attachment.shelf/1"
    static func transportRows(_ records: [BearyAttachmentSyncRecord],format: String?) -> [BearyAttachmentSyncRecord] {
        if format == shelfFormat { return records }
        return records.filter { !$0.attachmentId.hasPrefix(shelfPrefix) && !$0.storedName.hasPrefix("stlib1.") }
    }
    static func shelfID(_ entry: String,_ account: Int,_ hash: String) -> String {
        shelfPrefix + BearyCrypto.sha256Hex(Data("\(account):\(entry):\(hash)".utf8))
    }
    static func shelfRoot(_ account: Int) -> URL? {
        entryRootDirectory(forAccount: account,createDirectory: false)?
            .appendingPathComponent(".sticker-library-\(account)",isDirectory: true)
    }
    private static func shelfFolder(_ entry: String,_ account: Int) -> URL? {
        guard isValidSyncId(entry) else { return nil }
        return shelfRoot(account)?.appendingPathComponent(entry,isDirectory: true)
    }
    static func shelfAccount(_ item: BearyDiaryAttachment,entry: String) -> Int? {
        let parts = item.storedName.split(separator: ".",omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "stlib1", let account = Int(parts[1]),
              String(account) == parts[1], ["0","1"].contains(String(parts[2])), parts[3] == "pdf",
              item.diaryStamp != nil, let hash = item.contentHash, isContentHash(hash), hash == hash.lowercased(),
              item.id == shelfID(entry,account,hash), item.size > 0, item.size < 8_000_000,
              item.updatedAt != nil else { return nil }
        return account
    }
    static func shelfItem(_ r: BearyAttachmentSyncRecord) -> BearyDiaryAttachment? {
        guard r.deleted == 0, r.size > 0, r.size < 8_000_000, isValidSyncId(r.entryId) else { return nil }
        let item = BearyDiaryAttachment(id: r.attachmentId,fileName: r.fileName,storedName: r.storedName,
            size: Int(r.size),mimeType: r.mimeType,contentHash: r.contentHash,updatedAt: r.updatedAt)
        return shelfAccount(item,entry: r.entryId) == nil ? nil : item
    }
    static func shelfURL(_ item: BearyDiaryAttachment,entry: String,account: Int) -> URL? {
        guard shelfAccount(item,entry: entry) == account, let hash = item.contentHash else { return nil }
        return shelfFolder(entry,account)?.appendingPathComponent(hash + ".pdf")
    }
    static func shelfItems(_ entry: String,_ account: Int) -> [BearyDiaryAttachment]? {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard let dir = shelfFolder(entry,account) else { return nil }
        let url = dir.appendingPathComponent("meta.json")
        return readLibraryIndex(url, entry: entry, account: account)
    }

    private static func readLibraryIndex(_ url: URL, entry: String, account: Int) -> [BearyDiaryAttachment]? {
        do {
            let data = try Data(contentsOf: url)
            guard let items = BearyStoreSchema.decodeArrayForCompleteExport(
                BearyDiaryAttachment.self,from: data,decoder: JSONDecoder()),
                Set(items.map(\.id)).count == items.count,
                items.allSatisfy({ shelfAccount($0,entry: entry) == account }) else { return nil }
            return items
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            [NSFileNoSuchFileError,NSFileReadNoSuchFileError].contains(error.code) {
            return FileManager.default.fileExists(atPath: BearyAuxStoreGuard.lastGoodURL(for: url).path) ? nil : []
        }
        catch { return nil }
    }
    private static func shelfWire(_ item: BearyDiaryAttachment,_ entry: String) -> BearyAttachmentSyncRecord {
        BearyAttachmentSyncRecord(attachmentId: item.id,entryId: entry,contentHash: item.contentHash ?? "",
            fileName: item.fileName,storedName: item.storedName,size: Int64(item.size),mimeType: item.mimeType,
            updatedAt: item.updatedAt ?? 0,deleted: 0)
    }
    private static func shelfRecords(_ account: Int, excluded: Set<String>, includes: (String) -> Bool,
                                     current: () -> Bool) -> [BearyAttachmentSyncRecord]? {
        guard let root = shelfRoot(account), BearyEditorPreparedFile.safeRestorePath(root),
              let prior = BearyEditorPreparedFile.stamp(root) else { return nil }
        if prior == .absent { return [] }
        guard let rows = BearyEntrySyncStore.loadReadableEntries(accountId: account) else { return nil }
        let groups = Dictionary(grouping: rows, by: { $0.id ?? "" })
        var records = [BearyAttachmentSyncRecord]()
        for (entry, versions) in groups where !excluded.contains(entry) && isValidSyncId(entry) && includes(entry) {
            guard versions.allSatisfy({ $0.authorId == account && $0.isMine != false && !$0.isSample && !$0.isPlaceholder }) else { continue }
            guard current(), let dir = shelfFolder(entry, account) else { return nil }
            let meta = dir.appendingPathComponent("meta.json")
            guard BearyEditorPreparedFile.safeRestorePath(meta), let before = BearyEditorPreparedFile.stamp(meta),
                  let items = shelfItems(entry, account), BearyEditorPreparedFile.stamp(meta) == before else { return nil }
            records += items.map { shelfWire($0, entry) }
        }
        return current() && BearyEditorPreparedFile.stamp(root) == prior ? records : nil
    }
    private static func installShelf(_ bytes: Data,_ record: BearyAttachmentSyncRecord,_ account: Int?) -> Bool {
        guard let account, permitsShelfWrite(record.entryId,account), let item = shelfItem(record), item.size == bytes.count,
              BearyCrypto.sha256Hex(bytes) == record.contentHash,
              let url = shelfURL(item,entry: record.entryId,account: account) else { return false }
        do {
            try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            #if DEBUG
            if Thread.current.threadDictionary["BearyShelfFullPath"] as? String == url.path {
                throw POSIXError(.ENOSPC)
            }
            #endif
            try bytes.write(to: url,options: [.atomic,.completeFileProtection])
            return fileHash(at: url) == record.contentHash
        } catch { return false }
    }

    // Replaying after an interrupted copy never clears an existing removal.
    // Only the verified diary manifest can seed new membership.
    // Caller holds metaLock through the destructive operation. Read back
    // the authoritative membership AND the actual bytes before any tombstone.
    static func restoreAttachmentTombstone(_ item: BearyDiaryAttachment,entry: String,account: Int?) -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard let current = completeExportAttachments(entryId: entry,accountId: account),
              retainedBeforeRemoval(current,removing: [item.id],entry: entry,account: account) else { return false }
        return recordAttachmentTombstone(item,entryId: entry)
    }

    static func preflightRemoteRemovals(_ ordinary: [BearyAttachmentSyncRecord],accountId: Int?) -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        for (entry,changes) in Dictionary(grouping: ordinary,by: { $0.entryId }) {
            let current = entryAttachments(entryId: entry,accountId: accountId)
            let replaced = current.filter { old in
                changes.contains { $0.attachmentId == old.id &&
                    ($0.deleted != 0 || $0.contentHash != old.contentHash || $0.storedName != old.storedName ||
                     DiaryStamp.decode($0.fileName) == nil) }
            }
            guard retainedBeforeRemoval(current,removing: Set(replaced.map(\.id)),entry: entry,account: accountId)
            else { return false }
        }
        return true
    }

    private static func retainedBeforeRemoval(_ previous: [BearyDiaryAttachment],removing ids: Set<String>,
                                              entry: String,account: Int?) -> Bool {
        let affected = previous.filter { ids.contains($0.id) && $0.diaryStamp != nil }
        guard !affected.isEmpty else { return true }
        guard let account, let ticket = BearyLocalClearDurableState.captureLocalMutation(),
              let dir = shelfFolder(entry,account) else { return false }
        return BearyLocalClearDurableState.withLocalMutation(ticket) {
            guard retainStickers(previous,entry: entry,account: account,only: ids),
                  let rows = shelfItems(entry,account) else { return false }
            func flush(_ url: URL,folder: Bool = false) -> Bool {
                let fd = Darwin.open(url.path,O_NOFOLLOW | (folder ? (O_RDONLY | O_DIRECTORY) : O_RDWR))
                guard fd >= 0 else { return false }
                defer { Darwin.close(fd) }
                var info = stat()
                guard fstat(fd,&info) == 0, folder || (info.st_nlink == 1 && (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)) else { return false }
                return Darwin.fsync(fd) == 0
            }
            for old in affected {
                let seeded = seededItem(old,entryId: entry,accountId: account)
                guard let hash = seeded.contentHash,
                      let copy = rows.first(where: { $0.id == shelfID(entry,account,hash) }),
                      let url = shelfURL(copy,entry: entry,account: account),
                      copy.size == old.size, fileHash(at: url) == hash, flush(url) else { return false }
            }
            return flush(dir.appendingPathComponent("meta.json")) && flush(dir,folder: true)
                && flush(dir.deletingLastPathComponent(),folder: true)
                && flush(dir.deletingLastPathComponent().deletingLastPathComponent(),folder: true)
                && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
        } ?? false
    }

    // Byte delivery may precede remote metadata. Never replace a placement
    // before its original is safely retained, including a legacy overwrite.
    static func installRestoredAttachment(_ staged: URL,to target: URL,entry: String,account: Int?) throws {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard preserveBeforeReplacement(target,entry: entry,account: account) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.replaceItemOrMove(at: staged,to: target)
    }

    private static func preserveBeforeReplacement(_ url: URL,entry: String,account: Int?) -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        guard let rows = completeExportAttachments(entryId: entry,accountId: account) else { return false }
        let ids = Set(rows.filter { $0.storedName == url.lastPathComponent }.map(\.id))
        return retainedBeforeRemoval(rows,removing: ids,entry: entry,account: account)
    }

    static func retainStickers(_ items: [BearyDiaryAttachment],entry: String,account: Int,
                               only: Set<String>? = nil,live: () -> Bool = { true }) -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard live(), permitsShelfWrite(entry,account), let dir = shelfFolder(entry,account), var current = shelfItems(entry,account),
              let actual = completeExportAttachments(entryId: entry,accountId: account),
              actual == items else { return false }
        let before = current
        for raw in items where raw.diaryStamp != nil && only?.contains(raw.id) != false {
            let original = seededItem(raw,entryId: entry,accountId: account)
            guard live(), let hash = original.contentHash, isContentHash(hash) else { return false }
            let id = shelfID(entry,account,hash)
            var copy = original
            copy.id = id
            copy.storedName = "stlib1.\(account).0.pdf"
            copy.updatedAt = original.updatedAt ?? 0
            let previous = current.first { $0.id == id }
            if let previous {
                copy = previous
            } else {
                guard live(), let url = entryFileURL(for: original,entryId: entry,accountId: account) else { return false }
                // One-way import of the previous local-only removal marker.
                let result = Darwin.getxattr(url.path,"com.beary.sticker.unlisted",nil,0,0,XATTR_NOFOLLOW)
                if result >= 0 { copy.storedName = "stlib1.\(account).1.pdf" }
                else if errno != ENOATTR { return false }
            }
            guard let dest = shelfURL(copy,entry: entry,account: account) else { return false }
            if fileHash(at: dest) != hash {
                guard live(), let url = entryFileURL(for: original,entryId: entry,accountId: account),
                      let handle = try? FileHandle(forReadingFrom: url) else { return false }
                defer { try? handle.close() }
                guard live(), let bytes = try? handle.read(upToCount: copy.size+1), live(),
                      installShelf(bytes,shelfWire(copy,entry),account) else { return false }
            }
            if previous == nil { current.append(copy) }
        }
        return before == current || (live() && writeManifest(current,in: dir))
    }
    static func setShelfHidden(_ hidden: Bool,item: BearyDiaryAttachment,entry: String,account: Int,
                               ticket: BearyLocalClearDurableState.LocalMutationTicket,source: BearyEntrySyncStore.RowSnapshot,
                               authorized: () -> Bool) -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        return BearyLocalClearDurableState.withLocalMutation(ticket) {
            guard authorized(), permitsShelfWrite(entry,account), let dir = shelfFolder(entry,account), var rows = shelfItems(entry,account),
                  let index = rows.firstIndex(of: item), let stamp = item.updatedAt, stamp < Int64.max,
                  let url = shelfURL(item,entry: entry,account: account),
                  fileHash(at: url) == item.contentHash else { return false }
            rows[index].updatedAt = max(stamp+1,Int64(Date.nowMs))
            rows[index].storedName = "stlib1.\(account).\(hidden ? 1 : 0).pdf"
            return BearyPeoplePublicationFence.shared.installRefetch(source: source,authorized: authorized) { writeManifest(rows,in: dir) }
        } ?? false
    }

    static func removeDisplayedAttachment(_ item: BearyDiaryAttachment, entryId: String, accountId: Int?) -> Bool? {
        metaLock.lock()
        defer { metaLock.unlock() }
        guard let meta = entryMetaURL(entryId: entryId, accountId: accountId),
              let prior = BearyEditorPreparedFile.stamp(meta), prior != .absent,
              let rows = completeExportAttachments(entryId: entryId, accountId: accountId),
              rows.contains(item),
              rows.filter({ $0.storedName == item.storedName || $0.id == item.id }).count == 1 else { return nil }
        guard let url = entryFileURL(for: item, entryId: entryId, accountId: accountId),
              let stamp = BearyEditorPreparedFile.stamp(url), stamp != .absent else { return nil }

        // Use the editor's reversible manifest swap, even for the last attachment.
        // The deletion marker must not precede a verified manifest write.
        let expected = rows.filter { $0.id != item.id }.map {
            seededItem($0, entryId: entryId, accountId: accountId)
        }
        let effects = EditAttachmentEffects()
        guard let snapshot = effects.snapshot(entryId: entryId, original: rows),
              let data = BearyStoreSchema.encodeArray(expected, encoder: JSONEncoder()),
              let index = BearyEditorPreparedFile.prepareEditIndex(data, target: meta, prior: prior) else { return false }
        let plan = PreparedEditAttachments(entryId: entryId, accountId: accountId, expected: expected,
            removed: [seededItem(item, entryId: entryId, accountId: accountId)],
            stamps: [url: stamp], files: [], hasChanges: true,
            effects: effects, effectSnapshot: snapshot, restoredIds: [], replacementIndex: index)
        let finished = withPreparedEditAttachments(plan) { commitPreparedEditAttachments(plan) }
        if finished == true { return true }
        // Cleanup can fail after publication. Only an unchanged manifest allows a retry.
        guard let current = completeExportAttachments(entryId: entryId, accountId: accountId) else { return nil }
        if current == expected { return true }
        guard current == rows, BearyEditorPreparedFile.stamp(url) == stamp else { return nil }
        return false
    }
}

// A restore has one publication point. Earlier swaps keep both inodes until
// the final primary is visible. Replay never installs a primary or creates data.
final class BearyRestoreJournal {
    typealias File = BearyEditorPreparedFile
    enum Kind: String, Codable { case day, trash, draft, retry }
    struct Pair: Codable {
        let path: String
        let slot: String?
        let old: File.Stamp
        let next: File.Stamp?
        let previousHash: String?
        let hash: String
    }
    struct Intent: Codable {
        let owner: Int
        let epoch: Int
        let kind: Kind
        let ids: [String]
        let pairs: [Pair]
        let deletionProof: String?
        let retryTrash: String?
    }
    let url: URL
    let owner: Int
    let epoch: Int
    let kind: Kind
    let ids: [String]
    var omittedLibraries = Set<String>()
    var media: [File] = []
    var deletionProof: String?
    var retryTrash: String?
    var indexChecks: [URL: (URL, File.Stamp)] = [:]
    let admission: BearyRestoreAdmission
    private let token = UUID()
    private(set) var publicationToken: UUID?
    private var evidence: Data?
    private var terminal: File?
    private var inputs: [URL] = []
    func retainInput(_ input: URL) { inputs.append(input) }
    deinit {
        if publicationToken != nil { admission.leave(token) }
        for input in inputs { try? FileManager.default.removeItem(at: input) }
    }

    static func retireAfterClear(_ url: URL, prior: File.Stamp, failures: Int,
                                 remove: () -> Bool) -> Bool {
        guard failures == 0, File.stamp(url) == prior else { return false }
        if prior == .absent { return true }
        guard case let .present(_, _, mode, _, _, _, _, _) = prior,
              mode & UInt16(S_IFMT) == UInt16(S_IFREG),
              File.safeRestorePath(url), remove() else { return false }
        return File.stamp(url) == .absent
    }

    init(url: URL, owner: Int, epoch: Int, kind: Kind, ids: [String]) {
        admission = url == BearyPaths.restoreIntent ? BearyPaths.restoreAdmission : BearyRestoreAdmission(url: url)
        self.url = url
        self.owner = owner
        self.epoch = epoch
        self.kind = kind
        self.ids = ids
    }

    func begin(_ primary: File, current: () -> Bool,
               beforeIntentSync: () throws -> Void = {},
               checkpoint: (Int) -> Bool = { _ in true }) -> Bool {
        if kind == .retry && !indexChecks.isEmpty {
            guard let trash = BearyTrashSyncStore.fileURL(accountId: owner),
                  let digest = File.hashFile(trash, isCurrent: current) else { return false }
            retryTrash = digest
        }
        guard current(), primary.temporary != nil, File.safeRestorePath(url), File.stamp(url) == .absent else { return false }
        var pairs: [Pair] = []
        let home = NSHomeDirectory() + "/"
        for file in media + [primary] {
            guard file.isUnchanged(), file.target.path.hasPrefix(home) else { return false }
            let old = file.targetStamp == .absent ? nil : File.hashFile(file.target, isCurrent: current)
            guard old != nil || file.targetStamp == .absent else { return false }
            pairs.append(Pair(path: String(file.target.path.dropFirst(home.count)),
                              slot: file.temporary?.lastPathComponent, old: file.targetStamp,
                              next: file.temporaryStamp, previousHash: old, hash: file.hash))
        }
        guard Set(pairs.map { $0.path.lowercased() }).count == pairs.count,
              let data = try? JSONEncoder().encode(Intent(owner: owner, epoch: epoch, kind: kind,
                                                         ids: ids, pairs: pairs, deletionProof: deletionProof,
                                                         retryTrash: retryTrash)), current() else { return false }
        guard admission.enter(token) else { return false }
        publicationToken = token
        // A failure before the intent link owns no installed files. Allow
        // an immediate retry even when the caller retains this same plan.
        defer {
            if evidence == nil {
                publicationToken = nil
                admission.leave(token)
            }
        }
        let tmp = url.appendingPathExtension(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try data.write(to: tmp, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            let handle = try FileHandle(forWritingTo: tmp)
            defer { try? handle.close() }
            try beforeIntentSync()
            try handle.synchronize()
            guard (try Data(contentsOf: tmp)) == data, current(),
                  Darwin.link(tmp.path, url.path) == 0 else { return false }
        } catch { return false }
        terminal = primary
        evidence = data
        guard checkpoint(0) else { return false }
        for (i, file) in media.enumerated() {
            if let (meta, prior) = indexChecks[file.target] {
                guard file.installIndexedRestore(meta: meta, prior: prior, isCurrent: current) else { return false }
            } else if !file.installRestore(isCurrent: current) { return false }
            guard checkpoint(i + 1) else { return false }
        }
        return media.allSatisfy { $0.restoreIntact } && primary.isUnchanged() && current()
    }

    // Called under the same writer locks. If the primary could not be
    // reversed, leave the pairs in place for exact replay.
    func finish(_ committed: Bool) {
        guard publicationToken != nil else { return }
        defer {
            publicationToken = nil
            admission.leave(token)
        }
        guard let evidence, let terminal else { return }
        if !terminal.finishRestore(commit: committed) { return }
        for file in media.reversed() where !file.finishRestore(commit: committed) { return }
        if (try? Data(contentsOf: url)) == evidence { _ = Darwin.unlink(url.path) }
    }

    static func replay(url: URL, owner: Int, epoch: Int, current: () -> Bool,
                       authorize: (Intent) -> Bool) -> Bool {
        guard current(), File.safeRestorePath(url) else { return false }
        if File.stamp(url) == .absent { return true }
        guard let data = try? Data(contentsOf: url),
              let log = try? JSONDecoder().decode(Intent.self, from: data),
              log.owner == owner, log.epoch == epoch, !log.ids.isEmpty,
              let last = log.pairs.last, authorize(log) else { return false }
        func matches(_ file: URL, _ stamp: File.Stamp?, _ hash: String?) -> Bool {
            guard current(), File.safeRestorePath(file), let actual = File.stamp(file) else { return false }
            if stamp == .absent { return actual == .absent }
            guard case let .present(d,i,m,b,s,n,_,_) = actual,
                  case let .present(dd,ii,mm,bb,ss,nn,_,_)? = stamp,
                  m & UInt16(S_IFMT) == UInt16(S_IFREG),
                  d == dd, i == ii, m == mm, b == bb, s == ss, n == nn,
                  let hash, File.hashFile(file, isCurrent: current) == hash else { return false }
            return File.stamp(file) == actual
        }
        let home = URL(fileURLWithPath: NSHomeDirectory())
        func target(_ p: Pair) -> URL { home.appendingPathComponent(p.path) }
        let primary = target(last)
        let published = last.next != nil && matches(primary, last.next, last.hash)
        func valid() -> Bool {
            current() && authorize(log) && (try? Data(contentsOf: url)) == data &&
                matches(primary, published ? last.next : last.old, published ? last.hash : last.previousHash)
        }
        // Reject a changed sibling before touching even an unrelated pair.
        // A prior replay may already have removed its own slot.
        guard valid(), Set(log.pairs.map { $0.path.lowercased() }).count == log.pairs.count else { return false }
        for p in log.pairs {
            let dst = target(p)
            guard let name = p.slot else {
                guard p.next == nil, matches(dst, p.old, p.previousHash) else { return false }
                continue
            }
            guard name.hasPrefix(".restore-"), UUID(uuidString: String(name.dropFirst(9))) != nil else { return false }
            let tmp = dst.deletingLastPathComponent().appendingPathComponent(name)
            guard File.safeRestorePath(tmp), p.next != nil else { return false }
            let moved = matches(dst, p.next, p.hash)
            guard moved || (!published && matches(dst, p.old, p.previousHash)) else { return false }
            if File.stamp(tmp) == .absent {
                guard published || !moved else { return false }
            } else {
                let previous = moved && p.old != .absent
                guard matches(tmp, previous ? p.old : p.next, previous ? p.previousHash : p.hash) else { return false }
            }
        }
        for p in log.pairs.reversed() {
            guard let name = p.slot else { continue }
            guard name.hasPrefix(".restore-"), UUID(uuidString: String(name.dropFirst(9))) != nil else { return false }
            let dst = target(p)
            let tmp = dst.deletingLastPathComponent().appendingPathComponent(name)
            guard File.safeRestorePath(tmp), File.safeRestorePath(dst) else { return false }
            if !published && matches(dst, p.next, p.hash) {
                guard dst != primary, valid() else { return false }
                if p.old == .absent {
                    guard matches(tmp, p.next, p.hash), current(), Darwin.unlink(dst.path) == 0 else { return false }
                } else {
                    guard matches(tmp, p.old, p.previousHash), current(),
                          renamex_np(tmp.path, dst.path, UInt32(RENAME_SWAP)) == 0 else { return false }
                }
            }
            guard matches(dst, published ? p.next : p.old, published ? p.hash : p.previousHash) else { return false }
            if File.stamp(tmp) != .absent {
                let previous = published && p.old != .absent
                guard matches(tmp, previous ? p.old : p.next, previous ? p.previousHash : p.hash),
                      valid(), Darwin.unlink(tmp.path) == 0 else { return false }
            }
        }
        return valid() && Darwin.unlink(url.path) == 0
    }
}
