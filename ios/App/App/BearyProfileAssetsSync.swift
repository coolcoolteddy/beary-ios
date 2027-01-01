import Foundation
import Darwin

// Local profile presentation. These values are never part of the sync payload.
enum BearyLocalDisplayName {
    private static let key = "beary.user.displayName"
    static var value: String { UserDefaults.standard.string(forKey: key) ?? "" }
    static var hasValue: Bool { UserDefaults.standard.object(forKey: key) != nil }

    // Only explicit edits belong here. Never copy a server or credential profile.
    private static let ownerPrefix = key + ".owner."

    static func retainingLocalProfile(_ response: MeUser, current: MeUser?) -> MeUser {
        var local = response
        let prior = current.flatMap { $0.id != nil && $0.id == response.id ? $0 : nil }
        local.displayName = prior?.displayName
        local.avatar = prior?.avatar
        return local
    }

    static func presenting(_ user: MeUser?, owner: Int?, defaults: UserDefaults = .standard) -> MeUser? {
        guard var local = user, let id = owner, id > 0, local.id == id,
              let name = defaults.string(forKey: ownerPrefix + String(id)) else { return user }
        local.displayName = name
        return local
    }

    static func saveAccountName(_ name: String, owner: Int,
                                ticket: BearyLocalClearDurableState.LocalMutationTicket?,
                                defaults: UserDefaults = .standard) -> Bool {
        guard owner > 0 else { return false }
        let slot = ownerPrefix + String(owner)
        return BearyLocalClearDurableState.withLocalMutation(ticket) {
            defaults.set(name, forKey: slot)
            return defaults.string(forKey: slot) == name
        } == true
    }

    static func removeAccountName(_ owner: Int, defaults: UserDefaults = .standard) {
        guard owner > 0 else { return }
        defaults.removeObject(forKey: ownerPrefix + String(owner))
    }

    static func clearAccountNames(defaults: UserDefaults = .standard) -> Bool {
        let slots = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(ownerPrefix) }
        for slot in slots { defaults.removeObject(forKey: slot) }
        return slots.allSatisfy { defaults.object(forKey: $0) == nil }
    }

    @discardableResult
    static func save(_ name: String, ticket: BearyLocalClearDurableState.LocalMutationTicket?) -> Bool {
        BearyLocalClearDurableState.withLocalMutation(ticket) {
            UserDefaults.standard.set(name, forKey: key)
            return UserDefaults.standard.string(forKey: key) == name
        } == true
    }
}

/// Component revisions distinguish later input even when the user types
/// back to the exact same string. A changed anchor keeps the new context.
struct BearyCommentInputVersions: Equatable {
    var text = UUID()
    var image = UUID()
    var anchor = UUID()

    func clearsText(current: Self, sameText: Bool, markedText: Bool, sameDraft: Bool) -> Bool {
        text == current.text && anchor == current.anchor && sameText && !markedText && sameDraft
    }

    func clearsImage(current: Self) -> Bool {
        image == current.image && anchor == current.anchor
    }
}


enum BearyCommentReceiptRetentionPolicy {
    static func retains(ordinary: Bool, ownerUnchanged: Bool, writeAuthorized: Bool) -> Bool {
        ownerUnchanged && (ordinary || writeAuthorized)
    }
}

/// The durable text is independent of the current send. A different
/// presentation may write even the same literal with a fresh revision.
struct BearyCommentDraftStamp: Equatable {
    let text: String?
    let revision: String?

    func stillOwns(_ current: Self, rawText: String, version: UUID) -> Bool {
        self == current && (text ?? "") == rawText
            && (revision == nil || revision == version.uuidString)
    }

    static func afterRetirement(_ current: Self, fresh: UUID = UUID()) -> (stamp: Self, version: UUID) {
        if (current.text ?? "").isEmpty, let revision = current.revision,
           let version = UUID(uuidString: revision) {
            return (current, version)
        }
        // Never borrow a different presentation's nonempty B draft.
        return (Self(text: nil, revision: fresh.uuidString), fresh)
    }

}

/// A verified image hash is immutable for this UUID. It is retained only
/// while the same page and input versions remain eligible for retry.
struct BearyCommentRetryIdentity {
    let page: UUID
    let versions: BearyCommentInputVersions
    let uuid: String
    let createdAt: Int64
    var preparedImageHash: String? = nil

    func retainingPreparedHash(_ hash: String?, page currentPage: UUID,
                               versions currentVersions: BearyCommentInputVersions) -> Self? {
        guard page == currentPage, versions == currentVersions,
              preparedImageHash == nil || hash == nil || preparedImageHash == hash else { return nil }
        var result = self
        if let hash { result.preparedImageHash = hash }
        return result
    }
}

// ===== 通用同步腿：profile-assets（头像／评论图本地化）=====
//
// 一条腿、三种独立集合（设计见 media-exceptions/DESIGN.md，Li 2026-12-13
// 点头）：全集交换＋缺失媒体字节补齐，三条路（iCloud／LAN／WebDAV）都实现
// （收藏腿 WebDAV 缺失是先例，本腿不缺）。记录只存哈希，字节复用现有
// SHA-256 媒体库（BearyCloudKitSync.cacheMediaData／localMediaData）；
// 小资产字节另存 Application Support 持久目录——Caches 可被系统清，
// 不能当唯一副本，同步收到字节后落持久目录并镜像一份进媒体缓存供
// 图片加载器按哈希伪 URL 直读。
//
// 头像单条记录；评论集合正式启用
// （本地 notes store／墓碑／只留本机过滤，见本文件评论段与
// BearyCommentLocal 的旧服务端评论迁移）。
//
// 本文件进 App 与 BearyCoreTests 双 target（与 BearySyncTransport 同款）：
// 只碰 Foundation、UserDefaults、BearyCrypto、BearyCloudKitSync 的媒体
// 缓存静态口与 BearyEntrySyncStore.loadEntries（只留本机过滤读盘，
// 与收藏 syncRecords 同款），均在测试 target 清单内；
// 不碰 SessionManager／UIKit。

// MARK: - 附属 store 损坏守卫（2026-12-20 Li 定）
//
// 日记本/指派、自定义模板、评论/批注/头像、收藏、墓碑、附件 meta
// 这类附属 store 旧口径是「损坏回空、下一次保存整表覆盖」：一次文件
// 损坏或降级读不懂新字段，随手一次操作就把整类数据永久盖掉。
// 现行口径（与快照店、草稿店对齐并补齐）：
// - strict 读：文件/键在却解不出，与「真没有」严格区分；
// - 损坏即隔离：原文件改名 `.corrupt-<秒>-<UUID>` 保留、永不覆盖
//   （UserDefaults 值同款挪到 `<key>.corrupt-…` 键），不删字节；
// - last-good 自愈：每次成功写盘后同数据存一份 `.lastgood`；
//   主文件损坏时先隔离、再用 last-good 恢复主文件，数据回到
//   上一次成功保存的样子；
// - 无 last-good 可恢复时，本次基于坏数据的写入中止（调用方回
//   失败），原文件已隔离保留；下一次操作面对的是真空文件，
//   用户可重新开始，旧数据仍在隔离文件里可找回；
// - 提示：隔离发生时发广播，App 侧弹一次
//   「部分数据读取失败，已保留原文件」（冷启动早期检测到的
//   先挂 pending，建窗后补弹，不丢提示也不连弹）。
// 本文件进 App 与 BearyCoreTests 双 target，守卫只碰 Foundation。

enum BearyAuxStoreGuard {

    /// 损坏提示广播名（App 侧 SceneDelegate 订阅弹 toast）。
    static let corruptNoticeName = Notification.Name("bearyAuxStoreCorrupt")

    private static let noticeLock = NSLock()
    private static var noticePending = false

    /// 记一次损坏隔离：挂 pending 并广播；pending 未被消费前
    /// 不重复广播（多处同时损坏只弹一次）。
    static func noteCorruption() {
        noticeLock.lock()
        let shouldPost = !noticePending
        noticePending = true
        noticeLock.unlock()
        if shouldPost {
            BearyBroadcast.post(name: corruptNoticeName, object: nil)
        }
    }

    /// 消费待弹提示（App 侧弹 toast 前调）：有 pending 回 true
    /// 并清掉，之后的损坏可再弹。
    static func consumePendingNotice() -> Bool {
        noticeLock.lock()
        defer { noticeLock.unlock() }
        let pending = noticePending
        noticePending = false
        return pending
    }

    // MARK: 文件型 store

    static func lastGoodURL(for url: URL) -> URL {
        URL(fileURLWithPath: url.path + ".lastgood")
    }

    /// Export reads the primary as-is. A missing primary with a backup is not empty.
    static func completeExportFile<T: Decodable>(_ type: T.Type, at url: URL, empty: T) -> T? {
        do {
            let data = try Data(contentsOf: url)
            guard !BearyStoreSchema.isNewerThanSupported(data) else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        } catch let error as NSError
            where error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            do {
                _ = try FileManager.default.attributesOfItem(atPath: lastGoodURL(for: url).path)
                return nil
            } catch let backupError as NSError
                where backupError.domain == NSCocoaErrorDomain
                    && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(backupError.code) {
                do {
                    let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
                    let prefix = url.lastPathComponent
                    let damaged = names.contains {
                        $0.hasPrefix(prefix + ".corrupt-") || $0.hasPrefix(prefix + ".lastgood.corrupt-")
                    }
                    return damaged ? nil : empty
                } catch let directoryError as NSError
                    where directoryError.domain == NSCocoaErrorDomain
                        && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(directoryError.code) {
                    return empty
                } catch { return nil }
            } catch { return nil }
        } catch { return nil }
    }

    /// 成功写盘后存一份 last-good（尽力而为：失败不影响本次
    /// 保存已成功，下次成功保存会再存）。
    static func saveLastGood(_ data: Data, for url: URL) {
        try? data.writeAtomically(to: lastGoodURL(for: url))
    }

    /// 隔离损坏文件：改名保留、绝不覆盖已有隔离文件（UUID
    /// 撞名换新重试）；成功后记提示。改名失败回 false——原
    /// 文件仍在原处，调用方必须中止写入，下次再试隔离。
    @discardableResult
    static func quarantineFile(at url: URL) -> Bool {
        let stamp = Int(Date().timeIntervalSince1970)
        for _ in 0..<3 {
            let candidate = URL(fileURLWithPath: url.path + ".corrupt-\(stamp)-\(UUID().uuidString)")
            guard !FileManager.default.fileExists(atPath: candidate.path) else { continue }
            do {
                try FileManager.default.moveItem(at: url, to: candidate)
                noteCorruption()
                return true
            } catch {
                return false
            }
        }
        return false
    }

    /// 主文件已隔离（或不存在）后用 last-good 恢复：last-good
    /// 须先经调用方校验能解码；恢复是拷贝，last-good 本身保留。
    /// last-good 也损坏时一并隔离（双坏），回 false 由调用方
    /// 决定重建/中止。主文件仍在（隔离失败）时不覆盖、回 false。
    static func restoreLastGood(for url: URL, validate: (Data) -> Bool) -> Bool {
        guard !FileManager.default.fileExists(atPath: url.path) else { return false }
        let backup = lastGoodURL(for: url)
        guard FileManager.default.fileExists(atPath: backup.path) else { return false }
        guard let data = try? Data(contentsOf: backup), validate(data) else {
            quarantineFile(at: backup)
            return false
        }
        do {
            try data.writeAtomically(to: url)
            return true
        } catch {
            return false
        }
    }

    /// 写盘前守卫：现有主文件在却解不出时先隔离并中止本次
    /// 写入（回 false）；不存在或能解码回 true。防「读时是好的、
    /// 写时已坏」或调用方拿着空集整表覆盖坏文件。
    static func mayOverwriteFile(at url: URL, validate: (Data) -> Bool) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        guard let data = try? Data(contentsOf: url), validate(data) else {
            quarantineFile(at: url)
            return false
        }
        return true
    }

    // MARK: UserDefaults 型 store

    static func lastGoodKey(forKey key: String) -> String {
        key + ".lastgood"
    }

    /// In-process generation of real defaults quarantine-key mutations.
    /// Backup quarantine belongs to the same store's evidence. A source
    /// proof may reuse a key scan only at the same idle revision; restart
    /// starts with an empty cache and scans again.
    struct DefaultsEvidenceRevision: Equatable {
        let generation: UInt64
        let inFlight: Int
        var isIdle: Bool { inFlight == 0 }
    }
    private static let defaultsEvidenceLock = NSLock()
    private static var defaultsEvidenceRevisions: [String: DefaultsEvidenceRevision] = [:]

    private static func defaultsEvidenceRoot(forKey key: String) -> String {
        key.hasSuffix(".lastgood") ? String(key.dropLast(".lastgood".count)) : key
    }

    static func defaultsEvidenceRevision(forKey key: String) -> DefaultsEvidenceRevision {
        let root = defaultsEvidenceRoot(forKey: key)
        defaultsEvidenceLock.lock()
        defer { defaultsEvidenceLock.unlock() }
        return defaultsEvidenceRevisions[root] ?? DefaultsEvidenceRevision(generation: 0, inFlight: 0)
    }

    fileprivate static func submitIfEvidenceCurrent(forKey key: String, generation: UInt64,
                                                   _ start: () -> Bool) -> Bool {
        let root = defaultsEvidenceRoot(forKey: key)
        guard defaultsEvidenceLock.try() else { return false }
        defer { defaultsEvidenceLock.unlock() }
        let current = defaultsEvidenceRevisions[root] ?? DefaultsEvidenceRevision(generation: 0, inFlight: 0)
        guard current.isIdle, current.generation == generation else { return false }
        return start()
    }

    private static func updateDefaultsEvidenceRevision(forKey key: String, delta: Int) {
        let root = defaultsEvidenceRoot(forKey: key)
        defaultsEvidenceLock.lock()
        defer { defaultsEvidenceLock.unlock() }
        let existing = defaultsEvidenceRevisions[root] ?? DefaultsEvidenceRevision(generation: 0, inFlight: 0)
        defaultsEvidenceRevisions[root] = DefaultsEvidenceRevision(
            generation: existing.generation &+ 1, inFlight: existing.inFlight + delta)
    }

    private static func withDefaultsEvidenceMutation<T>(forKey key: String, _ work: () -> T) -> T {
        updateDefaultsEvidenceRevision(forKey: key, delta: 1)
        defer { updateDefaultsEvidenceRevision(forKey: key, delta: -1) }
        return work()
    }

    /// Absence is authoritative only if no recoverable or quarantined evidence remains.
    static func hasExportRecoveryEvidence(forKey key: String) -> Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: lastGoodKey(forKey: key)) != nil
            || defaults.dictionaryRepresentation().keys.contains {
                $0.hasPrefix(key + ".corrupt-") || $0.hasPrefix(key + ".lastgood.corrupt-")
            }
    }

    /// 成功写入后存一份 last-good（Data 型 store 用）。
    static func saveDefaultsLastGood(_ data: Data, forKey key: String) {
        UserDefaults.standard.set(data, forKey: lastGoodKey(forKey: key))
    }

    /// 隔离损坏的 UserDefaults 值：原样挪到 `<key>.corrupt-…`
    /// 键保留、原键移除；成功后记提示。原键无值回 false。
    @discardableResult
    static func quarantineDefaultsValue(forKey key: String) -> Bool {
        let defaults = UserDefaults.standard
        guard let value = defaults.object(forKey: key) else { return false }
        let stamp = Int(Date().timeIntervalSince1970)
        for _ in 0..<3 {
            let candidate = key + ".corrupt-\(stamp)-\(UUID().uuidString)"
            guard defaults.object(forKey: candidate) == nil else { continue }
            return withDefaultsEvidenceMutation(forKey: key) {
                defaults.set(value, forKey: candidate)
                defaults.removeObject(forKey: key)
                noteCorruption()
                return true
            }
        }
        return false
    }

    /// 主键已隔离（或不存在）后用 last-good 恢复（Data 型）：
    /// last-good 须经调用方校验；也损坏时一并隔离、回 false。
    /// 主键仍有值（隔离失败）时不覆盖、回 false。
    static func restoreDefaultsLastGood(forKey key: String, validate: (Data) -> Bool) -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: key) == nil else { return false }
        let backupKey = lastGoodKey(forKey: key)
        guard let data = defaults.data(forKey: backupKey) else {
            if defaults.object(forKey: backupKey) != nil {
                quarantineDefaultsValue(forKey: backupKey)
            }
            return false
        }
        guard validate(data) else {
            quarantineDefaultsValue(forKey: backupKey)
            return false
        }
        defaults.set(data, forKey: key)
        return true
    }

    /// 写盘前守卫（Data 型）：现有值在却解不出时先隔离并中止
    /// 本次写入（回 false）；无值或能解码回 true。
    static func mayOverwriteDefaultsValue(forKey key: String, validate: (Data) -> Bool) -> Bool {
        let defaults = UserDefaults.standard
        guard let value = defaults.object(forKey: key) else { return true }
        guard let data = value as? Data, validate(data) else {
            quarantineDefaultsValue(forKey: key)
            return false
        }
        return true
    }

    /// 清掉某键的 last-good 与全部隔离副本（明确清数据时用，
    /// 防清完又被 last-good 自愈复活）。
    static func clearDefaultsGuard(forKey key: String) {
        withDefaultsEvidenceMutation(forKey: key) {
            let defaults = UserDefaults.standard
            defaults.removeObject(forKey: lastGoodKey(forKey: key))
            for candidate in defaults.dictionaryRepresentation().keys
            where candidate.hasPrefix(key + ".corrupt-") {
                defaults.removeObject(forKey: candidate)
            }
        }
    }
}

// MARK: - 记录

/// 头像单条记录：hash 为 nil 即无头像。updatedAt 为毫秒；新设备空记录
/// 用远古时间（0）＋空 deviceId，永不覆盖真头像；主动移除才写当前时间
/// 的空墓碑（hash=nil、updatedAt=now），墓碑靠 LWW 压过旧头像。
struct BearyAvatarSyncRecord: Codable, Equatable {
    var hash: String?
    var updatedAt: Int64
    var deviceId: String

    /// 新设备／从未设过的空记录：远古时间，合并时恒输给任何真记录。
    static let empty = BearyAvatarSyncRecord(hash: nil, updatedAt: 0, deviceId: "")

    var isEmpty: Bool { updatedAt <= 0 && hash == nil }

    /// LWW 合并：updatedAt 大者胜；同毫秒 deviceId 字典序大者胜（两台
    /// 设备同毫秒改头像时全设备收敛同一结果）；deviceId 也相同（同设备
    /// 同毫秒）时墓碑胜（与收藏腿同毫秒墓碑胜同口径），再同则哈希
    /// 字典序大者胜，保证 merge 交换律成立。
    static func merge(_ a: BearyAvatarSyncRecord, _ b: BearyAvatarSyncRecord) -> BearyAvatarSyncRecord {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        if a.deviceId != b.deviceId { return a.deviceId > b.deviceId ? a : b }
        if (a.hash == nil) != (b.hash == nil) { return a.hash == nil ? a : b }
        return (a.hash ?? "") >= (b.hash ?? "") ? a : b
    }
}

/// 批注锚点（新增功能，与文末评论并存）：选中字在正文渲染纯文本中的位置凭据。
/// 存段落指纹＋段序＋段内偏移＋选中文本＋前后文（各 24 字），正文编辑后
/// 多级找回（见 resolve）；全失效回 nil，调用方降级文末并留原句引用。
/// 旧版本记录无此字段（可选、合成 Codable 容缺），旧 App 读新记录忽略
/// 未知字段，同步双向兼容。
struct BearyAnnotationAnchor: Codable, Equatable {
    var paragraphFingerprint: String
    var paragraphIndex: Int
    var startOffset: Int
    var selectedText: String
    var prefix: String
    var suffix: String

