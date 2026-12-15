import Foundation
import UniformTypeIdentifiers

// ===== 日记文件附件（2026-12-08 Li 定做，最简版）=====
// 只存本地，不走服务端同步（后一步再做）：
// - 草稿期：文件存在草稿附件目录（beary_draft_attachments_<uid>/），
//   元数据随草稿 JSON（BearyDraft.attachments）。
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
}

enum BearyDiaryAttachmentStore {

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

    /// 草稿附件目录（按账号分桶；未登录为 nil，调用方按无操作降级）。
    static func draftDirectory(forAccount accountId: Int?) -> URL? {
        guard let accountId = accountId else { return nil }
        guard let base = FileManager.appSupportDirectory else { return nil }
        let dir = base.appendingPathComponent("\(draftDirectoryName)_-1", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        }
        return dir
    }

    /// 日记附件根目录（按账号分桶；未登录为 nil）。
    static func entryRootDirectory(forAccount accountId: Int?) -> URL? {
        guard let accountId = accountId else { return nil }
        guard let base = FileManager.appSupportDirectory else { return nil }
        let dir = base.appendingPathComponent("\(entryDirectoryName)_-1", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        }
        return dir
    }

    /// 单篇日记的附件目录（根目录/<entryId>/；不存在时不建，由写入方建）。
    static func entryDirectory(entryId: String, accountId: Int?) -> URL? {
        guard let root = entryRootDirectory(forAccount: accountId), !entryId.isEmpty else { return nil }
        return root.appendingPathComponent(entryId, isDirectory: true)
    }

    /// 磁盘文件名白名单：UUID + 允许的扩展名；其余（含 ../、/ 等路径穿越名）一律拒绝。
    /// 另校验最终路径仍在所属目录内（standardized 前缀比对），双重兜底。
    static func isAllowedStoredName(_ name: String, in directory: URL) -> Bool {
        guard !name.contains("/") else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else { return false }
        let stem = (name as NSString).deletingPathExtension
        guard UUID(uuidString: stem) != nil else { return false }
        let url = directory.appendingPathComponent(name)
        let dirPath = directory.standardized.path
        let filePath = url.standardized.path
        guard filePath.hasPrefix(dirPath + "/") else { return false }
        return true
    }

    // MARK: - 草稿期