    private static let contextLength = 24

    /// 段落指纹：归一空白后的 FNV-1a 64 位十六进制。只作同段判等，
    /// 不作安全用途；确定性保证多设备同段同值。
    static func fingerprint(of paragraph: String) -> String {
        let normalized = paragraph
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in normalized.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    /// 正文按换行切段，返回每段在全文中的范围（不含换行符本身）。
    static func paragraphRanges(in text: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var start = 0
        while start <= text.length {
            let rest = NSRange(location: start, length: text.length - start)
            let newline = text.range(of: "\n", options: [], range: rest)
            if newline.location == NSNotFound {
                ranges.append(NSRange(location: start, length: text.length - start))
                break
            }
            ranges.append(NSRange(location: start, length: newline.location - start))
            start = newline.location + 1
            if start > text.length { break }
            if start == text.length {
                ranges.append(NSRange(location: start, length: 0))
                break
            }
        }
        return ranges.isEmpty ? [NSRange(location: 0, length: 0)] : ranges
    }

    /// 由全文与选中范围建锚点（跨段选中锚首段，selectedText 含换行）。
    static func make(text: String, range: NSRange) -> BearyAnnotationAnchor? {
        let ns = text as NSString
        guard range.location >= 0, range.length > 0,
              range.location + range.length <= ns.length else { return nil }
        let paragraphs = paragraphRanges(in: ns)
        let index = paragraphs.firstIndex {
            range.location >= $0.location && range.location <= $0.location + $0.length
        } ?? max(0, paragraphs.count - 1)
        let paragraph = paragraphs[index]
        let prefixStart = max(0, range.location - contextLength)
        let suffixEnd = min(ns.length, range.location + range.length + contextLength)
        return BearyAnnotationAnchor(
            paragraphFingerprint: fingerprint(of: ns.substring(with: paragraph)),
            paragraphIndex: index,
            startOffset: range.location - paragraph.location,
            selectedText: ns.substring(with: range),
            prefix: ns.substring(with: NSRange(
                location: prefixStart, length: range.location - prefixStart)),
            suffix: ns.substring(with: NSRange(
                location: range.location + range.length,
                length: suffixEnd - range.location - range.length)))
    }

    /// 多级找回选中范围：①同指纹段内偏移直达；②同指纹段内搜选中文本、
    /// 前后文打分；③全篇搜选中文本、前后文＋段距打分；④前后文夹逼
    /// （选中文本本身被改时，取 prefix 尾与 suffix 头之间长度相近的段）。
    /// 全失效回 nil。
    func resolve(in text: String) -> NSRange? {
        let ns = text as NSString
        guard !selectedText.isEmpty, ns.length > 0, paragraphIndex >= 0, startOffset >= 0 else { return nil }
        let paragraphs = Self.paragraphRanges(in: ns)
        let selectedLength = (selectedText as NSString).length

        // ① 同指纹段（多段同指纹取离原段序最近者）内偏移直达。
        let fingerprintMatches = paragraphs.enumerated().filter {
            Self.fingerprint(of: ns.substring(with: $0.element)) == paragraphFingerprint
        }
        let clampedParagraphIndex = min(paragraphIndex, paragraphs.count)
        if let match = fingerprintMatches.min(by: {
            abs($0.offset - clampedParagraphIndex) < abs($1.offset - clampedParagraphIndex)
        }) {
            let candidate = NSRange(
                location: match.element.location + startOffset, length: selectedLength)
            if candidate.location >= 0, candidate.location <= ns.length,
               candidate.length <= ns.length - candidate.location,
               ns.substring(with: candidate) == selectedText {
                return candidate
            }
        }

        // ②③ 搜全部出现位置打分：前后文吻合字数为主，同指纹段加权，
        // 段距扣分；同分取靠前者，保证确定性。须有证据才认（同指纹段／
        // 前后文吻合／足够长的唯一出现），原句已删、同词别处出现时
        // 不误染，落到夹逼／失效降级。
        var best: (range: NSRange, score: Int, evidence: Bool)?
        var occurrences = 0
        var searchStart = 0
        while searchStart < ns.length {
            let found = ns.range(
                of: selectedText, options: [],
                range: NSRange(location: searchStart, length: ns.length - searchStart))
            guard found.location != NSNotFound else { break }
            let paragraphIndexOfFound = paragraphs.firstIndex {
                found.location >= $0.location && found.location <= $0.location + $0.length
            } ?? 0
            occurrences += 1
            let context = contextScore(in: ns, around: found)
            var score = context * 4
            let sameParagraph = fingerprintMatches.contains {
                $0.offset == paragraphIndexOfFound
            }
            if sameParagraph { score += 64 }
            score -= abs(paragraphIndexOfFound - clampedParagraphIndex)
            if best.map({ score > $0.score }) ?? true {
                best = (found, score, sameParagraph || context >= 3)
            }
            searchStart = found.location + 1
        }
        if let best, best.evidence
            || (occurrences == 1 && selectedLength >= 4) {
            return best.range
        }

        // ④ 前后文夹逼：prefix 尾与 suffix 头都还在、间距与原选中长
        // 相近（0.5~2 倍）时，夹逼段即编辑后的选中段。
        guard !prefix.isEmpty, !suffix.isEmpty else { return nil }
        let prefixTail = String(prefix.suffix(min(prefix.count, 12)))
        let suffixHead = String(suffix.prefix(min(suffix.count, 12)))
        var clampStart = 0
        while clampStart < ns.length {
            let prefixFound = ns.range(
                of: prefixTail, options: [],
                range: NSRange(location: clampStart, length: ns.length - clampStart))
            guard prefixFound.location != NSNotFound else { break }
            let gapStart = prefixFound.location + prefixFound.length
            let suffixFound = ns.range(
                of: suffixHead, options: [],
                range: NSRange(location: gapStart, length: ns.length - gapStart))
            if suffixFound.location != NSNotFound {
                let gap = suffixFound.location - gapStart
                if gap > 0, gap * 2 >= selectedLength, gap <= selectedLength * 2 {
                    return NSRange(location: gapStart, length: gap)
                }
            }
            clampStart = prefixFound.location + 1
        }
        return nil
    }

    /// 前后文吻合字数：prefix 与选中前文本的公共后缀长＋suffix 与
    /// 选中后文本的公共前缀长（按 Character 计，够打分用）。
    private func contextScore(in ns: NSString, around range: NSRange) -> Int {
        let beforeStart = max(0, range.location - Self.contextLength * 2)
        let before = ns.substring(with: NSRange(
            location: beforeStart, length: range.location - beforeStart))
        let afterEnd = min(ns.length, range.location + range.length + Self.contextLength * 2)
        let after = ns.substring(with: NSRange(
            location: range.location + range.length,
            length: afterEnd - range.location - range.length))
        var prefixScore = 0
        for (a, b) in zip(prefix.reversed(), before.reversed()) {
            guard a == b else { break }
            prefixScore += 1
        }
        var suffixScore = 0
        for (a, b) in zip(suffix, after) {
            guard a == b else { break }
            suffixScore += 1
        }
        return prefixScore + suffixScore
    }
}

/// 评论一条（切片 3）：不可编辑，新增按 uuid 并集、删除墓碑恒胜
/// 且先到压制后到正文、墓碑长留（不回收，防旧设备带回正文复活）。
/// 墓碑不带正文与图哈希（删除即剥离，同步载荷里不留已删内容；
/// 撤销删除靠 UI 在窗口内持有原记录恢复，见详情页评论区）。
/// imageHash 为评论图字节的 SHA-256（字节先落持久目录才建记录，
/// 与头像同口径）；删评论不删字节（引用保留延迟回收）。
struct BearyCommentSyncRecord: Codable, Equatable {
    var uuid: String
    var entryId: String
    var content: String
    var imageHash: String?
    var createdAt: Int64
    var deleted: Bool
    /// 批注锚点：nil＝文末评论（旧评论与底部直写）；
    /// 非 nil＝段下批注，选中字染色＋手绘线。旧记录无此字段容缺解码。
    var anchor: BearyAnnotationAnchor? = nil

    /// 两条同 uuid 记录的合并裁决：墓碑恒胜（任一为墓碑即墓碑，
    /// 且结果正文／图哈希／锚点剥离）；同为活记录时按
    /// (createdAt, entryId, content, imageHash, anchor) 元组取大，保证
    /// merge 交换律成立（同 uuid 内容本应一致，取大只为收敛）。
    static func merge(_ a: BearyCommentSyncRecord, _ b: BearyCommentSyncRecord) -> BearyCommentSyncRecord {
        if a.deleted || b.deleted {
            let tombstone = a.deleted ? a : b
            return BearyCommentSyncRecord(
                uuid: tombstone.uuid, entryId: tombstone.entryId,
                content: "", imageHash: nil,
                createdAt: tombstone.createdAt, deleted: true)
        }
        let keyA = (a.createdAt, a.entryId, a.content, a.imageHash ?? "",
                    Self.anchorKey(a.anchor))
        let keyB = (b.createdAt, b.entryId, b.content, b.imageHash ?? "",
                    Self.anchorKey(b.anchor))
        return keyA >= keyB ? a : b
    }

    /// 锚点全字段入 merge 键：同 uuid 仅锚点偏移／前后文不同时
    /// 也有全序，merge 交换律成立；无锚为空串（旧端回传丢锚时
    /// 带锚版本胜出，不丢批注定位）。
    private static func anchorKey(_ anchor: BearyAnnotationAnchor?) -> String {
        guard let anchor else { return "" }
        return [anchor.paragraphFingerprint, String(anchor.paragraphIndex),
                String(anchor.startOffset), anchor.selectedText,
                anchor.prefix, anchor.suffix].joined(separator: "\u{1}")
    }
}

/// Presentation only. Entry.didSet retires the page on every assignment,
/// including revision, raw content, image keys, visibility and identity changes.
struct BearyAnnotationInputs: Equatable {
    var page: UUID
    var clear: BearyLocalClearDurableState.LocalMutationTicket?
    var owner: BearyBookmarkProjection.Owner?
    var style: Int
    var category: String
    // 粗体字档：与 category 同理进签名，开关切换时正文富文本重建。
    var legibility: Int = 0
    var contrast: Int
    var indent: Bool
    var zone: String
    var comments: [BearyCommentSyncRecord]

    // A hit retains the existing TextKit storage and selection. Never cache
    // an attributed string or a permission decision for a later callback.
    func baseIfNeeded(applied: Bool, locked: Bool, visible: Bool,
                      build: () -> NSAttributedString) -> NSAttributedString? {
        if applied, owner != nil, clear != nil, !locked, visible { return nil }
        return build()
    }

    // Canonically equivalent strings can have different TextKit offsets.
    static func sameText(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.utf8.elementsEqual(b.utf8)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.page == rhs.page, lhs.clear == rhs.clear, lhs.owner == rhs.owner,
              lhs.style == rhs.style,
              lhs.category == rhs.category, lhs.legibility == rhs.legibility,
              lhs.contrast == rhs.contrast,
              lhs.indent == rhs.indent, lhs.zone == rhs.zone else { return false }
        return lhs.comments.elementsEqual(rhs.comments) { a, b in
            a == b && sameText(a.uuid, b.uuid) && sameText(a.entryId, b.entryId)
                && sameText(a.content, b.content) && sameText(a.imageHash, b.imageHash)
                && sameText(a.anchor?.selectedText, b.anchor?.selectedText)
                && sameText(a.anchor?.prefix, b.anchor?.prefix)
                && sameText(a.anchor?.suffix, b.anchor?.suffix)
                && sameText(a.anchor?.paragraphFingerprint, b.anchor?.paragraphFingerprint)
        }
    }
}

/// Partition only by ranges actually published into the current body text.
/// A failed or unavailable inline placement remains a normal footer row.
struct BearyCommentPlacement {
    let inlineIDs: Set<String>
    let footerRecords: [BearyCommentSyncRecord]

    init(records: [BearyCommentSyncRecord], appliedRanges: [(uuid: String, range: NSRange)],
         appliedTextLength: Int?) {
        let candidates = Set(records.filter { $0.anchor != nil && $0.imageHash == nil }.map(\.uuid))
        let placed: Set<String>
        if let length = appliedTextLength, length > 0 {
            placed = Set(appliedRanges.compactMap { item in
                let range = item.range
                guard candidates.contains(item.uuid), range.location >= 0,
                      range.length > 0, range.location <= length,
                      range.length <= length - range.location else { return nil }
                return item.uuid
            })
        } else {
            placed = []
        }
        inlineIDs = placed
        footerRecords = records.filter { !placed.contains($0.uuid) }
    }
}

/// profile-assets 全集：一条腿交换的完整集合。解码容缺字段——旧版本
/// 发来的集合缺评论字段时按空集解，头像缺失按空记录解，
/// 不因字段增减整包失败。旧版本带回的自定义表情字段（emojis）
/// 不在 CodingKeys 内，解码直接忽略、不崩（功能已删，老数据不复活）。
struct BearyProfileAssetsSet: Codable, Equatable {
    var avatar: BearyAvatarSyncRecord
    var comments: [BearyCommentSyncRecord]

    // Zero version loses to every saved legacy avatar, including removals.
    var diaryOnly: Self { Self(avatar: .empty, comments: comments) }

    var isAvatarOnly: Bool {
        guard comments.isEmpty, avatar.updatedAt > 0 else { return false }
        guard let hash = avatar.hash else { return true }
        return hash.utf8.count == 64 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func resolvingAvatar(_ companion: BearyAvatarSyncRecord?) -> Self {
        guard let companion else { return self }
        return Self(avatar: .merge(avatar, companion), comments: comments)
    }

    func avatarChange(over remote: Self) -> Self? {
        guard avatar != remote.avatar, BearyAvatarSyncRecord.merge(avatar, remote.avatar) == avatar else { return nil }
        let value = Self(avatar: avatar, comments: [])
        return value.isAvatarOnly ? value : nil
    }

    func acceptsAvatarReceipt(_ saved: BearyAvatarSyncRecord, proof: BearyEntrySync.DiaryAdmission,
                              lifetimeCurrent: Bool) -> Bool {
        lifetimeCurrent && proof.current && isAvatarOnly && BearyAvatarSyncRecord.merge(avatar, saved) == saved
    }

    // Legacy clients replace one JSON field. An unresolved remote row cannot
    // be omitted (destructive) or echoed (unproven), so defer that replacement.
    func legacyExchange(remote: Self, proof: BearyEntrySync.DiaryAdmission?)
        -> (outgoing: Self?, deferred: Set<String>) {
        var deferred = Set<String>()
        func admitted(_ row: BearyCommentSyncRecord) -> Bool {
            if proof?.permits(.comment, row.entryId) == true { return true }
            if proof?.excluded.contains(row.entryId) != true && !Entry.sampleEntryIds.contains(row.entryId) {
                deferred.insert(row.entryId)
            }
            return false
        }
        let inbound = Self(avatar: remote.avatar, comments: remote.comments.filter(admitted))
        let unresolvedRemote = !deferred.isEmpty
        let local = Self(avatar: avatar, comments: comments.filter(admitted))
        guard !unresolvedRemote, proof?.current == true else { return (nil, deferred) }
        return (Self.merge(local: local, remote: inbound), deferred)
    }

    static let empty = BearyProfileAssetsSet(avatar: .empty, comments: [])

    init(avatar: BearyAvatarSyncRecord, comments: [BearyCommentSyncRecord]) {
        self.avatar = avatar
        self.comments = comments
    }

    private enum CodingKeys: String, CodingKey {
        case avatar, comments
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        avatar = try container.decodeIfPresent(BearyAvatarSyncRecord.self, forKey: .avatar) ?? .empty
        comments = try container.decodeIfPresent([BearyCommentSyncRecord].self, forKey: .comments) ?? []
    }

    /// 全集合并：头像 LWW；评论按 uuid 并集（墓碑恒胜）。
    /// 结果按 id 排序，保证两台设备合并出的集合逐字节一致、
    /// applyRemote 的变更判定稳定。
    static func merge(local: BearyProfileAssetsSet, remote: BearyProfileAssetsSet) -> BearyProfileAssetsSet {
        var commentByUUID: [String: BearyCommentSyncRecord] = [:]
        for record in local.comments + remote.comments {
            if let existing = commentByUUID[record.uuid] {
                commentByUUID[record.uuid] = BearyCommentSyncRecord.merge(existing, record)
            } else {
                // 单边墓碑也剥离正文：旧版本／对端若带正文的墓碑
                // 同步过来，本地不留已删内容。
                commentByUUID[record.uuid] = record.deleted
                    ? BearyCommentSyncRecord.merge(record, record)
                    : record
            }
        }
        return BearyProfileAssetsSet(
            avatar: BearyAvatarSyncRecord.merge(local.avatar, remote.avatar),
            comments: commentByUUID.values.sorted { $0.uuid < $1.uuid })
    }

    /// 某篇的活评论，旧到新（createdAt 升序、uuid 升序破平局，
    /// 与旧服务端列表序一致，详情页直接读它）。
    func liveComments(entryId: String) -> [BearyCommentSyncRecord] {
        comments.filter { !$0.deleted && $0.entryId == entryId }
            .sorted { a, b in
                if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                return a.uuid < b.uuid
            }
    }


    /// Strict live-day visibility proof; no missing, duplicate, archived,
    /// or locked row may authorize its count, even if a card was visible.
    static func verifiedCardCommentIDs(requested: Set<String>, liveEntries: [Entry]?) -> Set<String> {
        guard let liveEntries else { return [] }
        let matching = Dictionary(grouping: liveEntries.filter {
            $0.id.map { requested.contains($0) } == true
        }, by: { $0.id ?? "" })
        return Set(matching.compactMap { id, copies in
            copies.count == 1 && copies[0].isContentExposable ? id : nil
        })
    }

    /// Characters that render as nothing on their own: whitespace plus
    /// zero-width/format marks and the object replacement character. A
    /// body made only of these has no visible row, exactly like a blank
    /// body; marks inside visible text (e.g. ZWJ in an emoji sequence)
    /// are untouched because only an all-invisible body is rejected.
    private static let invisibleOnlyCharacters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn:
            "\u{200B}\u{200C}\u{200D}\u{200E}\u{200F}\u{2060}\u{FEFF}\u{FFFC}"))

    /// Shared presentation projection for cards and detail, not a store repair.
    /// Tombstones win for each UUID; reject cross-entry conflicts rather than
    /// displaying one ambiguous record twice or under the wrong entry.
    func displayableComments(visibleEntryIDs: Set<String>) -> [BearyCommentSyncRecord] {
        let byUUID = Dictionary(grouping: comments.filter { !$0.uuid.isEmpty }, by: { $0.uuid })
        return byUUID.values.compactMap { records in
            guard let first = records.first,
                  records.allSatisfy({ $0.entryId == first.entryId }),
                  visibleEntryIDs.contains(first.entryId) else { return nil }
            var winner = records.dropFirst().reduce(first, BearyCommentSyncRecord.merge)
            // Normalize a blank image hash in the projection copy only:
            // the detail row treats any non-nil hash as an image slot and
            // inline annotations require a nil hash, so "" / " " would
            // render a broken image slot or demote an annotation to the
            // footer. Stored records are never rewritten.
            let hash = (winner.imageHash ?? "")
                .trimmingCharacters(in: Self.invisibleOnlyCharacters)
            winner.imageHash = hash.isEmpty ? nil : hash
            // Match the detail's established N103 rule: an empty body with
            // no image has no visible row. Image-only and inline annotations
            // are still visible records. Never modify the original records.
            guard !winner.deleted,
                  !winner.content.trimmingCharacters(in: Self.invisibleOnlyCharacters).isEmpty
                    || winner.imageHash != nil
            else { return nil }
            return winner
        }
    }

    func displayableComments(entryId: String) -> [BearyCommentSyncRecord] {
        displayableComments(visibleEntryIDs: [entryId]).sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.uuid < b.uuid
        }
    }

    /// Count only ordinary replies after visibility, deduplication and deletion checks.
    /// A note keeps its identity even when its anchor no longer resolves inline.
    func liveCommentCounts(visibleEntryIDs: Set<String>) -> [String: Int] {
        var counts: [String: Int] = [:]
        for record in displayableComments(visibleEntryIDs: visibleEntryIDs) where record.anchor == nil {
            counts[record.entryId, default: 0] += 1
        }
        return counts
    }

    /// 活评论引用的图哈希（去重、排序，字节补齐清单用）。
    var liveCommentImageHashes: [String] {
        Array(Set(comments.filter { !$0.deleted }.compactMap { $0.imageHash })).sorted()
    }

    /// 本集引用的全部媒体哈希（缺失字节补齐的清单来源）。
    var referencedHashes: [String] {
        var hashes: [String] = []
        if let hash = avatar.hash { hashes.append(hash) }
        hashes += comments.filter { !$0.deleted }.compactMap { $0.imageHash }
        return hashes
    }
}

// MARK: - 本地 store

/// profile-assets local state: one single local bucket in
/// UserDefaults (the -1 bucket for every account; legacy
/// per-account sets merge into it). Small asset bytes live in
/// Application Support, addressed by hash (one copy per byte set).
enum BearyProfileAssetsStore {

    /// 记录集变更广播名（与收藏腿同款：原始字符串，App 侧观察者按名订阅）。
    static let changedName = Notification.Name("bearyProfileAssetsChanged")

    private static let deviceIdKey = "beary.v2.profileAssets.deviceId"

    /// 记录集读-改-写互斥：本地增删（后台队列）与同步腿 applyRemote
    /// （同步队列／LAN 入站）并发时不互相覆盖。postChanged 异步派发
    /// 主线程，锁内调用不死锁。
    private static let mutationLock = NSLock()

    // The notification is asynchronous. Fence offscreen measurements at
    // the primary write itself, including ABA, independently of the archive.
    private static var cardWriteGeneration: UInt64 = 0
    struct CardRevision: Equatable {
        let write: UInt64
        let evidence: UInt64
    }

    static func submitIfCardCurrent(_ expected: CardRevision, _ start: () -> Bool) -> Bool {
        guard mutationLock.try() else { return false }
        defer { mutationLock.unlock() }
        guard expected.write == cardWriteGeneration else { return false }
        return BearyAuxStoreGuard.submitIfEvidenceCurrent(forKey: key(accountId: -1),
                                                          generation: expected.evidence, start)
    }

    static func cardRevision() -> CardRevision? {
        guard mutationLock.try() else { return nil }
        defer { mutationLock.unlock() }
        let evidence = BearyAuxStoreGuard.defaultsEvidenceRevision(forKey: key(accountId: -1))
        guard evidence.isIdle else { return nil }
        return CardRevision(write: cardWriteGeneration, evidence: evidence.generation)
    }

    // UI undo receipts are finite and process-local (the toast is, too).
    // Every successful save drops receipts when their exact tombstone
    // changes; a restore/delete ABA cannot reuse an old token.
    private struct ActiveCommentDeletion {
        let token: UUID
        let tombstone: BearyCommentSyncRecord
        let order: UInt64
    }
    private static var activeCommentDeletions: [String: ActiveCommentDeletion] = [:]
    private static var commentDeletionOrder: UInt64 = 0

    /// Single local bucket (settled 2026-12-22): diaries and comments
    /// ignore the account, so accountId never selects a different set.
    /// Owner authorization is enforced by callers, not by bucketing.
    static func key(accountId: Int) -> String {
        "beary.v2.profileAssets.-1"
    }

    /// 本机稳定 deviceId（头像 LWW 破平局用）：首次生成后落盘复用，
    /// 不随账号变；重装后是新 id（旧记录靠 updatedAt 仍能裁决）。
    static var deviceId: String {
        if let existing = UserDefaults.standard.string(forKey: deviceIdKey), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString
        UserDefaults.standard.set(generated, forKey: deviceIdKey)
        return generated
    }

    /// 解码缓存（补修组 D）：set() 是列表行热路径——黄脸识别每行
    /// 经 ownDoodlesSlug 问头像哈希（#3780），此前每行把整集
    /// （头像＋评论记录）从 UserDefaults 读出再 JSON 解码一遍，
    /// slug 缓存被解码抵消。缓存以原始字节校验：字节未变直接回
    /// 上次解码结果（值类型 COW 拷贝），字节变了才重解码；外部
    /// 直写/清掉该 key（测试、清数据）字节对不上自动失效，不钉死
    /// 旧集。save 同步更新缓存，本进程写入不回读。独立锁：set()
    /// 常在 mutationLock 内被调用，不能共用同一把非递归锁；
    /// 锁序恒 mutationLock -> cacheLock，set() 只取 cacheLock。
    private static var cachedSetData: Data?
    private static var cachedSet: BearyProfileAssetsSet?
    private static let cacheLock = NSLock()

    // Versioned provenance belongs to the exact single profile-assets
    // bucket. Its durable confirmation is bound to the actual source bytes
    // and the unique quarantine keys present at the verified write.
    private enum RecoveryProof: Equatable {
        case absent
        case pending
        case confirmed(source: String, quarantine: String)
        case unknown
    }

    private static func recoveryProofKey(forKey storeKey: String) -> String {
        storeKey + ".commentRecovery"
    }

    private static func recoveryProof(forKey storeKey: String) -> RecoveryProof {
        let defaults = UserDefaults.standard
        guard let raw = defaults.object(forKey: recoveryProofKey(forKey: storeKey)) else { return .absent }
        guard let proof = raw as? [String: Any], proof["version"] as? Int == 1,
              let state = proof["state"] as? String else { return .unknown }
        if state == "pending" { return .pending }
        guard state == "confirmed", let source = proof["sourceSHA256"] as? String,
              let quarantine = proof["quarantineSHA256"] as? String,
              source.count == 64, quarantine.count == 64 else { return .unknown }
        return .confirmed(source: source, quarantine: quarantine)
    }

    private static func markProfileRecoveryPending(forKey storeKey: String) -> Bool {
        let defaults = UserDefaults.standard
        defaults.set(["version": 1, "state": "pending"] as [String: Any],
                     forKey: recoveryProofKey(forKey: storeKey))
        cacheLock.lock()
        cachedHistoricalRecoveryEvidence = nil
        cacheLock.unlock()
        return recoveryProof(forKey: storeKey) == .pending
    }

    // Independent of the general decode cache: an additive future schema
    // can decode successfully there but still must not be shown as current.
    private struct DetailSourceVerdict {
        let bytes: Data
        let supported: Bool
        let fingerprint: String?
    }
    private static var cachedDetailSourceVerdict: DetailSourceVerdict?

    private static func detailSourceVerdict(_ bytes: Data, knownCurrent: Bool = false) -> DetailSourceVerdict {
        cacheLock.lock()
        if let cached = cachedDetailSourceVerdict, cached.bytes == bytes {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        let supported = knownCurrent || !BearyStoreSchema.isNewerThanSupported(bytes)
        let verdict = DetailSourceVerdict(bytes: bytes, supported: supported,
                                         fingerprint: supported ? BearyCrypto.sha256Hex(bytes) : nil)
        cacheLock.lock()
        cachedDetailSourceVerdict = verdict
        cacheLock.unlock()
        return verdict
    }

    private struct RecoveryEvidence {
        let hasQuarantine: Bool
        let fingerprint: String
        let revision: BearyAuxStoreGuard.DefaultsEvidenceRevision

        func isCurrent(forKey storeKey: String) -> Bool {
            revision.isIdle && revision == BearyAuxStoreGuard.defaultsEvidenceRevision(forKey: storeKey)
        }
    }

    private struct HistoricalRecoveryEvidence {
        let bytes: Data?
        let proof: RecoveryProof
        let clearTicket: BearyLocalClearDurableState.LocalMutationTicket
        let evidence: RecoveryEvidence
    }
    private static var cachedHistoricalRecoveryEvidence: HistoricalRecoveryEvidence?

    /// Guard-generated quarantine keys are unique and never overwritten.
    /// Hash their unambiguous length-prefixed identity, not stored content.
    /// Normal detail reads reuse evidence by exact source/marker/generation;
    /// actual isolation invalidates the cache before changing a key.
    private static func currentRecoveryEvidence(storeKey: String) -> RecoveryEvidence? {
        let before = BearyAuxStoreGuard.defaultsEvidenceRevision(forKey: storeKey)
        guard before.isIdle else { return nil }
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)
        let keys = UserDefaults.standard.dictionaryRepresentation().keys.filter {
            $0.hasPrefix(storeKey + ".corrupt-") || $0.hasPrefix(backupKey + ".corrupt-")
        }.sorted()
        let generation = keys.map { "\($0.utf8.count):\($0)" }.joined()
        let fingerprint = BearyCrypto.sha256Hex(Data(generation.utf8))
        guard before == BearyAuxStoreGuard.defaultsEvidenceRevision(forKey: storeKey) else { return nil }
        return RecoveryEvidence(hasQuarantine: !keys.isEmpty, fingerprint: fingerprint, revision: before)
    }

    private static func historicalRecoveryEvidence(
        storeKey: String, bytes: Data?, proof: RecoveryProof,
        clearTicket: BearyLocalClearDurableState.LocalMutationTicket
    ) -> RecoveryEvidence? {
        let revision = BearyAuxStoreGuard.defaultsEvidenceRevision(forKey: storeKey)
        guard revision.isIdle else { return nil }
        cacheLock.lock()
        if let cached = cachedHistoricalRecoveryEvidence, cached.bytes == bytes,
           cached.proof == proof, cached.clearTicket == clearTicket, cached.evidence.revision == revision {
            cacheLock.unlock()
            return cached.evidence
        }
        cacheLock.unlock()
        guard let evidence = currentRecoveryEvidence(storeKey: storeKey) else { return nil }
        cacheLock.lock()
        cachedHistoricalRecoveryEvidence = HistoricalRecoveryEvidence(
            bytes: bytes, proof: proof, clearTicket: clearTicket, evidence: evidence)
        cacheLock.unlock()
        return evidence
    }

    /// A direct replacement by a migration/restore can change the stored
    /// bytes without passing through save(). Replace an old decode cache only
    /// after checking that these exact new bytes remain the current primary.
    /// Later writers still key reads by bytes and publish their own cache.
    private static func cacheDecodedPrimary(_ decoded: BearyProfileAssetsSet, data: Data,
                                            storeKey: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard UserDefaults.standard.data(forKey: storeKey) == data else { return }
        cachedSetData = data
        cachedSet = decoded
    }

    /// 该账号的记录集（展示读）：无记录回空集；记录在却解不出
    /// 时先隔离原值、再用 last-good 自愈，恢复不了回空集展示
    /// （原值已隔离保留、已提示）。写路径一律走 setStrict，
    /// 损坏中止写入，不拿空集整表覆盖评论/批注/头像与墓碑。
    static func set(accountId: Int) -> BearyProfileAssetsSet {
        setStrict(accountId: accountId) ?? .empty
    }