    /// 添入草稿：校验类型／单文件上限，拷进草稿目录；任一失败返回 nil。
    /// sourceURL 是 picker 以 asCopy 给的临时拷贝，直接搬运，不读安全域。
    static func saveDraftFile(sourceURL: URL, fileName: String, accountId: Int?, isPlus: Bool = false) -> BearyDiaryAttachment? {
        guard isAllowedExtension(fileName) else { return nil }
        guard let dir = draftDirectory(forAccount: accountId) else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path),
              let sizeNumber = attrs[.size] as? NSNumber else { return nil }
        let size = sizeNumber.int64Value
        guard isWithinQuota(size: size, isPlus: isPlus) else { return nil }
        let ext = (fileName as NSString).pathExtension.lowercased()
        let storedName = UUID().uuidString + "." + ext
        let dest = dir.appendingPathComponent(storedName)
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: sourceURL, to: dest)
        } catch {
            try? FileManager.default.removeItem(at: dest)
            return nil
        }
        return BearyDiaryAttachment(
            id: UUID().uuidString,
            fileName: fileName,
            storedName: storedName,
            size: Int(size),
            mimeType: mimeType(forFileName: fileName)
        )
    }

    /// 草稿附件文件 URL（白名单校验＋目录前缀校验；不合规为 nil）。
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
    /// 先搬文件、再写 meta；单文件搬运失败时该项跳过（不拦发布）。
    static func adoptDraftAttachments(_ items: [BearyDiaryAttachment], entryId: String, accountId: Int?) {
        guard !items.isEmpty, let dir = entryDirectory(entryId: entryId, accountId: accountId) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        var adopted: [BearyDiaryAttachment] = []
        for item in items {
            guard let source = draftFileURL(for: item, accountId: accountId),
                  FileManager.default.fileExists(atPath: source.path) else { continue }
            let dest = dir.appendingPathComponent(item.storedName)
            guard isAllowedStoredName(item.storedName, in: dir) else { continue }
            do {
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.moveItem(at: source, to: dest)
                adopted.append(item)
            } catch {
                continue
            }
        }
        saveEntryAttachments(adopted, entryId: entryId, accountId: accountId)
    }

    // MARK: - 日记附件（meta.json）

    static func entryMetaURL(entryId: String, accountId: Int?) -> URL? {
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId) else { return nil }
        return dir.appendingPathComponent("meta.json")
    }

    /// 读某篇日记的附件列（无目录／无 meta／损坏一律回空数组，不抛错）。
    static func entryAttachments(entryId: String, accountId: Int?) -> [BearyDiaryAttachment] {
        guard let url = entryMetaURL(entryId: entryId, accountId: accountId),
              let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([BearyDiaryAttachment].self, from: data) else { return [] }
        return items
    }

    /// 写某篇日记的附件列（原子写；空数组时删整目录，不留空壳）。
    static func saveEntryAttachments(_ items: [BearyDiaryAttachment], entryId: String, accountId: Int?) {
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId) else { return }
        if items.isEmpty {
            try? FileManager.default.removeItem(at: dir)
            return
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
            let data = try JSONEncoder().encode(items)
            guard let metaURL = entryMetaURL(entryId: entryId, accountId: accountId) else { return }
            try data.write(to: metaURL, options: .atomic)
        } catch {
            return
        }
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
    static func commitEditAttachments(current: [BearyDiaryAttachment], original: [BearyDiaryAttachment], entryId: String, accountId: Int?) {
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId) else { return }
        let originalIds = Set(original.map { $0.id })
        let currentIds = Set(current.map { $0.id })
        // 先删被移除的（原列有、终态无）。
        for item in original where !currentIds.contains(item.id) {
            if let url = entryFileURL(for: item, entryId: entryId, accountId: accountId) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        // 再搬新增的（终态有、原列无）：草稿目录 → 日记目录。
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        for item in current where !originalIds.contains(item.id) {
            guard let source = draftFileURL(for: item, accountId: accountId),
                  FileManager.default.fileExists(atPath: source.path) else { continue }
            let dest = dir.appendingPathComponent(item.storedName)
            guard isAllowedStoredName(item.storedName, in: dir) else { continue }
            do {
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.moveItem(at: source, to: dest)
            } catch {
                continue
            }
        }
        saveEntryAttachments(current, entryId: entryId, accountId: accountId)
    }

    /// 删某篇日记的全部附件（回收站彻底删除时用；整目录删掉）。
    static func deleteEntryAttachments(entryId: String, accountId: Int?) {
        guard let dir = entryDirectory(entryId: entryId, accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: dir)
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
    static func mergeLegacyBucket(from sourceAccountId: Int, excludingEntryIds: Set<String>) -> Bool {
        if sourceAccountId == BearyEntrySyncStore.localBucketAccountId { return true }
        guard let base = FileManager.appSupportDirectory else { return false }
        var ok = true
        let sourceRoot = base.appendingPathComponent("\(entryDirectoryName)_\(sourceAccountId)", isDirectory: true)
        if FileManager.default.fileExists(atPath: sourceRoot.path),
           let targetRoot = entryRootDirectory(forAccount: BearyEntrySyncStore.localBucketAccountId) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: sourceRoot.path) else { return false }
            for name in names where !excludingEntryIds.contains(name) {
                let sourceDir = sourceRoot.appendingPathComponent(name, isDirectory: true)
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: sourceDir.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let destination = targetRoot.appendingPathComponent(name, isDirectory: true)
                if FileManager.default.fileExists(atPath: destination.path) { continue }
                do {
                    try FileManager.default.createDirectory(at: targetRoot, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: sourceDir, to: destination)
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    ok = false
                }
            }
        }
        let sourceDraftDir = base.appendingPathComponent("\(draftDirectoryName)_\(sourceAccountId)", isDirectory: true)
        if FileManager.default.fileExists(atPath: sourceDraftDir.path),
           let targetDraftDir = draftDirectory(forAccount: BearyEntrySyncStore.localBucketAccountId) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: sourceDraftDir.path) else { return false }
            for name in names {
                let destination = targetDraftDir.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: destination.path) { continue }
                do {
                    try FileManager.default.createDirectory(at: targetDraftDir, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: sourceDraftDir.appendingPathComponent(name), to: destination)
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    ok = false
                }
            }
        }
        return ok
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
                    try FileManager.default.createDirectory(at: targetRoot, withIntermediateDirectories: true)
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
                    try FileManager.default.createDirectory(at: targetDraftDir, withIntermediateDirectories: true)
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

    // MARK: - 无主文件回收

    /// 草稿附件目录的 60 秒保护期（图片 sweep 同款）：刚落盘的新附件可能
    /// 在草稿写库之前，保护期内的文件一律不删——孤文件晚一轮清理无害，误删有害。
    private static let sweepGracePeriod: TimeInterval = 60

    /// 清理草稿附件目录里的无主文件（restoreDraft 时随图片 sweep 一起跑）：
    /// 只留传入的全部草稿记录引用的 storedName，其余过期文件删掉。
    /// 调用方须传同一次 loadAll 读到的全部草稿（只传当前篇会误删其他篇的附件）；
    /// 读库失败时调用方直接跳过本轮（宁留孤文件、不误删）。
    /// 编辑态在途附件不进草稿记录——编辑器单开，恢复时无其他编辑器在途，
    /// 保护期外的在途文件即已放弃的编辑残留，清掉无害。
    static func sweep(drafts: [BearyDraft], accountId: Int?) {
        guard let dir = draftDirectory(forAccount: accountId) else { return }
        var keep = Set<String>()
        for draft in drafts {
            for item in draft.attachments ?? [] {
                keep.insert(item.storedName)
            }
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        let now = Date()
        for name in names where !keep.contains(name) {
            let url = dir.appendingPathComponent(name)
            // 读属性失败时也跳过（不删），下轮再清。
            guard let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { continue }
            if now.timeIntervalSince(modified) < sweepGracePeriod {
                continue
            }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