    /// 严格读记录集：无记录回空集；解得出回记录集；记录在却
    /// 解不出时隔离原值并用 last-good 自愈（恢复成功回恢复的
    /// 集），无 last-good 可恢复回 nil——调用方据此中止本次
    /// 写入/合并。缓存只缓存成功解码的字节，损坏字节不进
    /// 缓存冒充空集（否则隔离后同字节仍回空、写守卫失效）。
    static func completeExportSet(accountId: Int) -> BearyProfileAssetsSet? {
        let storeKey = key(accountId: accountId)
        let defaults = UserDefaults.standard
        guard let value = defaults.object(forKey: storeKey) else {
            return BearyAuxStoreGuard.hasExportRecoveryEvidence(forKey: storeKey) ? nil : .empty
        }
        guard let data = value as? Data, !BearyStoreSchema.isNewerThanSupported(data) else { return nil }
        return try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: data)
    }

    static func setStrict(accountId: Int) -> BearyProfileAssetsSet? {
        readStrict(accountId: accountId, mutationLockHeld: false, recoveryTicket: nil)
    }

    /// Existing mutation callers already serialize the read/modify/save.
    /// Public display readers remain nonblocking on their normal cache path.
    private static func setStrictUnderMutationLock(
        accountId: Int, recoveryTicket: BearyLocalClearDurableState.LocalMutationTicket
    ) -> BearyProfileAssetsSet? {
        readStrict(accountId: accountId, mutationLockHeld: true, recoveryTicket: recoveryTicket)
    }

    private static func readStrict(
        accountId: Int, mutationLockHeld: Bool,
        recoveryTicket: BearyLocalClearDurableState.LocalMutationTicket?
    ) -> BearyProfileAssetsSet? {
        let storeKey = key(accountId: accountId)
        let defaults = UserDefaults.standard
        let data = defaults.data(forKey: storeKey)
        if data == nil, let raw = defaults.object(forKey: storeKey) {
            return recoverCorruptProfileSet(storeKey: storeKey, expected: raw,
                mutationLockHeld: mutationLockHeld, recoveryTicket: recoveryTicket)
        }
        cacheLock.lock()
        if data == cachedSetData, let cached = cachedSet {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        guard let data else {
            cacheLock.lock()
            cachedSetData = nil
            cachedSet = .empty
            cacheLock.unlock()
            return .empty
        }
        guard let decoded = try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: data) else {
            // Future schema remains read-only; never quarantine it.
            if BearyStoreSchema.isNewerThanSupported(data) { return nil }
            return recoverCorruptProfileSet(storeKey: storeKey, expected: data,
                mutationLockHeld: mutationLockHeld, recoveryTicket: recoveryTicket)
        }
        cacheDecodedPrimary(decoded, data: data, storeKey: storeKey)
        return decoded
    }

    /// Serialize actual recovery, not every display read. Recheck the
    /// value observed before lock acquisition so a new valid write cannot
    /// be quarantined in place of the damaged value. Clear drains this
    /// finite admitted recovery before removing destination data.
    private static func recoverCorruptProfileSet(
        storeKey: String, expected: Any, mutationLockHeld: Bool,
        recoveryTicket: BearyLocalClearDurableState.LocalMutationTicket?
    ) -> BearyProfileAssetsSet? {
        if !mutationLockHeld {
            guard mutationLock.try() else { return nil }
        }
        defer { if !mutationLockHeld { mutationLock.unlock() } }
        let ticket = recoveryTicket ?? BearyLocalClearDurableState.captureLocalMutation()
        return BearyLocalClearDurableState.withLocalMutation(ticket) { () -> BearyProfileAssetsSet? in
            let defaults = UserDefaults.standard
            guard let current = defaults.object(forKey: storeKey),
                  (current as? NSObject)?.isEqual(expected) == true,
                  BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                  markProfileRecoveryPending(forKey: storeKey) else { return nil }
            BearyAuxStoreGuard.quarantineDefaultsValue(forKey: storeKey)
            guard BearyAuxStoreGuard.restoreDefaultsLastGood(forKey: storeKey, validate: {
                (try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: $0)) != nil
            }), let healedData = defaults.data(forKey: storeKey),
               let healed = try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: healedData)
            else {
                cacheLock.lock()
                cachedSetData = nil
                cachedSet = nil
                cacheLock.unlock()
                return nil
            }
            cacheDecodedPrimary(healed, data: healedData, storeKey: storeKey)
            return healed
        } ?? nil
    }

    /// 写记录集：写前守卫——现有值在却解不出时先隔离并中止
    /// 本次写入（回 false），不整表覆盖；写成功后存 last-good。
    @discardableResult
    private static func save(_ set: BearyProfileAssetsSet, accountId: Int,
                             readTicket: BearyLocalClearDurableState.LocalMutationTicket,
                             mayCommit: () -> Bool = { true }) -> Bool {
        // The ticket precedes the caller's locked read; never capture a new
        // generation after constructing a potentially retired replacement.
        // Clear drains this finite admitted write before deleting defaults.
        BearyLocalClearDurableState.withLocalMutation(readTicket) { () -> Bool in
            let storeKey = key(accountId: accountId)
            let defaults = UserDefaults.standard
            guard BearyStoreSchema.mayWrite(defaultsData: defaults.data(forKey: storeKey)),
                  let data = BearyStoreSchema.encodeObject(set, encoder: JSONEncoder()) else { return false }
            if let raw = defaults.object(forKey: storeKey) {
                guard let previous = raw as? Data,
                      (try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: previous)) != nil else {
                    guard mayCommit(), BearyLocalClearDurableState.acceptsLocalMutation(readTicket),
                          markProfileRecoveryPending(forKey: storeKey) else { return false }
                    _ = BearyAuxStoreGuard.quarantineDefaultsValue(forKey: storeKey)
                    return false
                }
            }
            // Encoding and validation can outlive an MCP admission.
            guard mayCommit() else { return false }
            cardWriteGeneration &+= 1
            defaults.set(data, forKey: storeKey)
            BearyAuxStoreGuard.saveDefaultsLastGood(data, forKey: storeKey)
            if !activeCommentDeletions.isEmpty {
                let tracked = set.comments.filter { activeCommentDeletions[$0.uuid] != nil }
                let byUUID = Dictionary(grouping: tracked, by: { $0.uuid })
                activeCommentDeletions = activeCommentDeletions.filter { pair in
                    byUUID[pair.key] == [pair.value.tombstone]
                }
            }
            // Current encoder supplies the supported schema; the fingerprint
            // cache remains separate from the general decoded object cache.
            let verdict = detailSourceVerdict(data, knownCurrent: true)
            // A new confirmed marker requires a fresh actual key scan at
            // the write boundary, not a historical/read-cache observation.
            if BearyLocalClearDurableState.acceptsLocalMutation(readTicket),
               let evidence = currentRecoveryEvidence(storeKey: storeKey),
               defaults.data(forKey: storeKey) == data,
               defaults.data(forKey: BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)) == data,
               evidence.isCurrent(forKey: storeKey),
               let digest = verdict.fingerprint {
                defaults.set(["version": 1, "state": "confirmed",
                              "sourceSHA256": digest, "quarantineSHA256": evidence.fingerprint] as [String: Any],
                             forKey: recoveryProofKey(forKey: storeKey))
            }
            cacheLock.lock()
            cachedHistoricalRecoveryEvidence = nil
            cachedSetData = data
            cachedSet = set
            cacheLock.unlock()
            return true
        } ?? false
    }

    private static func postChanged() {
        DispatchQueue.main.async {
            BearyBroadcast.post(name: changedName, object: nil)
        }
    }

    /// 合并对端全集进本地（腿的收尾）：有变化才写盘＋广播。
    @discardableResult
    static func applyRemote(_ remote: BearyProfileAssetsSet, accountId: Int, commentsOnly: Bool = false) -> Bool {
        // D24：入库前钳未来时间戳（合并算法不动）。
        let remote = BearyClockClamp.profileAssets(remote)
        guard let readTicket = BearyLocalClearDurableState.captureLocalMutation() else { return false }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard BearyLocalClearDurableState.acceptsLocalMutation(readTicket) else { return false }
        // 本地集损坏且无 last-good 可恢复时中止本轮合并：拿空集
        // 接远端会丢本地独有评论与全部墓碑（已删评论复活），
        // 原值已隔离；下轮同步面对真空/恢复态再合并。
        guard let local = setStrictUnderMutationLock(accountId: accountId, recoveryTicket: readTicket) else { return false }
        var merged = BearyProfileAssetsSet.merge(local: local, remote: remote)
        if commentsOnly { merged.avatar = local.avatar }
        guard merged != local else { return false }
        guard save(merged, accountId: accountId, readTicket: readTicket) else { return false }
        postChanged()
        return true
    }

    /// 本地设置头像：字节须先经 storeAssetData 落盘校验（先落盘、后建
    /// 记录，记录指向的字节本机恒在）。updatedAt 取当前毫秒；与现行
    /// 记录同哈希时仍刷新时间（用户明确重设即最新意图）。
    static func replaceLocalAvatar(_ data: Data, expected: BearyAvatarSyncRecord,
                                   ticket: BearyLocalClearDurableState.LocalMutationTicket,
                                   mayCommit: () -> Bool) -> Bool {
        guard mayCommit(),
              let hash = BearyLocalClearDurableState.withLocalMutation(ticket, { storeAssetData(data, clearTicket: ticket) }) ?? nil
        else { return false }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard mayCommit(), var current = setStrictUnderMutationLock(accountId: -1, recoveryTicket: ticket),
              current.avatar == expected else { return false }
        current.avatar = BearyAvatarSyncRecord(hash: hash, updatedAt: Int64(Date.nowMs), deviceId: deviceId)
        guard save(current, accountId: -1, readTicket: ticket, mayCommit: mayCommit) else { return false }
        postChanged()
        return true
    }

    static func setAvatar(hash: String, accountId: Int, nowMs: Int64? = nil) {
        guard let readTicket = BearyLocalClearDurableState.captureLocalMutation() else { return }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard BearyLocalClearDurableState.acceptsLocalMutation(readTicket) else { return }
        guard var current = setStrictUnderMutationLock(accountId: accountId, recoveryTicket: readTicket) else { return }
        current.avatar = BearyAvatarSyncRecord(
            hash: hash,
            updatedAt: nowMs ?? Int64(Date.nowMs),
            deviceId: deviceId)
        save(current, accountId: accountId, readTicket: readTicket)
        postChanged()
    }

    /// 主动移除头像：写当前时间的空墓碑（现行 UI 无移除入口，本函数
    /// 只备结构与后续入口；字节不删，引用保留延迟回收与评论图同口径）。
    static func removeAvatar(accountId: Int, nowMs: Int64? = nil) {
        guard let readTicket = BearyLocalClearDurableState.captureLocalMutation() else { return }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard BearyLocalClearDurableState.acceptsLocalMutation(readTicket) else { return }
        guard var current = setStrictUnderMutationLock(accountId: accountId, recoveryTicket: readTicket) else { return }
        current.avatar = BearyAvatarSyncRecord(
            hash: nil,
            updatedAt: nowMs ?? Int64(Date.nowMs),
            deviceId: deviceId)
        save(current, accountId: accountId, readTicket: readTicket)
        postChanged()
    }

    /// 游客头像并入账号桶：按头像 LWW 恒并（updatedAt 新者胜，
    /// 与集合 merge 同裁决）——旧口径账号已有记录就整条漏并，
    /// 游客期新设的头像登录后消失。账号墓碑更新时仍压过游客
    /// 旧头像，移除意图不被复活。游客原件保留，再登录去重。
    @discardableResult
    static func adoptGuestAvatarIfNeeded(accountId: Int) -> Bool {
        guard let readTicket = BearyLocalClearDurableState.captureLocalMutation() else { return false }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard BearyLocalClearDurableState.acceptsLocalMutation(readTicket) else { return false }
        guard accountId != -1 else { return false }
        guard let account = setStrictUnderMutationLock(accountId: accountId, recoveryTicket: readTicket),
              let guest = setStrictUnderMutationLock(accountId: -1, recoveryTicket: readTicket) else { return false }
        guard !guest.avatar.isEmpty else { return false }
        var merged = account
        merged.avatar = BearyAvatarSyncRecord.merge(account.avatar, guest.avatar)
        guard merged != account else { return false }
        guard save(merged, accountId: accountId, readTicket: readTicket) else { return false }
        postChanged()
        return true
    }

    // MARK: 评论（切片 3）

    // 示例篇评论不并入账号、不外发（id 集合唯一定义在
    // Entry.sampleEntryIds，收口 2026-12-20）。

    /// 评论正文上限（与输入框／旧服务端同值）。
    static let commentMaxContentCount = 5000

    /// 某篇活评论（旧到新），详情页评论区的本地来源。
    static func liveComments(entryId: String, accountId: Int) -> [BearyCommentSyncRecord] {
        set(accountId: accountId).liveComments(entryId: entryId)
    }

    /// Detail rendering uses the same presentation semantics as card counts.
    /// Keep its existing local recovery read, without weakening the card's
    /// stricter read-only privacy/source proof for off-detail exposure.
    /// Single local bucket: accountId does not isolate storage (see
    /// key(accountId:)); callers gate on owner/author before exposing.
    static func displayableComments(entryId: String, accountId: Int) -> [BearyCommentSyncRecord] {
        guard !entryId.isEmpty else { return [] }
        return set(accountId: accountId).displayableComments(entryId: entryId)
    }

    /// Detail receipt: confirmed empty is different from unavailable or
    /// recovered data. The normal read is cache-backed and nonblocking;
    /// only damaged values may try the original guarded recovery path.
    struct DetailCommentRead {
        let records: [BearyCommentSyncRecord]
        let isComplete: Bool
    }

    private enum DetailPrimaryRead {
        case result(DetailCommentRead)
        case damaged
    }

    // Use the primary-only leg. Display recovery must never recreate an outbound comment.
    static func strictMCPComments(entryId: String, accountId: Int) -> [BearyCommentSyncRecord]? {
        guard !entryId.isEmpty, let ticket = BearyLocalClearDurableState.captureLocalMutation(),
              case .result(let result) = readDetailPrimary(entryId: entryId, accountId: accountId,
                                                          clearTicket: ticket, liveForMCP: true),
              result.isComplete else { return nil }
        return result.records
    }

    private static func readDetailPrimary(
        entryId: String, accountId: Int, clearTicket: BearyLocalClearDurableState.LocalMutationTicket,
        liveForMCP: Bool = false
    ) -> DetailPrimaryRead {
        let unavailable = DetailCommentRead(records: [], isComplete: false)
        guard BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else { return .result(unavailable) }
        let defaults = UserDefaults.standard
        let storeKey = key(accountId: accountId)
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)
        // Old string-only markers and malformed versions are uncertain.
        let proof = recoveryProof(forKey: storeKey)
        let backupExists = defaults.object(forKey: backupKey) != nil
        let backupBytes = defaults.data(forKey: backupKey)
        guard let primary = defaults.object(forKey: storeKey) else {
            let evidence = proof == .absent && !backupExists
                ? historicalRecoveryEvidence(storeKey: storeKey, bytes: nil, proof: proof, clearTicket: clearTicket)
                : nil
            guard BearyLocalClearDurableState.acceptsLocalMutation(clearTicket),
                  defaults.object(forKey: storeKey) == nil, recoveryProof(forKey: storeKey) == proof,
                  (defaults.object(forKey: backupKey) != nil) == backupExists,
                  defaults.data(forKey: backupKey) == backupBytes else { return .result(unavailable) }
            return .result(DetailCommentRead(records: [],
                isComplete: proof == .absent && !backupExists
                    && evidence?.hasQuarantine == false && evidence?.isCurrent(forKey: storeKey) == true))
        }
        guard let bytes = primary as? Data else { return .damaged }
        let verdict = detailSourceVerdict(bytes)
        guard verdict.supported, let sourceFingerprint = verdict.fingerprint else { return .result(unavailable) }
        // Use the existing exact-byte decode cache, without waiting for a
        // remote merge/encode lock or calling the mutating read on a normal hit.
        cacheLock.lock()
        let cached = cachedSetData == bytes ? cachedSet : nil
        cacheLock.unlock()
        let assets: BearyProfileAssetsSet
        if let cached {
            assets = cached
        } else {
            guard let decoded = try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: bytes) else {
                return .damaged
            }
            assets = decoded
            cacheDecodedPrimary(decoded, data: bytes, storeKey: storeKey)
        }
        let evidence: RecoveryEvidence?
        let isComplete: Bool
        switch proof {
        case .confirmed(let source, let quarantine):
            evidence = source == sourceFingerprint && backupBytes == bytes
                ? historicalRecoveryEvidence(storeKey: storeKey, bytes: bytes, proof: proof, clearTicket: clearTicket)
                : nil
            isComplete = source == sourceFingerprint && backupBytes == bytes
                && evidence?.fingerprint == quarantine
        case .absent:
            evidence = !backupExists || backupBytes == bytes
                ? historicalRecoveryEvidence(storeKey: storeKey, bytes: bytes, proof: proof, clearTicket: clearTicket)
                : nil
            isComplete = (!backupExists || backupBytes == bytes) && evidence?.hasQuarantine == false
        case .pending, .unknown:
            evidence = nil
            isComplete = false
        }
        let records = liveForMCP ? assets.liveComments(entryId: entryId) : assets.displayableComments(entryId: entryId)
        guard BearyLocalClearDurableState.acceptsLocalMutation(clearTicket),
              defaults.data(forKey: storeKey) == bytes, recoveryProof(forKey: storeKey) == proof,
              (defaults.object(forKey: backupKey) != nil) == backupExists,
              defaults.data(forKey: backupKey) == backupBytes else { return .result(unavailable) }
        return .result(DetailCommentRead(records: records,
            isComplete: isComplete && evidence?.isCurrent(forKey: storeKey) == true))
    }

    static func detailCommentRead(entryId: String, accountId: Int) -> DetailCommentRead {
        let unavailable = DetailCommentRead(records: [], isComplete: false)
        guard !entryId.isEmpty, let ticket = BearyLocalClearDurableState.captureLocalMutation() else {
            return unavailable
        }
        switch readDetailPrimary(entryId: entryId, accountId: accountId, clearTicket: ticket) {
        case .result(let result): return result
        case .damaged: break
        }
        // Preserve the existing recovery policy for a damaged primary; never
        // wait on the main thread or auto-recover an absent primary. The
        // existing clear worker drains admitted recovery before deletion.
        let attempted = BearyLocalClearDurableState.withLocalMutation(ticket) { () -> Bool in
            guard mutationLock.try() else { return false }
            defer { mutationLock.unlock() }
            _ = setStrictUnderMutationLock(accountId: accountId, recoveryTicket: ticket)
            return true
        } ?? false
        guard attempted else { return unavailable }
        if case .result(let result) = readDetailPrimary(entryId: entryId, accountId: accountId, clearTicket: ticket) {
            return result
        }
        return unavailable
    }

    /// Read-only numeric card snapshot using the same byte-keyed cache as
    /// normal display reads. Never heal/overwrite an uncertain store in a
    /// footer render; no positive count for missing/corrupt/newer data.
    /// Same fail-closed recovery-evidence rule as C4's tombstone exposure
    /// read. Display self-healing may have restored an old last-good while
    /// the quarantined primary held a later deletion. Exact primary bytes
    /// alone are insufficient authority. Never heal or alter the evidence.
    private static func strictCardCountSource(accountId: Int) -> Data? {
        // UI proof checks must not wait for a storage mutation.
        guard mutationLock.try() else { return nil }
        defer { mutationLock.unlock() }
        let storeKey = key(accountId: accountId)
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)
        let values = UserDefaults.standard.dictionaryRepresentation()
        guard !values.keys.contains(where: {
            $0.hasPrefix(storeKey + ".corrupt-") || $0.hasPrefix(backupKey + ".corrupt-")
        }) else { return nil }
        guard let data = values[storeKey] as? Data,
              !BearyStoreSchema.isNewerThanSupported(data) else { return nil }
        if let rawBackup = values[backupKey] {
            guard let backup = rawBackup as? Data, backup == data else { return nil }
        }
        return data
    }

    /// Encapsulated exact source proof: raw bytes never reach card
    /// renderers, only a one-time comparison to the current store value.
    struct CardCountSnapshot {
        fileprivate let sourceData: Data
        let accountId: Int
        let counts: [String: Int]

        func isCurrent() -> Bool {
            BearyProfileAssetsStore.strictCardCountSource(accountId: accountId) == sourceData
        }
    }

    static func readOnlyCardCounts(accountId: Int, visibleEntryIDs: Set<String>) -> CardCountSnapshot? {
        guard !visibleEntryIDs.isEmpty else { return nil }
        guard let data = strictCardCountSource(accountId: accountId) else { return nil }
        cacheLock.lock()
        if cachedSetData == data, let cached = cachedSet {
            cacheLock.unlock()
            return CardCountSnapshot(sourceData: data, accountId: accountId,
                counts: cached.liveCommentCounts(visibleEntryIDs: visibleEntryIDs))
        }
        cacheLock.unlock()
        guard let decoded = try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: data) else { return nil }
        cacheDecodedPrimary(decoded, data: data, storeKey: key(accountId: accountId))
        return CardCountSnapshot(sourceData: data, accountId: accountId,
            counts: decoded.liveCommentCounts(visibleEntryIDs: visibleEntryIDs))
    }

    static func readOnlyLiveCommentCounts(accountId: Int, visibleEntryIDs: Set<String>) -> [String: Int] {
        readOnlyCardCounts(accountId: accountId, visibleEntryIDs: visibleEntryIDs)?.counts ?? [:]
    }

    /// 某篇活评论条数（时间线卡片只露条数用）：不排序、只计数，
    /// 集已解码缓存，逐行调用不重解码。
    static func liveCommentCount(entryId: String, accountId: Int) -> Int {
        guard !entryId.isEmpty else { return 0 }
        return set(accountId: accountId).liveCommentCounts(visibleEntryIDs: [entryId])[entryId] ?? 0
    }

    /// 新增评论：带图时调用方须先经 storeAssetData 落盘校验字节
    /// （先落盘、后建记录，记录指向的字节本机恒在）。正文与图
    /// 至少其一、正文不超上限，否则回 nil 不建记录。uuid 缺省
    /// 现生成；迁移旧评论时传确定性 uuid（见 legacyCommentUUID）。
    /// 同 uuid 已有记录（活／墓碑）时不重复建、回已有记录——
    /// 迁移重试与双设备同迁同一条旧评论靠它收敛不重复。
    @discardableResult
    static func addComment(
        entryId: String, content: String, imageHash: String?,
        accountId: Int, uuid: String? = nil, createdAtMs: Int64? = nil,
        anchor: BearyAnnotationAnchor? = nil
    ) -> BearyCommentSyncRecord? {
        guard !entryId.isEmpty,
              content.count <= commentMaxContentCount,
              !content.isEmpty || imageHash != nil else { return nil }
        guard let readTicket = BearyLocalClearDurableState.captureLocalMutation() else { return nil }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard BearyLocalClearDurableState.acceptsLocalMutation(readTicket) else { return nil }
        guard var current = setStrictUnderMutationLock(accountId: accountId, recoveryTicket: readTicket) else { return nil }
        let recordUUID = uuid ?? UUID().uuidString
        if let existing = current.comments.first(where: { $0.uuid == recordUUID }) {
            guard BearyLocalClearDurableState.acceptsLocalMutation(readTicket) else { return nil }
            return existing
        }
        let record = BearyCommentSyncRecord(
            uuid: recordUUID, entryId: entryId, content: content,
            imageHash: imageHash,
            createdAt: createdAtMs ?? Int64(Date.nowMs),
            deleted: false, anchor: anchor)
        current.comments.append(record)
        current.comments.sort { $0.uuid < $1.uuid }
        guard save(current, accountId: accountId, readTicket: readTicket) else { return nil }
        postChanged()
        return record
    }

    /// A UI send owns its original UUID, content and clear ticket until a
    /// primary + last-good readback confirms the exact row. An ambiguous
    /// write can be retried with the same identity without duplicating it.
    static func commitConfirmedUIComment(
        _ expected: BearyCommentSyncRecord, accountId: Int,
        clearTicket: BearyLocalClearDurableState.LocalMutationTicket,
        isAuthorized: () -> Bool
    ) -> BearyCommentSyncRecord? {
        BearyLocalClearDurableState.withLocalMutation(clearTicket) { () -> BearyCommentSyncRecord? in
            mutationLock.lock()
            defer { mutationLock.unlock() }
            let storeKey = key(accountId: accountId)
            let defaults = UserDefaults.standard
            let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)
            // Missing primary with recovery evidence is not a fresh store.
            // A present corrupt primary can still take the original strict,
            // quarantined last-good recovery path under this exact ticket.
            guard isAuthorized(),
                  defaults.object(forKey: storeKey) != nil
                    || !BearyAuxStoreGuard.hasExportRecoveryEvidence(forKey: storeKey),
                  defaults.data(forKey: storeKey).map({ !BearyStoreSchema.isNewerThanSupported($0) }) ?? true,
                  defaults.data(forKey: backupKey).map({ !BearyStoreSchema.isNewerThanSupported($0) }) ?? true,
                  let current = setStrictUnderMutationLock(accountId: accountId, recoveryTicket: clearTicket),
                  completeExportSet(accountId: accountId) == current,
                  isAuthorized() else { return nil }
            return applyConfirmedUIComment(expected, current: current, isAuthorized: isAuthorized,
                write: { proposed in
                    guard save(proposed, accountId: accountId, readTicket: clearTicket,
                               mayCommit: isAuthorized) else { return false }
                    postChanged()
                    return true
                }, confirms: { confirmsCommentMutationSave($0, accountId: accountId) },
                canRepairReplica: { exact in
                    guard isAuthorized(), let primary = defaults.data(forKey: storeKey),
                          !BearyStoreSchema.isNewerThanSupported(primary),
                          let primarySet = try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: primary),
                          primarySet == exact else { return false }
                    // Only a genuinely absent replica or the exact previous
                    // table is safe to repair. Never override unknown data
                    // or a tombstone with an old retry.
                    if defaults.object(forKey: backupKey) == nil {
                        return !BearyAuxStoreGuard.hasExportRecoveryEvidence(forKey: storeKey)
                    }
                    guard let backup = defaults.data(forKey: backupKey),
                          !BearyStoreSchema.isNewerThanSupported(backup),
                          let prior = try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: backup) else { return false }
                    return prior == exact || isExactUICommentPredecessor(prior, of: exact, added: expected)
                })
        } ?? nil
    }

    static func isExactUICommentPredecessor(_ prior: BearyProfileAssetsSet,
                                           of current: BearyProfileAssetsSet,
                                           added: BearyCommentSyncRecord) -> Bool {
        guard !added.deleted, prior.avatar == current.avatar,
              current.comments.filter({ $0.uuid == added.uuid }) == [added],
              !prior.comments.contains(where: { $0.uuid == added.uuid }) else { return false }
        return prior.comments.sorted { $0.uuid < $1.uuid }
            == current.comments.filter { $0.uuid != added.uuid }.sorted { $0.uuid < $1.uuid }
    }

    static func applyConfirmedUIComment(
        _ expected: BearyCommentSyncRecord, current: BearyProfileAssetsSet,
        isAuthorized: () -> Bool, write: (BearyProfileAssetsSet) -> Bool,
        confirms: (BearyProfileAssetsSet) -> Bool,
        canRepairReplica: (BearyProfileAssetsSet) -> Bool = { _ in false }
    ) -> BearyCommentSyncRecord? {
        guard !expected.deleted, !expected.entryId.isEmpty,
              expected.content.count <= commentMaxContentCount,
              !expected.content.isEmpty || expected.imageHash != nil,
              isAuthorized() else { return nil }
        let matches = current.comments.filter { $0.uuid == expected.uuid }
        guard matches.count <= 1 else { return nil }
        if let existing = matches.first {
            guard existing == expected, isAuthorized() else { return nil }
            if confirms(current) { return isAuthorized() ? existing : nil }
            guard canRepairReplica(current), isAuthorized(), write(current),
                  confirms(current), isAuthorized() else { return nil }
            return existing
        }
        var proposed = current
        proposed.comments.append(expected)
        proposed.comments.sort { $0.uuid < $1.uuid }
        guard isAuthorized(), write(proposed), confirms(proposed) else { return nil }
        return expected
    }

    /// 删除评论：写墓碑本地立即生效，正文与图哈希剥离、字节不删
    /// （引用保留延迟回收）。本机无此记录时也写墓碑（entryId 由
    /// 调用方给），防对端旧正文同步回来复活。
    static func removeComment(uuid: String, entryId: String, accountId: Int, createdAtMs: Int64 = 0) {
        guard let readTicket = BearyLocalClearDurableState.captureLocalMutation() else { return }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard BearyLocalClearDurableState.acceptsLocalMutation(readTicket) else { return }
        // 删评论墓碑是系统记录：隔离完成后以恢复/真空集继续
        // 写墓碑，不让删除意图丢失致远端复活；隔离失败时
        // save 写前守卫仍中止，不整表覆盖坏值。
        var current = setStrictUnderMutationLock(accountId: accountId, recoveryTicket: readTicket) ?? .empty
        if let index = current.comments.firstIndex(where: { $0.uuid == uuid }) {
            guard !current.comments[index].deleted else { return }
            current.comments[index].deleted = true
            current.comments[index].content = ""
            current.comments[index].imageHash = nil
            current.comments[index].anchor = nil
        } else {
            current.comments.append(BearyCommentSyncRecord(
                uuid: uuid, entryId: entryId, content: "", imageHash: nil,
                createdAt: createdAtMs, deleted: true))
            current.comments.sort { $0.uuid < $1.uuid }
        }
        save(current, accountId: accountId, readTicket: readTicket)
        postChanged()
    }

    enum MCPCommentAction { case add, delete }
    enum MCPCommentReceipt: Equatable {
        case changed(BearyCommentSyncRecord)
        case unchanged(BearyCommentSyncRecord)
        case conflict
    }

    /// Use the same primary, lock, stripped tombstone and readback as a
    /// confirmed UI deletion. An MCP command never registers an undo token.
    static func commitMCPComment(
        _ action: MCPCommentAction, expected: BearyCommentSyncRecord, accountId: Int,
        clearTicket: BearyLocalClearDurableState.LocalMutationTicket,
        isAuthorized: () -> Bool
    ) -> MCPCommentReceipt? {
        BearyLocalClearDurableState.withLocalMutation(clearTicket) { () -> MCPCommentReceipt? in
            mutationLock.lock()
            defer { mutationLock.unlock() }
            guard isAuthorized(), let current = completeExportSet(accountId: accountId) else { return nil }
            return applyMCPComment(action, expected: expected, current: current,
                isAuthorized: isAuthorized, write: { proposed in
                    guard save(proposed, accountId: accountId, readTicket: clearTicket,
                               mayCommit: isAuthorized) else { return false }
                    postChanged()
                    return true
                }, confirms: { confirmsCommentMutationSave($0, accountId: accountId) })
        } ?? nil
    }

    /// Called synchronously under mutationLock. A nil outcome leaves the
    /// command retryable. Only a verified change can survive loss of access.
    static func applyMCPComment(
        _ action: MCPCommentAction, expected: BearyCommentSyncRecord, current: BearyProfileAssetsSet,
        isAuthorized: () -> Bool, write: (BearyProfileAssetsSet) -> Bool,
        confirms: (BearyProfileAssetsSet) -> Bool
    ) -> MCPCommentReceipt? {
        guard expected.uuid.hasPrefix("mcp-"), !expected.entryId.isEmpty else { return .conflict }
        let matches = current.comments.indices.filter { current.comments[$0].uuid == expected.uuid }
        guard matches.count <= 1 else { return .conflict }
        var proposed = current
        let record: BearyCommentSyncRecord
        switch action {
        case .add:
            guard !expected.deleted, expected.imageHash == nil, expected.anchor == nil,
                  !expected.content.isEmpty, expected.content.count <= commentMaxContentCount else { return .conflict }
            if let index = matches.first {
                let existing = current.comments[index]
                // A retry derives the same UUID, but its proposed timestamp is new.
                var retry = expected
                retry.createdAt = existing.createdAt
                guard existing == retry else { return .conflict }
                guard confirms(current), isAuthorized() else { return nil }
                return .unchanged(existing)
            }
            record = expected
            proposed.comments.append(record)
            proposed.comments.sort { $0.uuid < $1.uuid }
        case .delete:
            guard let index = matches.first else { return .conflict }
            let original = current.comments[index]
            record = confirmedCommentTombstone(expected)
            if original.deleted {
                guard original == record else { return .conflict }
                guard confirms(current), isAuthorized() else { return nil }
                return .unchanged(original)
            }
            guard original == expected else { return .conflict }
            proposed.comments[index] = record
        }
        guard isAuthorized(), write(proposed), confirms(proposed) else { return nil }
        return .changed(record)
    }

    /// Receipt for a confirmed local deletion. The original admission
    /// ticket is retained for undo; neither a cleared table nor a later
    /// deletion of the same UUID authorizes an old toast.
    struct ConfirmedCommentDeletion {
        let original: BearyCommentSyncRecord
        fileprivate let token: UUID
        fileprivate let clearTicket: BearyLocalClearDurableState.LocalMutationTicket
    }

    /// A confirmed UI deletion must still identify exactly the record that
    /// was selected. Admitting the finite mutation under the original
    /// clear ticket lets local clear drain it before deleting destinations.
    static func removeConfirmedComment(
        _ expected: BearyCommentSyncRecord, accountId: Int,
        clearTicket: BearyLocalClearDurableState.LocalMutationTicket,
        isAuthorized: () -> Bool
    ) -> ConfirmedCommentDeletion? {
        guard !expected.deleted, !expected.entryId.isEmpty else { return nil }
        return BearyLocalClearDurableState.withLocalMutation(clearTicket) { () -> ConfirmedCommentDeletion? in
            mutationLock.lock()
            defer { mutationLock.unlock() }
            guard isAuthorized(), var current = completeExportSet(accountId: accountId) else { return nil }
            let matches = current.comments.indices.filter { current.comments[$0].uuid == expected.uuid }
            guard matches.count == 1, let index = matches.first,
                  current.comments[index].entryId == expected.entryId,
                  current.displayableComments(entryId: expected.entryId).first(where: {
                      $0.uuid == expected.uuid
                  }) == expected else { return nil }
            // Keep the original raw record for undo, not its normalized UI copy.
            let original = current.comments[index]
            let tombstone = confirmedCommentTombstone(original)
            current.comments[index] = tombstone
            guard isAuthorized(), save(current, accountId: accountId, readTicket: clearTicket) else { return nil }
            postChanged()
            guard confirmsCommentMutationSave(current, accountId: accountId) else { return nil }
            let token = UUID()
            if activeCommentDeletions.count >= 64,
               let oldest = activeCommentDeletions.min(by: { $0.value.order < $1.value.order }) {
                activeCommentDeletions.removeValue(forKey: oldest.key)
            }
            commentDeletionOrder &+= 1
            activeCommentDeletions[original.uuid] = ActiveCommentDeletion(
                token: token, tombstone: tombstone, order: commentDeletionOrder)
            return ConfirmedCommentDeletion(original: original, token: token, clearTicket: clearTicket)
        } ?? nil
    }

    /// The UI success/undo receipt follows actual primary and last-good
    /// readback, not merely the write attempt. Caller holds mutationLock.
    private static func confirmsCommentMutationSave(_ expected: BearyProfileAssetsSet,
                                                     accountId: Int) -> Bool {
        let storeKey = key(accountId: accountId)
        let defaults = UserDefaults.standard
        return matchesCommentSave(expected, primary: defaults.data(forKey: storeKey),
            lastGood: defaults.data(forKey: BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)))
    }

    static func matchesCommentSave(_ expected: BearyProfileAssetsSet, primary: Data?, lastGood: Data?) -> Bool {
        guard let bytes = primary, bytes == lastGood,
              !BearyStoreSchema.isNewerThanSupported(bytes),
              let decoded = try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: bytes)
        else { return false }
        return decoded == expected
    }

    private static func confirmedCommentTombstone(_ record: BearyCommentSyncRecord) -> BearyCommentSyncRecord {
        var tombstone = record
        tombstone.deleted = true
        tombstone.content = ""
        tombstone.imageHash = nil
        tombstone.anchor = nil
        return tombstone
    }

    /// Undo only the active receipt and its exact present tombstone.
    @discardableResult
    static func restoreConfirmedComment(_ receipt: ConfirmedCommentDeletion, accountId: Int,
                                        isAuthorized: () -> Bool) -> Bool {
        let original = receipt.original
        return BearyLocalClearDurableState.withLocalMutation(receipt.clearTicket) { () -> Bool in
            mutationLock.lock()
            defer { mutationLock.unlock() }
            guard isAuthorized(),
                  activeCommentDeletions[original.uuid]?.token == receipt.token,
                  var current = completeExportSet(accountId: accountId) else { return false }
            let matches = current.comments.indices.filter { current.comments[$0].uuid == original.uuid }
            guard matches.count == 1, let index = matches.first,
                  current.comments[index] == confirmedCommentTombstone(original) else { return false }
            current.comments[index] = original
            guard isAuthorized(), save(current, accountId: accountId, readTicket: receipt.clearTicket) else { return false }
            postChanged()
            guard confirmsCommentMutationSave(current, accountId: accountId) else { return false }
            activeCommentDeletions.removeValue(forKey: original.uuid)
            return true
        } ?? false
    }

    /// 撤销删除（窗口内）：把 UI 持有的原记录写回活态。墓碑若已
    /// 同步到对端，对端墓碑在下轮合并恒胜、评论仍会删掉——调用方
    /// 因此延迟踢同步腿到撤销窗口之后（见详情页评论区），窗口内
    /// 撤销在墓碑外发前完成即真正撤销。
    static func restoreComment(_ record: BearyCommentSyncRecord, accountId: Int) {
        guard !record.deleted else { return }
        guard let readTicket = BearyLocalClearDurableState.captureLocalMutation() else { return }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard BearyLocalClearDurableState.acceptsLocalMutation(readTicket) else { return }
        var current = setStrictUnderMutationLock(accountId: accountId, recoveryTicket: readTicket) ?? .empty
        if let index = current.comments.firstIndex(where: { $0.uuid == record.uuid }) {
            guard current.comments[index].deleted else { return }
            current.comments[index] = record
        } else {
            current.comments.append(record)
            current.comments.sort { $0.uuid < $1.uuid }
        }
        save(current, accountId: accountId, readTicket: readTicket)
        postChanged()
    }

    /// 游客评论并入账号桶：与头像「账号空才并」不同，评论
    /// 按 uuid 并集恒并（游客篇登录并入后 id 不变，评论随篇走；
    /// 账号已有评论不挡游客评论，墓碑在并集中恒胜不复活）。
    /// 示例篇评论不并。游客桶原件保留（退出后游客态仍在，
    /// 再登录并集去重）。
    @discardableResult
    static func adoptGuestCommentsIfNeeded(accountId: Int) -> Bool {
        // A strict read can repair storage. Never read or merge a bucket into itself.
        guard key(accountId: -1) != key(accountId: accountId) else { return false }
        guard let readTicket = BearyLocalClearDurableState.captureLocalMutation() else { return false }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard BearyLocalClearDurableState.acceptsLocalMutation(readTicket) else { return false }
        guard accountId != -1 else { return false }
        guard let guest = setStrictUnderMutationLock(accountId: -1, recoveryTicket: readTicket) else { return false }
        let guestComments = guest.comments.filter { !Entry.sampleEntryIds.contains($0.entryId) }
        guard !guestComments.isEmpty else { return false }
        guard let account = setStrictUnderMutationLock(accountId: accountId, recoveryTicket: readTicket) else { return false }
        var guestSet = BearyProfileAssetsSet.empty
        guestSet.comments = guestComments
        let merged = BearyProfileAssetsSet.merge(local: account, remote: guestSet)
        guard merged != account else { return false }
        guard save(merged, accountId: accountId, readTicket: readTicket) else { return false }
        postChanged()
        return true
    }

    /// 单桶迁移：存量账号 profile-assets 整集（头像/评论）并入单桶，
    /// 源键不删。示例篇评论不并。
    @discardableResult
    static func mergeLegacySet(from sourceAccountId: Int) -> Bool {
        if sourceAccountId == -1 { return true }
        guard let readTicket = BearyLocalClearDurableState.captureLocalMutation() else { return false }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard BearyLocalClearDurableState.acceptsLocalMutation(readTicket) else { return false }
        guard let data = UserDefaults.standard.data(forKey: "beary.v2.profileAssets.\(sourceAccountId)") else { return true }
        guard var source = try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: data) else { return false }
        source.comments.removeAll { Entry.sampleEntryIds.contains($0.entryId) }
        guard let local = setStrictUnderMutationLock(accountId: -1, recoveryTicket: readTicket) else { return false }
        let merged = BearyProfileAssetsSet.merge(local: local, remote: source)
        if merged != local {
            guard save(merged, accountId: -1, readTicket: readTicket) else { return false }
            postChanged()
        }
        return true
    }

    /// 外发同步集：本地全集滤掉只留本机篇的评论（排除集走
    /// BearyEntrySync.syncExcludedEntryIds 共享口径：活篇＋
    /// 回收站＋purge 集——只留本机篇进回收站后评论同样不出
    /// 本机，本地仍可写可读）。本地找不到的篇（尚未同步到
    /// 本机）照发，对端存下、详情打开即显；排除集算不出
    /// fail-closed：本轮评论一条不发（头像照走），不拿猜测
    /// 的过滤结果外泄。示例篇
    /// 评论恒不发。暗格篇评论照常同步（暗格日记本身默认随
    /// iCloud／LAN／WebDAV 同步，收藏记录同口径；只留本机是
    /// 独立开关，打开才滤）。调用方须在同步／后台队列
    /// （排除集同步读盘）。
    static func syncSet(accountId: Int) -> BearyProfileAssetsSet {
        // 本地集损坏且无 last-good 可恢复时本轮只发空集：评论
        // 按 uuid 并集、空集不删远端，空头像记录 LWW 恒输，
        // 不会把损坏推成远端清空；原值已隔离并提示。
        guard var result = setStrict(accountId: accountId) else { return .empty }
        result.avatar = .empty
        result.comments.removeAll { Entry.sampleEntryIds.contains($0.entryId) }
        guard !result.comments.isEmpty else { return result }
        guard let proof = BearyEntrySync.diaryAdmission(accountId: accountId) else {
            result.comments = []
            return result
        }
        result.comments.removeAll { !proof.permits(.comment, $0.entryId) }
        return result
    }

    /// 纯过滤口（测试与调用方共用）：从集合里滤掉给定篇的评论。
    static func filteringComments(
        _ set: BearyProfileAssetsSet, excludingEntryIds excluded: Set<String>
    ) -> BearyProfileAssetsSet {
        var result = set
        result.comments.removeAll { excluded.contains($0.entryId) }
        return result
    }

    // MARK: 旧服务端评论迁移映射

    private static func commentMigrationMappingKey(accountId: Int) -> String {
        "beary.v2.profileAssets.migratedComments.\(accountId)"
    }

    private static func commentMigratedEntriesKey(accountId: Int) -> String {
        "beary.v2.profileAssets.commentMigratedEntries.\(accountId)"
    }

    /// 旧服务端评论的确定性本地 uuid：同一账号在多台设备迁同一条
    /// 旧评论得到同一 uuid，并集去重不产生双份；一台已删（墓碑）
    /// 另一台后迁，墓碑恒胜不复活。哈希化避免把账号 id 明文写进
    /// 同步载荷。
    static func legacyCommentUUID(accountId: Int, serverNoteId: Int) -> String {
        let digest = BearyCrypto.sha256Hex(Data("beary-legacy-note:\(accountId):\(serverNoteId)".utf8))
        return "legacy-" + String(digest.prefix(32))
    }

    /// 服务端 note id（字符串）-> 本地 uuid 映射。防重复迁移与
    /// 详情页旧数据 fallback 去重都靠它（已映射的不再显示旧行）。
    /// 迁移映射展示读：损坏且无 last-good 可恢复时回空表
    /// （原值已隔离保留）；写路径走 strict，损坏中止写入，
    /// 不拿空表覆盖——映射丢了会重复迁移出双份评论。
    static func commentMigrationMapping(accountId: Int) -> [String: String] {
        commentMigrationMappingStrict(accountId: accountId) ?? [:]
    }

    private static func commentMigrationMappingStrict(accountId: Int) -> [String: String]? {
        let storeKey = commentMigrationMappingKey(accountId: accountId)
        guard let data = UserDefaults.standard.data(forKey: storeKey) else {
            if UserDefaults.standard.object(forKey: storeKey) != nil {
                BearyAuxStoreGuard.quarantineDefaultsValue(forKey: storeKey)
                guard BearyAuxStoreGuard.restoreDefaultsLastGood(forKey: storeKey, validate: {
                    (try? JSONDecoder().decode([String: String].self, from: $0)) != nil
                }), let healedData = UserDefaults.standard.data(forKey: storeKey),
                   let healed = try? JSONDecoder().decode([String: String].self, from: healedData)
                else { return nil }
                return healed
            }
            return [:]
        }
        if let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            return decoded
        }
        BearyAuxStoreGuard.quarantineDefaultsValue(forKey: storeKey)
        guard BearyAuxStoreGuard.restoreDefaultsLastGood(forKey: storeKey, validate: {
            (try? JSONDecoder().decode([String: String].self, from: $0)) != nil
        }), let healedData = UserDefaults.standard.data(forKey: storeKey),
           let healed = try? JSONDecoder().decode([String: String].self, from: healedData)
        else { return nil }
        return healed
    }

    static func recordCommentMigration(serverNoteId: Int, uuid: String, accountId: Int) {
        guard var mapping = commentMigrationMappingStrict(accountId: accountId) else { return }
        mapping[String(serverNoteId)] = uuid
        let storeKey = commentMigrationMappingKey(accountId: accountId)
        guard BearyAuxStoreGuard.mayOverwriteDefaultsValue(forKey: storeKey, validate: {
            (try? JSONDecoder().decode([String: String].self, from: $0)) != nil
        }), let data = try? JSONEncoder().encode(mapping) else { return }
        UserDefaults.standard.set(data, forKey: storeKey)
        BearyAuxStoreGuard.saveDefaultsLastGood(data, forKey: storeKey)
    }

    /// 待迁移的服务端 note id：未映射的、去重保序。
    static func commentMigrationPlan(serverNoteIds: [Int], mapping: [String: String]) -> [Int] {
        var seen = Set<Int>()
        return serverNoteIds.filter { id in
            mapping[String(id)] == nil && seen.insert(id).inserted
        }
    }

    /// 已整篇迁完的 entry id 集：整篇拉取成功且每条都落本地后
    /// 才记，踢同步扫时跳过；单条失败不记、下轮重试（映射防重复）。
    /// 已迁移篇集展示读：损坏且无 last-good 可恢复时回空集
    /// （原值已隔离保留）；写路径走 strict，损坏中止写入。
    static func commentMigratedEntryIds(accountId: Int) -> Set<String> {
        commentMigratedEntryIdsStrict(accountId: accountId) ?? []
    }

    private static func commentMigratedEntryIdsStrict(accountId: Int) -> Set<String>? {
        let storeKey = commentMigratedEntriesKey(accountId: accountId)
        guard let data = UserDefaults.standard.data(forKey: storeKey) else {
            if UserDefaults.standard.object(forKey: storeKey) != nil {
                BearyAuxStoreGuard.quarantineDefaultsValue(forKey: storeKey)
                guard BearyAuxStoreGuard.restoreDefaultsLastGood(forKey: storeKey, validate: {
                    (try? JSONDecoder().decode([String].self, from: $0)) != nil
                }), let healedData = UserDefaults.standard.data(forKey: storeKey),
                   let healed = try? JSONDecoder().decode([String].self, from: healedData)
                else { return nil }
                return Set(healed)
            }
            return []
        }
        if let decoded = try? JSONDecoder().decode([String].self, from: data) {
            return Set(decoded)
        }
        BearyAuxStoreGuard.quarantineDefaultsValue(forKey: storeKey)
        guard BearyAuxStoreGuard.restoreDefaultsLastGood(forKey: storeKey, validate: {
            (try? JSONDecoder().decode([String].self, from: $0)) != nil
        }), let healedData = UserDefaults.standard.data(forKey: storeKey),
           let healed = try? JSONDecoder().decode([String].self, from: healedData)
        else { return nil }
        return Set(healed)
    }

    static func markCommentEntryMigrated(entryId: String, accountId: Int) {
        guard var ids = commentMigratedEntryIdsStrict(accountId: accountId) else { return }
        guard ids.insert(entryId).inserted else { return }
        let storeKey = commentMigratedEntriesKey(accountId: accountId)
        guard BearyAuxStoreGuard.mayOverwriteDefaultsValue(forKey: storeKey, validate: {
            (try? JSONDecoder().decode([String].self, from: $0)) != nil
        }), let data = try? JSONEncoder().encode(Array(ids).sorted()) else { return }
        UserDefaults.standard.set(data, forKey: storeKey)
        BearyAuxStoreGuard.saveDefaultsLastGood(data, forKey: storeKey)
    }

    // MARK: 字节（持久目录＋媒体缓存镜像）

    /// 小资产持久目录：Application Support/profile-assets。
    /// Caches 里的媒体缓存可被系统清，这里是唯一副本的家。
    static func persistentDirectory() -> URL {
        let base = BearyPaths.appSupport
            ?? BearyPaths.temporary
        let dir = base.appendingPathComponent("profile-assets", isDirectory: true)
        try? FileManager.ensureDirectory(at: dir)
        return dir
    }

    /// 哈希对应的持久文件（存在才回；只认 64 位十六进制哈希，
    /// 防路径穿越——哈希来自对端记录，不可信）。
    static func persistentFileURL(forHash hash: String) -> URL? {
        guard BearyCloudKitSync.isContentHash(hash) else { return nil }
        let url = persistentDirectory().appendingPathComponent(hash)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 字节落盘：算哈希 → 写持久目录 → 回读校验哈希 → 镜像一份进
    /// SHA-256 媒体缓存（图片加载器按哈希伪 URL 直读）。任一步失败
    /// 回 nil，调用方不建记录（先落盘校验、再建记录）。
    @discardableResult
    static func storeAssetData(_ data: Data,
                               clearTicket: BearyLocalClearDurableState.LocalMutationTicket? = BearyLocalClearDurableState.captureLocalMutation()) -> String? {
        guard !data.isEmpty else { return nil }
        return BearyLocalClearDurableState.withLocalMutation(clearTicket) {
            storeAdmittedAssetData(data, clearTicket: clearTicket)
        } ?? nil
    }

    private static func storeAdmittedAssetData(_ data: Data,
                                                clearTicket: BearyLocalClearDurableState.LocalMutationTicket?) -> String? {
        let hash = BearyCrypto.sha256Hex(data)
        let url = persistentDirectory().appendingPathComponent(hash)
        // 已有同名文件但内容对不上（崩溃半文件／损坏）时原子重写
        // 修复，不让坏文件永久毒化内容寻址存储；对得上才跳过。
        let existingOK = (try? Data(contentsOf: url))
            .map { BearyCrypto.sha256Hex($0) == hash } ?? false
        if !existingOK {
            do {
                try data.writeAtomically(to: url)
            } catch {
                return nil
            }
        }
        guard let readBack = try? Data(contentsOf: url),
              BearyCrypto.sha256Hex(readBack) == hash else {
            return nil
        }
        _ = BearyCloudKitSync.cacheMediaData(data, editorClearTicket: clearTicket)
        guard BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else { return nil }
        return hash
    }

    /// 收到的字节按期望哈希落盘：哈希对不上即丢弃（对端字节损坏／
    /// 串话时不污染本机），对上才走 storeAssetData。
    @discardableResult
    static func storeAssetData(_ data: Data, expectedHash: String,
                               clearTicket: BearyLocalClearDurableState.LocalMutationTicket? = BearyLocalClearDurableState.captureLocalMutation()) -> Bool {
        guard BearyCrypto.sha256Hex(data) == expectedHash else { return false }
        return storeAssetData(data, clearTicket: clearTicket) == expectedHash
    }

    /// 本机字节：持久目录优先；只有媒体缓存里有（旧路径落的）时
    /// 提升一份进持久目录再回（缓存被清后仍在）。
    static func assetData(forHash hash: String) -> Data? {
        guard let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return nil }
        if let url = persistentFileURL(forHash: hash),
           let data = try? Data(contentsOf: url) {
            return BearyLocalClearDurableState.acceptsLocalMutation(ticket) ? data : nil
        }
        // The read may span a clear. Never reacquire a ticket to promote an old
        // byte buffer, even if a subsequent new local operation is permitted.
        if let cached = BearyCloudKitSync.localMediaData(forKey: hash),
           BearyLocalClearDurableState.acceptsLocalMutation(ticket) {
            _ = storeAssetData(cached, expectedHash: hash, clearTicket: ticket)
            return BearyLocalClearDurableState.acceptsLocalMutation(ticket) ? cached : nil
        }
        return nil
    }

    /// Only the explicit, drained, already confirmed local clear uses this.
    /// Remove exact regular-file slots, never a directory, alias or unknown
    /// filename. The paths are made by the existing local storage helpers.
    private static func removeExplicitProfileCopy(at url: URL) -> Bool {
        guard BearyLocalClearDurableState.explicitClearDrained,
              BearyEditorPreparedFile.safeRestorePath(url),
              let prior = BearyEditorPreparedFile.stamp(url) else { return false }
        if prior == .absent { return true }
        guard case .present(_, _, let mode, _, _, _, _, _) = prior,
              mode & UInt16(S_IFMT) == UInt16(S_IFREG) else { return false }
        return Darwin.unlink(url.path) == 0 && BearyEditorPreparedFile.stamp(url) == .absent
    }

    /// Only dedicated profile copies and the disposable image cache belong
    /// to this newly confirmed scope. Shared legacy media/rescue roots may
    /// contain another diary's only original and are not enumerated here.
    static func clearExplicitProfileMedia(evictImages: () -> Int) -> Int {
        guard BearyLocalClearDurableState.explicitClearDrained,
              let support = BearyPaths.appSupport else { return 1 }
        let roots = Set([support, BearyPaths.temporary]).map {
            $0.appendingPathComponent("profile-assets", isDirectory: true)
        }
        var copies = [URL]()
        for root in roots {
            guard BearyEditorPreparedFile.safeRestorePath(root),
                  let stamp = BearyEditorPreparedFile.stamp(root) else { return 1 }
            if stamp == .absent { continue }
            guard case .present(_, _, let mode, _, _, _, _, _) = stamp,
                  mode & UInt16(S_IFMT) == UInt16(S_IFDIR),
                  let children = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return 1 }
            for name in children where BearyCloudKitSync.isCanonicalPrivateMediaHash(name) {
                copies.append(root.appendingPathComponent(name))
            }
        }
        var failures = evictImages()
        for url in copies where !removeExplicitProfileCopy(at: url) { failures += 1 }
        return failures
    }

    /// 本机是否有该哈希字节（持久目录或媒体缓存任一；只 stat 不读）。
    static func hasAssetData(forHash hash: String) -> Bool {
        if persistentFileURL(forHash: hash) != nil { return true }
        return BearyCloudKitSync.localMediaFileURL(forKey: hash) != nil
    }

    // Comment images are diary media, not retained account assets. Use the
    // existing persistent hash store that the explicitly confirmed diary
    // clear drains and removes. Shared avatar/legacy profile-assets are
    // still readable but never promoted by a comment read or removed here.
    static func storeCommentAssetData(_ data: Data, expectedHash: String? = nil,
                                      clearTicket: BearyLocalClearDurableState.LocalMutationTicket?) -> String? {
        guard !data.isEmpty, BearyPaths.appSupport != nil,
              BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else { return nil }
        let hash = BearyCrypto.sha256Hex(data)
        guard expectedHash == nil || expectedHash == hash,
              let destination = BearyCloudKitSync.localMediaCandidates(forKey: hash, createDirectories: false).first else { return nil }
        _ = BearyCloudKitSync.cacheMediaData(data, editorClearTicket: clearTicket)
        // cacheMediaData returns a hash even on failure. Verify the exact
        // destination, never accept a shared/legacy fallback as a new write.
        guard BearyCloudKitSync.firstVerifiedMediaData(candidates: [destination], expectedHash: hash, admit: {
            BearyLocalClearDurableState.acceptsLocalMutation(clearTicket)
        }) != nil, BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else { return nil }
        return hash
    }

    static func commentAssetData(forHash hash: String, admit: () -> Bool = { true }) -> Data? {
        BearyCloudKitSync.privateVerifiedLocalMediaData(rawHash: hash, admit: admit)
    }

    static func hasCommentAssetData(forHash hash: String) -> Bool {
        guard BearyCloudKitSync.isCanonicalPrivateMediaHash(hash) else { return false }
        return BearyCloudKitSync.localMediaCandidates(forKey: hash, createDirectories: false).contains {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    /// 头像字节（记录有哈希且本机有字节才回；未同步到回 nil，
    /// 显示侧走首字母占位）。
    static func avatarData(accountId: Int) -> Data? {
        guard let hash = set(accountId: accountId).avatar.hash else { return nil }
        return assetData(forHash: hash)
    }
}


// MARK: - 导出集合（评论／快照／日记本／收藏）

/// 导出补齐四类集合（Li 2026-12-19 定：导出所有东西都含）：
/// JSON 整库导出与 Markdown zip 侧车共用同一 Payload，导入按
/// 原 entryId → 实际落盘 id 的映射改写后合并回各 store，往返不丢。
/// 口径与各集合的同步语义一致：评论／收藏含墓碑（删过的导入后
/// 不复活）、批注锚点随评论走、评论图与日记本封面图字节以
/// base64 随包（哈希／key 单独带会成悬空引用）、快照含星标与
/// 待同步账、日记本指派含解绑墓碑。示例篇的记录不进导出
/// （与同步／并入口径一致）。
/// 暗格／上锁的过滤不在本层做：JSON 整库备份不滤（与日记篇
/// 同口径），Markdown 由调用方按已含篇目过滤后传入 entryIds，
/// 本层只按传入集合收。
/// 本文件双 target：只碰各 store 的双 target 符号，不碰 UIKit。
enum BearyExportCollections {

    struct SnapshotGroup: Codable, Equatable {
        var entryId: String
        var snapshots: [BearyEntrySnapshot]
        var pendingStarred: [String: Bool]?
        var pendingClear: Bool?
    }

    struct BookAssignment: Codable, Equatable {
        var entryId: String
        /// nil = 解绑墓碑（updatedAt 为解绑时刻）。
        var bookId: String?
        var updatedAt: Int64
    }

    /// Markdown zip 侧车专用：.md 文件名 → 原 entryId，导入时
    /// 把解析出的篇与集合记录对上号。JSON 导出不带（篇自带 id）。
    struct EntryFile: Codable, Equatable {
        var entryId: String
        var fileName: String
    }

    struct CollectionLimitIssue: Equatable {
        enum Section: Equatable {
            case comments, snapshotGroups, snapshots, books, bookAssignments, bookmarks
        }

        let section: Section
        let count: Int
        let limit: Int
    }

    struct Payload: Codable, Equatable {
        var comments: [BearyCommentSyncRecord] = []
        /// 评论图字节：imageHash → base64（只含活评论引用的图）。
        var commentImageData: [String: String] = [:]
        var snapshots: [SnapshotGroup] = []
        var books: [BearyDiaryBook] = []
        /// 日记本自定义封面图字节：bookId → base64。
        var bookCoverImageData: [String: String] = [:]
        var bookAssignments: [BookAssignment] = []
        var defaultsSeeded: Bool = false
        var bookmarks: [BearyBookmarkSyncRecord] = []
        var entryFiles: [EntryFile] = []

        init() {}

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case comments, commentImageData, snapshots, books
            case bookCoverImageData, bookAssignments, defaultsSeeded
            case bookmarks, entryFiles
        }

        /// The native backup streams the very same collection schema. Large
        /// arrays and base64-valued dictionaries never encode as a single Data.
        func writeBackupMetadata(to writer: BearyBackupPackage.MetadataJSONWriter) throws {
            try writer.object(keys: CodingKeys.allCases) { key in
                switch key {
                case .comments: try writer.array(comments)
                case .commentImageData: try writer.stringDictionary(commentImageData)
                case .snapshots: try writer.array(snapshots)
                case .books: try writer.array(books)
                case .bookCoverImageData: try writer.stringDictionary(bookCoverImageData)
                case .bookAssignments: try writer.array(bookAssignments)
                case .defaultsSeeded: try writer.value(defaultsSeeded)
                case .bookmarks: try writer.array(bookmarks)
                case .entryFiles: try writer.array(entryFiles)
                }
            }
        }

        /// 容缺解码：旧包／第三方 JSON 缺哪段哪段为空，不整包失败。
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            comments = try container.decodeIfPresent(
                [BearyCommentSyncRecord].self, forKey: .comments) ?? []
            commentImageData = try container.decodeIfPresent(
                [String: String].self, forKey: .commentImageData) ?? [:]
            snapshots = try container.decodeIfPresent(
                [SnapshotGroup].self, forKey: .snapshots) ?? []
            books = try container.decodeIfPresent(
                [BearyDiaryBook].self, forKey: .books) ?? []
            bookCoverImageData = try container.decodeIfPresent(
                [String: String].self, forKey: .bookCoverImageData) ?? [:]
            bookAssignments = try container.decodeIfPresent(
                [BookAssignment].self, forKey: .bookAssignments) ?? []
            defaultsSeeded = try container.decodeIfPresent(
                Bool.self, forKey: .defaultsSeeded) ?? false
            bookmarks = try container.decodeIfPresent(
                [BearyBookmarkSyncRecord].self, forKey: .bookmarks) ?? []
            entryFiles = try container.decodeIfPresent(
                [EntryFile].self, forKey: .entryFiles) ?? []
        }

        /// Raw imported counts are checked before any record is installed.
        /// Count empty and duplicate groups too: the parser cannot rely on
        /// a future owner filter to make an oversized package admissible.
        var collectionLimitIssue: CollectionLimitIssue? {
            let sections: [(CollectionLimitIssue.Section, Int, Int)] = [
                (.comments, comments.count, maxRecordsPerSection),
                (.snapshotGroups, snapshots.count, maxRecordsPerSection),
                (.books, books.count, maxBooks),
                (.bookAssignments, bookAssignments.count, maxRecordsPerSection),
                (.bookmarks, bookmarks.count, maxRecordsPerSection),
            ]
            for (section, count, limit) in sections where count > limit {
                return .init(section: section, count: count, limit: limit)
            }
            // Need the actual count for the error, not just the first point
            // above the bound. Group count is already bounded above.
            var total = 0
            for group in snapshots {
                let (sum, overflow) = total.addingReportingOverflow(group.snapshots.count)
                total = overflow ? Int.max : sum
            }
            return total > maxRecordsPerSection
                ? .init(section: .snapshots, count: total, limit: maxRecordsPerSection) : nil
        }

        var fitsImportLimits: Bool { collectionLimitIssue == nil }

        var isEmpty: Bool {
            comments.isEmpty && snapshots.isEmpty && books.isEmpty
                && bookAssignments.isEmpty && bookmarks.isEmpty
                && !defaultsSeeded
        }
    }

    struct Report {
        var comments: Int = 0
        var snapshots: Int = 0
        var books: Int = 0
        var assignments: Int = 0
        var bookmarks: Int = 0
        /// 活评论带图哈希但包内无字节、本机也没有的张数。
        var missingCommentImages: Int = 0
        /// 日记本状态落盘失败（书／指派未恢复，调用方计失败不静默）。
        var booksSaveFailed: Bool = false
        var capacityExceeded: Bool = false

        var total: Int { comments + snapshots + books + assignments + bookmarks }
    }

    /// Markdown 导出文件名补 .zip：本地化格式不带扩展名时分享
    /// 保存会落成 .bin、导入选择器选不中（2026-12-19 实报）。
    static func markdownExportFileName(base: String) -> String {
        base.lowercased().hasSuffix(".zip") ? base : base + ".zip"
    }

    /// 剥 UTF-8 BOM（自家 JSON 导出写 BOM＋JSON）：导入解析前统一剥。
    static func stripUTF8BOM(_ data: Data) -> Data {
        data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
    }

    // Imports are untrusted. Keep established record/byte bounds, but
    // reject an oversized collection before any diary or collection writes.
    // Missing media has the existing explicit missing-media policy.
    private static let maxRecordsPerSection = 20000
    private static let maxBooks = 1000
    private static let maxCommentImageBytes = 16 * 1024 * 1024
    private static let maxCoverImageBytes = 4 * 1024 * 1024

    // MARK: 收集（导出）

    /// Full backup excludes vault ownership even after an entry leaves the
    /// live archive for trash. A restrictive copy wins if both still exist.
    static func backupVaultEntryIds(entries: [Entry], trash: [TrashItem]) -> Set<String> {
        var ids = Set(entries.filter { $0.isArchived }.compactMap { $0.id })
        for item in trash where item.isVaulted || item.entrySnapshot?.isArchived == true {
            ids.insert(item.id)
            if let snapshotId = item.entrySnapshot?.id { ids.insert(snapshotId) }
        }
        return ids
    }

    /// 收四类集合。entryIds 为 nil 收全量（JSON 整库）；非 nil 只收
    /// 这些篇的评论／快照／收藏／指派，日记本只收被这些篇指派的
    /// 本（Markdown：暗格篇已排除、其本名不随包泄漏，空本只进
    /// JSON 全量）。后台队列调（读盘＋读图字节）。
    static func collect(
        accountId: Int, entryIds: Set<String>? = nil, entryFiles: [EntryFile] = []
    ) -> Payload {
        collectExport(accountId: accountId, entryIds: entryIds, entryFiles: entryFiles,
                      requireComplete: false) ?? Payload()
    }

    static func collectExport(
        accountId: Int, entryIds: Set<String>? = nil, entryFiles: [EntryFile] = [],
        excludingEntryIds: Set<String> = [], includeAllBooks: Bool = false, requireComplete: Bool
    ) -> Payload? {
        let assets: BearyProfileAssetsSet
        let bookState: BearyDiaryBookStore.State
        let snapshots: [(entryId: String, record: BearySnapshotCache.Record)]
        let bookmarks: [BearyBookmarkSyncRecord]
        if requireComplete {
            guard let allAssets = BearyProfileAssetsStore.completeExportSet(accountId: accountId),
                  let allBooks = BearyDiaryBookStore.completeExportState(accountId: accountId),
                  let allSnapshots = BearySnapshotCache.loadExportRecords(accountId: accountId, requireComplete: true),
                  let allBookmarks = BearyBookmarkSyncStore.completeExportRecords(accountId: accountId)
            else { return nil }
            assets = allAssets; bookState = allBooks; snapshots = allSnapshots; bookmarks = allBookmarks
        } else {
            assets = BearyProfileAssetsStore.set(accountId: accountId)
            bookState = BearyDiaryBookStore.loadState(accountId: accountId)
            snapshots = BearySnapshotCache.loadAllRecordsSync(accountId: accountId)
            bookmarks = BearyBookmarkSyncStore.allRecords(accountId: accountId)
        }
        let sampleIds = Entry.sampleEntryIds
        func included(_ entryId: String) -> Bool {
            !sampleIds.contains(entryId) && !excludingEntryIds.contains(entryId)
                && (entryIds == nil || entryIds!.contains(entryId))
        }
        var payload = Payload()
        payload.entryFiles = entryFiles.filter { included($0.entryId) }

        let comments = assets.comments
            .filter { included($0.entryId) }
            .sorted { $0.uuid < $1.uuid }
        payload.comments = comments
        // 导出侧单图上限与导入侧对齐（10 新一般 4）：超限图导入
        // 本就截断，收集段不再整份读入 base64 驻内存。
        payload.commentImageData = verifiedCommentImages(comments)

        let nowMs = Date.nowMs
        payload.snapshots = snapshots
            .filter { included($0.entryId) }
            .compactMap { group in
                var snapshots = BearySnapshotCache.pruned(group.record.snapshots, nowMs: nowMs)
                // 待清空只藏服务端正 id：导出与列表同口径，只带负 id
                // 本地新快照＋待清空账，不把已清的正文又带出去。
                if group.record.pendingClear == true {
                    snapshots = snapshots.filter { ($0.id ?? 0) < 0 }
                }
                guard !snapshots.isEmpty || group.record.pendingClear == true
                        || group.record.pendingStarred?.isEmpty == false else { return nil }
                return SnapshotGroup(
                    entryId: group.entryId,
                    snapshots: snapshots.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) },
                    pendingStarred: group.record.pendingStarred,
                    pendingClear: group.record.pendingClear)
            }
            .sorted { $0.entryId < $1.entryId }

        var assignments: [BookAssignment] = []
        let assignedEntryIds = Set(bookState.assignments.keys)
            .union(bookState.assignmentUpdatedAt.keys)
        for entryId in assignedEntryIds where included(entryId) {
            let bookId = bookState.assignments[entryId]
            // 指向已删本的陈旧指派不带（导入侧也会丢，源头先清）。
            if let bookId, !bookState.books.contains(where: { $0.id == bookId }) { continue }
            assignments.append(BookAssignment(
                entryId: entryId, bookId: bookId,
                updatedAt: bookState.assignmentUpdatedAt[entryId] ?? 0))
        }
        payload.bookAssignments = assignments.sorted { $0.entryId < $1.entryId }
        if entryIds != nil && !includeAllBooks {
            let usedBookIds = Set(assignments.compactMap { $0.bookId })
            payload.books = bookState.books.filter { usedBookIds.contains($0.id) }
        } else {
            payload.books = bookState.books
            payload.defaultsSeeded = bookState.defaultsSeeded
        }
        for book in payload.books {
            if let fileName = book.customCoverImageFileName,
               let data = BearyDiaryBookStore.loadCoverImageData(
                   accountId: accountId, fileName: fileName),
               data.count <= maxCoverImageBytes {
                payload.bookCoverImageData[book.id] = data.base64EncodedString()
            }
        }

        payload.bookmarks = bookmarks
            .filter { included($0.entryId) }
            .sorted { $0.entryId < $1.entryId }
        return payload
    }

    /// 集合段缺字节计数（评论图＋日记本封面）：三通道共用同一
    /// 判定——真备份计入 missingMedia、Markdown 标
    /// collectionsMissing、JSON 进 truncated 明细，不再各算各的。
    /// 评论图按活评论引用的 hash 去重计数，封面按本计数。
    static func verifiedCommentImages(
        _ comments: [BearyCommentSyncRecord],
        candidates: (String) -> [URL] = { BearyCloudKitSync.localMediaCandidates(forKey: $0, createDirectories: false) }
    ) -> [String: String] {
        var result: [String: String] = [:]
        for hash in Set(comments.filter { !$0.deleted }.compactMap { $0.imageHash }) {
            guard hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { continue }
            for url in candidates(hash) {
                guard let size = BearyBackupPackage.verifiedExportMediaSize(at: url, expectedHash: nil),
                      size <= Int64(maxCommentImageBytes),
                      let data = BearyCloudKitSync.firstVerifiedMediaData(candidates: [url], expectedHash: hash),
                      data.count == Int(size) else { continue }
                result[hash] = data.base64EncodedString()
                break
            }
        }
        return result
    }

    static func missingMediaCount(_ payload: Payload) -> Int {
        let liveHashes = Set(payload.comments.filter { !$0.deleted }
            .compactMap { $0.imageHash })
        let missingCommentImages = liveHashes
            .subtracting(payload.commentImageData.keys).count
        let missingCovers = payload.books.filter { book in
            (book.customCoverImageFileName != nil
                || book.customCoverImageKey != nil)
                && payload.bookCoverImageData[book.id] == nil
        }.count
        return missingCommentImages + missingCovers
    }

    // MARK: 编解码

    static func encode(_ payload: Payload) -> Data? {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(payload)
    }

    static func decode(_ data: Data) -> Payload? {
        let decoder = BearyJSON.decoder
        return try? decoder.decode(Payload.self, from: data)
    }

    /// JSON 导出顶层字典形态：各段平铺在顶层键（comments／
    /// snapshots／books／book_assignments／bookmarks 等）。
    static func dictionary(_ payload: Payload) -> [String: Any]? {
        guard let data = encode(payload),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else { return nil }
        return dict
    }

    /// 从 JSON 导出顶层字典读回：逐段独立解码，某段形状不对
    /// 只丢该段、日记篇照常导入；一段都没有回 nil（旧包／第三方）。
    static func payload(fromExportDictionary dict: [String: Any]) -> Payload? {
        let sectionKeys = [
            "comments", "comment_image_data", "snapshots", "books",
            "book_cover_image_data", "book_assignments", "defaults_seeded",
            "bookmarks", "entry_files",
        ]
        var payload = Payload()
        var foundAny = false
        for key in sectionKeys {
            guard let value = dict[key],
                  let data = try? JSONSerialization.data(withJSONObject: [key: value]),
                  let section = decode(data) else { continue }
            foundAny = true
            switch key {
            case "comments": payload.comments = section.comments
            case "comment_image_data": payload.commentImageData = section.commentImageData
            case "snapshots": payload.snapshots = section.snapshots
            case "books": payload.books = section.books
            case "book_cover_image_data": payload.bookCoverImageData = section.bookCoverImageData
            case "book_assignments": payload.bookAssignments = section.bookAssignments
            case "defaults_seeded": payload.defaultsSeeded = section.defaultsSeeded
            case "bookmarks": payload.bookmarks = section.bookmarks
            case "entry_files": payload.entryFiles = section.entryFiles
            default: break
            }
        }
        return foundAny ? payload : nil
    }

    // MARK: 应用（导入）

    /// 把包内四类集合合并回本机。entryIdMap 为原 id → 本次导入
    /// 实际落盘 id（新篇 imp_ id／去重命中已有篇 id）；映射不到
    /// 的记录按原 id 保留（与同步口径一致：篇在回收站／尚未同步
    /// 到本机时记录先存下，篇回来即挂上），示例篇记录丢弃。
    /// 各段合并语义与同步一致：评论墓碑恒胜、收藏 LWW、日记本
    /// 与指派按改动时刻 LWW、快照按 id 并集。后台队列调。
    static func apply(
        _ payload: Payload, accountId: Int, entryIdMap: [String: String],
        commentClearTicket: BearyLocalClearDurableState.LocalMutationTicket? = BearyLocalClearDurableState.captureLocalMutation(),
        commentAuthorized: () -> Bool = { true }
    ) -> Report {
        guard payload.fitsImportLimits else {
            var report = Report()
            report.capacityExceeded = true
            return report
        }
        let bookmarkAdmission = BearyBookmarkSyncStore.remoteAdmission()
        let sampleIds = Entry.sampleEntryIds
        func resolve(_ entryId: String) -> String? {
            guard !entryId.isEmpty, !sampleIds.contains(entryId) else { return nil }
            if let mapped = entryIdMap[entryId] { return mapped }
            return entryId
        }
        var report = Report()

        // 评论：图字节先落盘验哈希，再合并记录（先落盘后建记录，
        // 与本地新增评论同口径）；字节缺失的活评论照常恢复文字，
        // 图走未同步占位并计数，不静默当完整。
        _ = BearyLocalClearDurableState.withLocalMutation(commentClearTicket) {
            func allowed() -> Bool {
                commentAuthorized() && BearyLocalClearDurableState.acceptsLocalMutation(commentClearTicket)
            }
            var comments: [BearyCommentSyncRecord] = []
            for var record in payload.comments {
                guard allowed() else { return }
                guard !record.uuid.isEmpty,
                      record.content.count <= BearyProfileAssetsStore.commentMaxContentCount,
                      let resolved = resolve(record.entryId) else { continue }
                record.entryId = resolved
                if !record.deleted, let hash = record.imageHash {
                    if let base64 = payload.commentImageData[hash],
                       let data = Data(base64Encoded: base64),
                       data.count <= maxCommentImageBytes {
                        if BearyProfileAssetsStore.storeCommentAssetData(data, expectedHash: hash,
                                clearTicket: commentClearTicket) == nil {
                            report.missingCommentImages += 1
                        }
                    } else if !BearyProfileAssetsStore.hasCommentAssetData(forHash: hash) {
                        report.missingCommentImages += 1
                    }
                }
                comments.append(record)
            }
            if !comments.isEmpty, allowed() {
                var set = BearyProfileAssetsSet.empty
                set.comments = comments
                _ = BearyProfileAssetsStore.applyRemote(set, accountId: accountId)
                report.comments = comments.count
            }
        }

        // 快照：逐组 remap 后与本地记录合并。
        for group in payload.snapshots {
            guard let resolved = resolve(group.entryId) else { continue }
            let merged = BearySnapshotCache.mergeImportedSync(
                accountId: accountId, entryId: resolved,
                snapshots: group.snapshots,
                pendingStarred: group.pendingStarred,
                pendingClear: group.pendingClear)
            if merged >= 0 { report.snapshots += group.snapshots.count }
        }

        // 日记本＋指派：一次读改写。书按 updatedAt LWW（平局留
        // 本地，封面字节可补本地缺失）；指派按 assignmentUpdatedAt
        // LWW，解绑墓碑压旧指派、旧指派压不过新解绑。
        let booksResult = applyBooks(payload, accountId: accountId, resolve: resolve)
        report.books = booksResult.books
        report.assignments = booksResult.assignments
        report.booksSaveFailed = booksResult.saveFailed

        // 收藏：remap 后走既有 LWW 合并（墓碑同毫秒胜）。
        var bookmarks: [BearyBookmarkSyncRecord] = []
        for var record in payload.bookmarks {
            guard let resolved = resolve(record.entryId) else { continue }
            record.entryId = resolved
            bookmarks.append(record)
        }
        if !bookmarks.isEmpty {
            let outcome = BearyBookmarkSyncStore.mergeRemote(bookmarks, accountId: accountId, admission: bookmarkAdmission)
            if outcome == .changed || outcome == .unchanged { report.bookmarks = bookmarks.count }
        }
        return report
    }

    private static func applyBooks(
        _ payload: Payload, accountId: Int,
        resolve: (String) -> String?
    ) -> (books: Int, assignments: Int, saveFailed: Bool) {
        let importedBooks = payload.books.filter {
            !$0.id.isEmpty
                && !$0.name.trimmed.isEmpty
        }
        let importedAssignments = payload.bookAssignments
        guard !importedBooks.isEmpty || !importedAssignments.isEmpty
                || payload.defaultsSeeded else { return (0, 0, false) }
        // 本地日记本文件损坏且无 last-good 可恢复时整段中止：
        // 拿空状态接导入会整表覆盖本地本/指派，原文件已隔离。
        guard var state = BearyDiaryBookStore.loadStateStrict(accountId: accountId) else {
            return (0, 0, true)
        }
        var changed = false
        var appliedBooks = 0
        for imported in importedBooks {
            // D24：导入本时间戳（秒）入库前钳，未来本不永久胜出。
            var imported = imported
            imported.createdAt = Double(BearyClockClamp.clampMs(
                imported.createdAt.clampedMsFromSeconds, kind: "book",
                id: imported.id, field: "createdAt")) / 1000
            imported.updatedAt = Double(BearyClockClamp.clampMs(
                imported.updatedAt.clampedMsFromSeconds, kind: "book",
                id: imported.id, field: "updatedAt")) / 1000
            let coverData = payload.bookCoverImageData[imported.id]
                .flatMap { Data(base64Encoded: $0) }
                .flatMap { $0.count <= maxCoverImageBytes && !$0.isEmpty ? $0 : nil }
            if let index = state.books.firstIndex(where: { $0.id == imported.id }) {
                let local = state.books[index]
                if imported.updatedAt > local.updatedAt {
                    var merged = imported
                    if merged.coverFont == nil { merged.coverFont = local.coverFont }
                    merged.customCoverImageFileName = nil
                    if let coverData,
                       let fileName = BearyDiaryBookStore.saveCoverImage(
                           accountId: accountId, bookId: imported.id, data: coverData) {
                        merged.customCoverImageFileName = fileName
                    } else if local.customCoverImageKey != nil,
                              local.customCoverImageKey == imported.customCoverImageKey {
                        merged.customCoverImageFileName = local.customCoverImageFileName
                    }
                    state.books[index] = merged
                    changed = true
                    appliedBooks += 1
                } else if local.customCoverImageFileName == nil, let coverData,
                          local.customCoverImageKey == nil
                            || local.customCoverImageKey == imported.customCoverImageKey,
                          let fileName = BearyDiaryBookStore.saveCoverImage(
                              accountId: accountId, bookId: imported.id, data: coverData) {
                    state.books[index].customCoverImageFileName = fileName
                    changed = true
                    appliedBooks += 1
                }
            } else {
                var book = imported
                book.customCoverImageFileName = nil
                if let coverData,
                   let fileName = BearyDiaryBookStore.saveCoverImage(
                       accountId: accountId, bookId: imported.id, data: coverData) {
                    book.customCoverImageFileName = fileName
                }
                state.books.append(book)
                changed = true
                appliedBooks += 1
            }
        }
        var appliedAssignments = 0
        for assignment in importedAssignments {
            // D24：导入归属时间戳入库前钳。
            var assignment = assignment
            assignment.updatedAt = BearyClockClamp.clampMs(
                assignment.updatedAt, kind: "assignment",
                id: assignment.entryId, field: "updatedAt")
            guard let resolved = resolve(assignment.entryId) else { continue }
            if let bookId = assignment.bookId,
               !state.books.contains(where: { $0.id == bookId }) { continue }
            let localAssignment = state.assignments[resolved]
            let localUpdatedAt = state.assignmentUpdatedAt[resolved] ?? 0
            let wins = assignment.updatedAt > localUpdatedAt
                || (localAssignment == nil && localUpdatedAt == 0)
            guard wins else { continue }
            // 无变化不计应用：本地已是同一指派（或同为未指派）且
            // 时间戳不前进时跳过，重复导入不虚报 changed。
            if assignment.bookId == localAssignment,
               assignment.updatedAt <= localUpdatedAt { continue }
            if let bookId = assignment.bookId {
                state.assignments[resolved] = bookId
            } else {
                state.assignments.removeValue(forKey: resolved)
            }
            if assignment.updatedAt > 0 {
                state.assignmentUpdatedAt[resolved] = assignment.updatedAt
            }
            changed = true
            appliedAssignments += 1
        }
        if payload.defaultsSeeded, !state.defaultsSeeded {
            state.defaultsSeeded = true
            changed = true
        }
        guard changed else { return (0, 0, false) }
        state.books.sort {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id < $1.id
        }
        guard BearyDiaryBookStore.saveState(accountId: accountId, state: state) else {
            return (0, 0, true)
        }
        BearyBookSync.shared.noteLocalChange(accountId: accountId)
        return (appliedBooks, appliedAssignments, false)
    }
}


// MARK: - Markdown 自动分篇（导入解析层，纯函数）

/// 未知 Markdown 包的本地自动分篇：不靠 AI、不让用户对字段，先按
/// front matter（date／created_at／日期等键名别名）、日期标题行
/// （## 2026年12月19日 星期六、2026.12.19、日期：…）、文件名日期
/// 把一篇一篇切开，标题／标签／地点行一并认。认不出的整份回空，
/// 调用方再落 AI 切篇／手动对字段兜底。纯 Foundation、双 target，
/// 单测直接覆盖（BearyDiaryImport 本体只进 App target）。
/// 中文 token 全用 \u 转义（解析 token 不是界面文案，i18n-guard）。
enum BearyDiaryImportAutoSplit {

    struct Draft: Equatable {
        /// 归一后的日期串 yyyy-MM-dd 或 yyyy-MM-dd HH:mm。
        var dateText: String
        var title: String
        var bodyLines: [String]
        var tags: [String]
        var locationName: String?
        var weather: String?
    }

    private static let dateKeys: Set<String> = [
        "date", "created", "created_at", "createdat", "create_time",
        "datetime", "time", "timestamp",
        "\u{65e5}\u{671f}", "\u{521b}\u{5efa}\u{65f6}\u{95f4}",
        "\u{65f6}\u{95f4}",
    ]
    private static let titleKeys: Set<String> = ["title", "\u{6807}\u{9898}"]
    private static let tagKeys: Set<String> = [
        "tags", "tag", "\u{6807}\u{7b7e}",
    ]
    private static let locationKeys: Set<String> = [
        "location", "address", "place",
        "\u{5730}\u{70b9}", "\u{4f4d}\u{7f6e}", "\u{5730}\u{5740}",
    ]
    private static let weatherKeys: Set<String> = [
        "weather", "\u{5929}\u{6c14}",
    ]

    /// 一份 Markdown 文本 → 0..n 篇草稿。fileName 只用来兜底日期
    /// （名里任意位置的 YYYY-MM-DD／YYYY.MM.DD／YYYYMMDD）。
    static func split(text: String, fileName: String) -> [Draft] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
        let lines = normalized.components(separatedBy: "\n")
        let boundaries = boundaryIndices(lines: lines)
        if boundaries.isEmpty {
            guard let fileInfo = fileNameInfo(fileName) else { return [] }
            if let draft = draft(
                lines: lines, boundaryDate: fileInfo.dateText,
                boundaryTitle: fileInfo.title) {
                return [draft]
            }
            return []
        }
        var drafts: [Draft] = []
        var pendingPreamble: [String]?
        // 首个分界前的内容不静默丢：文件名有日期则自成一篇，
        // 否则并入首篇正文（纯标题行除外，标题已由分界认走）。
        if let firstBoundary = boundaries.first, firstBoundary > 0 {
            let preamble = Array(lines[0..<firstBoundary])
            let hasContent = preamble.contains {
                !$0.trimmedWhitespace.isEmpty
            }
            if hasContent {
                let fileInfo = fileNameInfo(fileName)
                if let fileInfo,
                   let preambleDraft = draft(
                       lines: preamble, boundaryDate: fileInfo.dateText,
                       boundaryTitle: fileInfo.title) {
                    drafts.append(preambleDraft)
                } else if fileInfo == nil {
                    let kept = preamble.filter {
                        let line = $0.trimmedWhitespace
                        return !line.isEmpty && !line.hasPrefix("#")
                    }
                    if !kept.isEmpty {
                        pendingPreamble = kept
                    }
                }
            }
        }
        for (position, start) in boundaries.enumerated() {
            let end = position + 1 < boundaries.count
                ? boundaries[position + 1] : lines.count
            let chunk = Array(lines[start..<end])
            let head = boundaryInfo(lines: lines, at: start)
            if var draft = draft(
                lines: chunk, boundaryDate: head?.dateText,
                boundaryTitle: head?.title ?? "") {
                if let preambleLines = pendingPreamble {
                    draft.bodyLines = preambleLines + draft.bodyLines
                    pendingPreamble = nil
                }
                drafts.append(draft)
            }
        }
        return drafts
    }


    // MARK: 分界

    private struct BoundaryInfo {
        var dateText: String
        var title: String
        /// 分界占的行数（front matter 整块／标题行＋日期行两行）。
        var consumed: Int
        var fields: [String: String]
        var listTags: [String]
    }

    private static func boundaryIndices(lines: [String]) -> [Int] {
        var result: [Int] = []
        var index = 0
        while index < lines.count {
            if let info = boundaryInfo(lines: lines, at: index) {
                result.append(index)
                index += max(info.consumed, 1)
            } else {
                index += 1
            }
        }
        return result
    }

    /// 第 index 行是不是新一篇的开头\u{FF1A}front matter 带日期键\u{3001}
    /// 日期标题／日期行\u{3001}或标题行紧跟日期行（Beary 自家写法）。
    private static func boundaryInfo(
        lines: [String], at index: Int
    ) -> BoundaryInfo? {
        let line = lines[index].trimmedWhitespace
        if line == "---", let block = frontMatterBlock(lines: lines, at: index),
           let dateText = frontMatterDateText(block.fields) {
            return BoundaryInfo(
                dateText: dateText,
                title: block.fields.first(where: { titleKeys.contains($0.key) })?.value ?? "",
                consumed: block.consumed, fields: block.fields,
                listTags: block.listTags)
        }
        if let found = dateAtLineStart(line) {
            // 正文句首带日期的长句不是分界（2026-12-19 那天我们…）\u{FF1A}
            // 非标题\u{3001}非元数据前缀的日期行\u{FF0C}剩余文字须短（标题级）。
            let isHeading = line.hasPrefix("#")
            let lower = line.lowercased()
            let isMeta = ["date", "created", "datetime",
                          "\u{65e5}\u{671f}", "\u{65f6}\u{95f4}"]
                .contains { lower.hasPrefix($0) }
            if isHeading || isMeta || found.restTitle.count <= 20 {
                return BoundaryInfo(
                    dateText: found.dateText, title: found.restTitle,
                    consumed: 1, fields: [:], listTags: [])
            }
            return nil
        }
        // 标题行 + 下一非空行是日期行\u{FF1A}两行一起作分界。
        if line.hasPrefix("#"), !isTagLine(line) {
            var next = index + 1
            while next < lines.count,
                  lines[next].trimmedWhitespace.isEmpty {
                next += 1
            }
            if next < lines.count, next <= index + 2,
               let found = dateAtLineStart(
                   lines[next].trimmedWhitespace),
               found.restTitle.count <= 20 {
                let title = stripMarkers(line)
                // 日期行后跟的短文字（星期／天气）不丢：记作天气。
                let fields = found.restTitle.isEmpty
                    ? [:] : ["weather": found.restTitle]
                return BoundaryInfo(
                    dateText: found.dateText, title: title,
                    consumed: next - index + 1, fields: fields, listTags: [])
            }
        }
        return nil
    }

    /// front matter 日期键按优先级取首个可归一的值：字典顺序
    /// 无保证，date 与 time 并存时不能取到纯时间判分界失效。
    private static func frontMatterDateText(
        _ fields: [String: String]
    ) -> String? {
        let priority = [
            "date", "created_at", "created", "create_time", "datetime",
            "timestamp", "createdat",
            "\u{65e5}\u{671f}", "\u{521b}\u{5efa}\u{65f6}\u{95f4}",
            "\u{65f6}\u{95f4}", "time",
        ]
        for key in priority {
            if let raw = fields[key], let dateText = normalizedDateText(raw) {
                return dateText
            }
        }
        return nil
    }

    private static func frontMatterBlock(
        lines: [String], at start: Int
    ) -> (fields: [String: String], listTags: [String], consumed: Int)? {
        guard start + 1 < lines.count else { return nil }
        var fields: [String: String] = [:]
        var listTags: [String] = []
        var currentKey = ""
        var index = start + 1
        // front matter 不该长过 60 行\u{FF0C}超了当正文里的分隔线。
        while index < lines.count, index <= start + 60 {
            let raw = lines[index]
            let line = raw.trimmedWhitespace
            if line == "---" || line == "..." {
                return (fields, listTags, index - start + 1)
            }
            if line.hasPrefix("- "), tagKeys.contains(currentKey) {
                let tag = unquote(String(line.dropFirst(2)))
                if !tag.isEmpty { listTags.append(tag) }
            } else if let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon])
                    .trimmedWhitespace.lowercased()
                let value = unquote(String(line[line.index(after: colon)...]))
                if !key.isEmpty, key.count <= 32, !key.contains(" ") {
                    fields[key] = value
                    currentKey = key
                }
            }
            index += 1
        }
        return nil
    }

    // MARK: 一篇组装

    private static func draft(
        lines: [String], boundaryDate: String?, boundaryTitle: String
    ) -> Draft? {
        guard let first = lines.firstIndex(where: {
            !$0.trimmedWhitespace.isEmpty
        }) else { return nil }
        var dateText = boundaryDate
        var title = boundaryTitle
        var tags: [String] = []
        var locationName: String?
        var weather: String?
        var body: [String] = []
        var index = first
        // 分界行本身不进正文\u{FF1A}front matter 整块\u{3001}日期行\u{3001}
        // 标题＋日期两行都按 consumed 跳过\u{FF1B}文件名兜底时不跳。
        if boundaryDate != nil, let info = boundaryInfo(lines: lines, at: first) {
            dateText = info.dateText
            if title.isEmpty { title = info.title }
            for (key, value) in info.fields {
                if tagKeys.contains(key) { tags.append(contentsOf: splitTags(value)) }
                if locationKeys.contains(key), locationName == nil, !value.isEmpty {
                    locationName = value
                }
                if weatherKeys.contains(key), weather == nil, !value.isEmpty {
                    weather = value
                }
            }
            tags.append(contentsOf: info.listTags)
            index = first + info.consumed
        }
        while index < lines.count {
            let raw = lines[index]
            let line = raw.trimmedWhitespace
            index += 1
            if line.isEmpty {
                if !body.isEmpty { body.append("") }
                continue
            }
            // 正文开始前的 --- 是 front matter 残留跳过；正文内的
            // 分隔线保留，不吞 Markdown 水平线。
            if line == "---", body.allSatisfy({ $0.isEmpty }) { continue }
            // 元数据行（标签\u{FF1A}／地点\u{FF1A}／tags: 等）认走不进正文\u{FF1B}
            // 只认行首键名\u{FF0C}正文句中带冒号的不误伤。
            if let meta = metadataLine(line) {
                switch meta.key {
                case let key where dateKeys.contains(key):
                    if dateText == nil { dateText = normalizedDateText(meta.value) }
                    continue
                case let key where titleKeys.contains(key):
                    if title.isEmpty { title = meta.value }
                    continue
                case let key where tagKeys.contains(key):
                    tags.append(contentsOf: splitTags(meta.value))
                    continue
                case let key where locationKeys.contains(key):
                    if locationName == nil, !meta.value.isEmpty {
                        locationName = meta.value
                    }
                    continue
                case let key where weatherKeys.contains(key):
                    if weather == nil, !meta.value.isEmpty { weather = meta.value }
                    continue
                default:
                    break
                }
            }
            if isTagLine(line) {
                for part in line.components(separatedBy: .whitespaces)
                where part.hasPrefix("#") && part.count > 1 {
                    tags.append(String(part.dropFirst()))
                }
                continue
            }
            if line.hasPrefix("#"), !isTagLine(line),
               body.allSatisfy({ $0.isEmpty }),
               title.isEmpty || stripMarkers(line) == title {
                if title.isEmpty { title = stripMarkers(line) }
                continue
            }
            body.append(raw)
        }
        guard let resolvedDate = dateText else { return nil }
        while body.last?.trimmedWhitespace.isEmpty == true {
            body.removeLast()
        }
        var seen = Set<String>()
        let cleanTags = tags.filter {
            !$0.isEmpty && $0.count <= 20 && seen.insert($0).inserted
        }
        return Draft(
            dateText: resolvedDate,
            title: title.trimmedWhitespace,
            bodyLines: body, tags: cleanTags,
            locationName: locationName, weather: weather)
    }

    private static func metadataLine(
        _ line: String
    ) -> (key: String, value: String)? {
        let stripped = stripMarkers(line)
        guard let colon = stripped.firstIndex(where: {
            $0 == ":" || $0 == "\u{FF1A}"
        }) else { return nil }
        let key = String(stripped[..<colon])
            .trimmedWhitespace.lowercased()
        let known = dateKeys.union(titleKeys).union(tagKeys)
            .union(locationKeys).union(weatherKeys)
        guard known.contains(key) else { return nil }
        let value = unquote(String(stripped[stripped.index(after: colon)...]))
        return (key, value)
    }

    // MARK: 日期

    /// 行首日期\u{FF1A}可带 # 标记\u{3001}日期\u{FF1A}／date: 前缀\u{FF1B}
    /// YYYY-MM-DD／YYYY/MM/DD／YYYY.MM.DD／YYYY年M月D日／YYYYMMDD\u{FF0C}
    /// 后可跟时间\u{3001}星期\u{3001}标题。回归一日期串与剩余标题。
    static func dateAtLineStart(
        _ line: String
    ) -> (dateText: String, restTitle: String)? {
        var text = stripMarkers(line)
        for prefix in ["\u{65e5}\u{671f}", "\u{65f6}\u{95f4}",
                       "date", "created_at", "created", "datetime"] {
            let lower = text.lowercased()
            if lower.hasPrefix(prefix) {
                let rest = String(text.dropFirst(prefix.count))
                    .trimmedWhitespace
                if rest.hasPrefix(":") || rest.hasPrefix("\u{FF1A}") {
                    text = String(rest.dropFirst())
                        .trimmedWhitespace
                    break
                }
            }
        }
        let patterns = [
            "^(\\d{4})[-/.](\\d{1,2})[-/.](\\d{1,2})",
            "^(\\d{4})\\s*\u{5e74}\\s*(\\d{1,2})\\s*\u{6708}\\s*(\\d{1,2})\\s*\u{65e5}?",
            "^(\\d{4})(\\d{2})(\\d{2})(?![0-9])",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(
                      in: text, range: NSRange(text.startIndex..., in: text)),
                  let full = Range(match.range, in: text) else { continue }
            let groups = (1...3).compactMap { index -> Int? in
                guard let range = Range(match.range(at: index), in: text)
                else { return nil }
                return Int(text[range])
            }
            guard groups.count == 3,
                  isValidDate(year: groups[0], month: groups[1], day: groups[2])
            else { return nil }
            var rest = String(text[full.upperBound...])
                .trimmedWhitespace
            var timeText = ""
            if let time = leadingTime(rest) {
                timeText = time.text
                rest = time.rest
            }
            rest = stripWeekday(rest)
            let dateText = String(
                format: "%04d-%02d-%02d", groups[0], groups[1], groups[2])
                + (timeText.isEmpty ? "" : " " + timeText)
            return (dateText, rest)
        }
        return nil
    }

    /// 任意日期值归一\u{FF1A}ISO／带时间／点分／中文年月日／秒毫秒时间戳。
    static func normalizedDateText(_ raw: String) -> String? {
        let value = unquote(raw)
        if let found = dateAtLineStart(value), found.restTitle.isEmpty
            || found.restTitle.hasPrefix("+") || found.restTitle.hasPrefix("-")
            || found.restTitle.hasPrefix("Z") {
            return found.dateText
        }
        if let number = Double(value), number > 1_000_000_000 {
            let seconds = number > 1_000_000_000_000 ? number / 1000 : number
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .current
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return formatter.string(
                from: Date(timeIntervalSince1970: seconds))
        }
        return nil
    }

    /// 榴莲 Markdown 导出文件名\u{FF1A}YYYYMMDDTHHMMSS + 空格 + 标题.md\u{FF0C}
    /// 日期时间与标题都在文件名里\u{3001}正文无 front matter。时间与标题
    /// 一并取回\u{FF1B}无时间戳时退回 dateInFileName 的纯日期。
    static func fileNameInfo(
        _ fileName: String
    ) -> (dateText: String, title: String)? {
        let base = (fileName as NSString).lastPathComponent
        let stem = (base as NSString).deletingPathExtension
        let pattern = "^(\\d{4})(\\d{2})(\\d{2})[T_ ](\\d{2})(\\d{2})(\\d{2})?"
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(
               in: stem, range: NSRange(stem.startIndex..., in: stem)),
           let full = Range(match.range, in: stem) {
            let groups = (1...5).compactMap { index -> Int? in
                guard let range = Range(match.range(at: index), in: stem)
                else { return nil }
                return Int(stem[range])
            }
            if groups.count == 5,
               isValidDate(year: groups[0], month: groups[1], day: groups[2]),
               (0...23).contains(groups[3]), (0...59).contains(groups[4]) {
                let title = String(stem[full.upperBound...])
                    .trimmingCharacters(
                        in: CharacterSet(charactersIn: " \t-_"))
                return (String(format: "%04d-%02d-%02d %02d:%02d",
                               groups[0], groups[1], groups[2],
                               groups[3], groups[4]), title)
            }
        }
        guard let dateText = dateInFileName(fileName) else { return nil }
        return (dateText, "")
    }

    static func dateInFileName(_ fileName: String) -> String? {
        let base = (fileName as NSString).lastPathComponent
        let patterns = [
            "(\\d{4})[-/.](\\d{1,2})[-/.](\\d{1,2})",
            "(\\d{4})(\\d{2})(\\d{2})",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(
                      in: base, range: NSRange(base.startIndex..., in: base))
            else { continue }
            let groups = (1...3).compactMap { index -> Int? in
                guard let range = Range(match.range(at: index), in: base)
                else { return nil }
                return Int(base[range])
            }
            if groups.count == 3,
               isValidDate(year: groups[0], month: groups[1], day: groups[2]) {
                return String(format: "%04d-%02d-%02d",
                              groups[0], groups[1], groups[2])
            }
        }
        return nil
    }

    private static func isValidDate(year: Int, month: Int, day: Int) -> Bool {
        guard (1900...2100).contains(year), (1...12).contains(month),
              (1...31).contains(day) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components) else { return false }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == year && back.month == month && back.day == day
    }

    private static func leadingTime(
        _ text: String
    ) -> (text: String, rest: String)? {
        var rest = text
        if rest.hasPrefix("T") { rest = String(rest.dropFirst()) }
        guard let regex = try? NSRegularExpression(
            pattern: "^(\\d{1,2}):(\\d{2})(?::(\\d{2}))?"),
              let match = regex.firstMatch(
                  in: rest, range: NSRange(rest.startIndex..., in: rest)),
              let full = Range(match.range, in: rest),
              let hourRange = Range(match.range(at: 1), in: rest),
              let minuteRange = Range(match.range(at: 2), in: rest),
              let hour = Int(rest[hourRange]),
              let minute = Int(rest[minuteRange]),
              (0...23).contains(hour), (0...59).contains(minute)
        else { return nil }
        return (String(format: "%02d:%02d", hour, minute),
                String(rest[full.upperBound...])
                    .trimmedWhitespace)
    }

    private static func stripWeekday(_ text: String) -> String {
        var rest = text.trimmingCharacters(
            in: CharacterSet(charactersIn: " \t,\u{FF0C}\u{3001}:\u{FF1A}-"))
        let weekdays = [
            "\u{661f}\u{671f}\u{4e00}", "\u{661f}\u{671f}\u{4e8c}",
            "\u{661f}\u{671f}\u{4e09}", "\u{661f}\u{671f}\u{56db}",
            "\u{661f}\u{671f}\u{4e94}", "\u{661f}\u{671f}\u{516d}",
            "\u{661f}\u{671f}\u{65e5}", "\u{661f}\u{671f}\u{5929}",
            "\u{5468}\u{4e00}", "\u{5468}\u{4e8c}", "\u{5468}\u{4e09}",
            "\u{5468}\u{56db}", "\u{5468}\u{4e94}", "\u{5468}\u{516d}",
            "\u{5468}\u{65e5}", "\u{5468}\u{5929}",
            "Monday", "Tuesday", "Wednesday", "Thursday", "Friday",
            "Saturday", "Sunday",
        ]
        for weekday in weekdays where rest.hasPrefix(weekday) {
            rest = String(rest.dropFirst(weekday.count))
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: " \t,\u{FF0C}\u{3001}:\u{FF1A}-"))
            break
        }
        return rest
    }

    // MARK: 小工具

    private static func stripMarkers(_ line: String) -> String {
        var text = line.trimmedWhitespace
        while text.hasPrefix("#") || text.hasPrefix(">") {
            text = String(text.dropFirst())
                .trimmedWhitespace
        }
        return text
    }

    private static func isTagLine(_ line: String) -> Bool {
        let parts = line.components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { $0.hasPrefix("#") && $0.count > 1 }
    }

    private static func splitTags(_ raw: String) -> [String] {
        var inner = raw.trimmedWhitespace
        if inner.hasPrefix("[") && inner.hasSuffix("]") {
            inner = String(inner.dropFirst().dropLast())
        }
        return inner
            .components(separatedBy: CharacterSet(charactersIn: ",\u{FF0C}\u{3001};\u{FF1B}"))
            .map { unquote($0).trimmingCharacters(
                in: CharacterSet(charactersIn: " #")) }
            .filter { !$0.isEmpty }
    }

    private static func unquote(_ raw: String) -> String {
        var text = raw.trimmedWhitespace
        if text.count >= 2,
           (text.hasPrefix("\"") && text.hasSuffix("\""))
            || (text.hasPrefix("'") && text.hasSuffix("'")) {
            text = String(text.dropFirst().dropLast())
        }
        return text.trimmedWhitespace
    }
}
