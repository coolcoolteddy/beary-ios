import Foundation

// ===== 通用同步腿：profile-assets（头像／自定义表情／评论图本地化切片 1）=====
//
// 一条腿、三种独立集合（设计见 media-exceptions/DESIGN.md，Li 2026-12-13
// 点头）：全集交换＋缺失媒体字节补齐，三条路（iCloud／LAN／WebDAV）都实现
// （收藏腿 WebDAV 缺失是先例，本腿不缺）。记录只存哈希，字节复用现有
// SHA-256 媒体库（BearyCloudKitSync.cacheMediaData／localMediaData）；
// 小资产字节另存 Application Support 持久目录——Caches 可被系统清，
// 不能当唯一副本，同步收到字节后落持久目录并镜像一份进媒体缓存供
// 图片加载器按哈希伪 URL 直读。
//
// 切片 1 载头像单条记录；切片 2 起表情集合正式启用（本地库／墓碑／
// 100 上限截断，见 BearyGIFLibrary）；评论集合字段仍预留、合并只做
// 并集保全，其业务留切片 3。
//
// 本文件进 App 与 BearyCoreTests 双 target（与 BearySyncTransport 同款）：
// 只碰 Foundation、UserDefaults、BearyCrypto、BearyCloudKitSync 的媒体
// 缓存静态口，三者都在测试 target 清单内；不碰 SessionManager／UIKit。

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

/// 自定义表情一条：哈希即 ID（字节的 SHA-256，内容寻址天然去重）；
/// deleted 为删除墓碑，合并时墓碑恒胜防复活——同一哈希删过即永不
/// 复活（重新添加同一张图也拦，见 addEmoji 的 .tombstoned）。
struct BearyEmojiSyncRecord: Codable, Equatable {
    var hash: String
    var addedAt: Int64
    var deleted: Bool
}

/// 评论一条（切片 3 预留）：不可编辑，新增并集、删除墓碑恒胜
/// （业务留切片 3，本片只保全并集）。
struct BearyCommentSyncRecord: Codable, Equatable {
    var uuid: String
    var entryId: String
    var content: String
    var imageHash: String?
    var createdAt: Int64
    var deleted: Bool
}

/// profile-assets 全集：一条腿交换的完整集合。解码容缺字段——旧版本
/// 发来的集合缺表情／评论字段时按空集解，头像缺失按空记录解，
/// 不因字段增减整包失败。
struct BearyProfileAssetsSet: Codable, Equatable {
    var avatar: BearyAvatarSyncRecord
    var emojis: [BearyEmojiSyncRecord]
    var comments: [BearyCommentSyncRecord]

    static let empty = BearyProfileAssetsSet(avatar: .empty, emojis: [], comments: [])

    init(avatar: BearyAvatarSyncRecord, emojis: [BearyEmojiSyncRecord], comments: [BearyCommentSyncRecord]) {
        self.avatar = avatar
        self.emojis = emojis
        self.comments = comments
    }

    private enum CodingKeys: String, CodingKey {
        case avatar, emojis, comments
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        avatar = try container.decodeIfPresent(BearyAvatarSyncRecord.self, forKey: .avatar) ?? .empty
        emojis = try container.decodeIfPresent([BearyEmojiSyncRecord].self, forKey: .emojis) ?? []
        comments = try container.decodeIfPresent([BearyCommentSyncRecord].self, forKey: .comments) ?? []
    }

    /// 表情库上限（与旧服务端库同值）：并集超限时确定性截断。
    static let emojiMaxCount = 100

    /// 全集合并：头像 LWW；表情按哈希并集（墓碑恒胜、addedAt 取大），
    /// 活条目超 emojiMaxCount 时按 addedAt 降序、hash 升序截前 100
    /// （保最新、淘汰最旧；墓碑不计数、永不截掉，防删过的表情被
    /// 旧设备复活）。被截掉的活条目若被旧设备再次带回，仍按同一
    /// 排序截掉，可见集全设备收敛。评论按 uuid 并集（墓碑恒胜）。
    /// 结果按 id 排序，保证两台设备合并出的集合逐字节一致、
    /// applyRemote 的变更判定稳定。
    static func merge(local: BearyProfileAssetsSet, remote: BearyProfileAssetsSet) -> BearyProfileAssetsSet {
        var emojiByHash: [String: BearyEmojiSyncRecord] = [:]
        for record in local.emojis + remote.emojis {
            if let existing = emojiByHash[record.hash] {
                emojiByHash[record.hash] = BearyEmojiSyncRecord(
                    hash: record.hash,
                    addedAt: max(existing.addedAt, record.addedAt),
                    deleted: existing.deleted || record.deleted)
            } else {
                emojiByHash[record.hash] = record
            }
        }
        var commentByUUID: [String: BearyCommentSyncRecord] = [:]
        for record in local.comments + remote.comments {
            if let existing = commentByUUID[record.uuid] {
                var winner = existing
                if record.deleted && !existing.deleted { winner = record }
                commentByUUID[record.uuid] = winner
            } else {
                commentByUUID[record.uuid] = record
            }
        }
        let live = emojiByHash.values.filter { !$0.deleted }
            .sorted { a, b in
                if a.addedAt != b.addedAt { return a.addedAt > b.addedAt }
                return a.hash < b.hash
            }
        let keptLive = Set(live.prefix(emojiMaxCount).map { $0.hash })
        let emojis = emojiByHash.values
            .filter { $0.deleted || keptLive.contains($0.hash) }
            .sorted { $0.hash < $1.hash }
        return BearyProfileAssetsSet(
            avatar: BearyAvatarSyncRecord.merge(local.avatar, remote.avatar),
            emojis: emojis,
            comments: commentByUUID.values.sorted { $0.uuid < $1.uuid })
    }

    /// 活表情（未删），最新在前：addedAt 降序、hash 升序破平局，
    /// 与合并截断同排序，选择器列表直接读它。
    var liveEmojis: [BearyEmojiSyncRecord] {
        emojis.filter { !$0.deleted }.sorted { a, b in
            if a.addedAt != b.addedAt { return a.addedAt > b.addedAt }
            return a.hash < b.hash
        }
    }

    /// 本集引用的全部媒体哈希（缺失字节补齐的清单来源）。
    var referencedHashes: [String] {
        var hashes: [String] = []
        if let hash = avatar.hash { hashes.append(hash) }
        hashes += emojis.filter { !$0.deleted }.map { $0.hash }
        hashes += comments.filter { !$0.deleted }.compactMap { $0.imageHash }
        return hashes
    }
}

// MARK: - 本地 store

/// profile-assets 本地状态：记录集按账号分桶存 UserDefaults（游客 -1
/// 桶，与收藏／日记本地桶同口径）；小资产字节存 Application Support
/// 持久目录（按哈希寻址，跨账号同字节只存一份，与媒体缓存同口径）。
enum BearyProfileAssetsStore {

    /// 记录集变更广播名（与收藏腿同款：原始字符串，App 侧观察者按名订阅）。
    static let changedName = Notification.Name("bearyProfileAssetsChanged")

    private static let deviceIdKey = "beary.v2.profileAssets.deviceId"

    /// 记录集读-改-写互斥：本地增删（后台队列）与同步腿 applyRemote
    /// （同步队列／LAN 入站）并发时不互相覆盖。postChanged 异步派发
    /// 主线程，锁内调用不死锁。
    private static let mutationLock = NSLock()

    static func key(accountId: Int) -> String {
        "beary.v2.profileAssets.\(accountId)"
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

    /// 该账号的记录集；无记录／损坏一律回空集（头像远古空记录），
    /// 不抛错、不覆盖——下一次 applyRemote／本地设置会重写整集。
    static func set(accountId: Int) -> BearyProfileAssetsSet {
        guard let data = UserDefaults.standard.data(forKey: key(accountId: accountId)),
              let decoded = try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: data) else {
            return .empty
        }
        return decoded
    }

    private static func save(_ set: BearyProfileAssetsSet, accountId: Int) {
        guard let data = try? JSONEncoder().encode(set) else { return }
        UserDefaults.standard.set(data, forKey: key(accountId: accountId))
    }

    private static func postChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: changedName, object: nil)
        }
    }

    /// 合并对端全集进本地（腿的收尾）：有变化才写盘＋广播。
    @discardableResult
    static func applyRemote(_ remote: BearyProfileAssetsSet, accountId: Int) -> Bool {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        let local = set(accountId: accountId)
        let merged = BearyProfileAssetsSet.merge(local: local, remote: remote)
        guard merged != local else { return false }
        save(merged, accountId: accountId)
        postChanged()
        return true
    }

    /// 本地设置头像：字节须先经 storeAssetData 落盘校验（先落盘、后建
    /// 记录，记录指向的字节本机恒在）。updatedAt 取当前毫秒；与现行
    /// 记录同哈希时仍刷新时间（用户明确重设即最新意图）。
    static func setAvatar(hash: String, accountId: Int, nowMs: Int64? = nil) {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        var current = set(accountId: accountId)
        current.avatar = BearyAvatarSyncRecord(
            hash: hash,
            updatedAt: nowMs ?? Int64(Date().timeIntervalSince1970 * 1000),
            deviceId: deviceId)
        save(current, accountId: accountId)
        postChanged()
    }

    /// 主动移除头像：写当前时间的空墓碑（现行 UI 无移除入口，本函数
    /// 只备结构与后续入口；字节不删，引用保留延迟回收与评论图同口径）。
    static func removeAvatar(accountId: Int, nowMs: Int64? = nil) {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        var current = set(accountId: accountId)
        current.avatar = BearyAvatarSyncRecord(
            hash: nil,
            updatedAt: nowMs ?? Int64(Date().timeIntervalSince1970 * 1000),
            deviceId: deviceId)
        save(current, accountId: accountId)
        postChanged()
    }

    /// 游客头像并入账号桶：账号记录仍是远古空、游客桶有真头像时，
    /// 把游客记录原样并入（updatedAt／deviceId 不变，LWW 语义不被
    /// 并入动作本身改写）；账号已有真记录或墓碑时不动（登录用户的
    /// 既有头像／移除意图优先）。与日记本地桶并入同口径。
    @discardableResult
    static func adoptGuestAvatarIfNeeded(accountId: Int) -> Bool {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard accountId != -1 else { return false }
        let account = set(accountId: accountId)
        guard account.avatar.isEmpty else { return false }
        let guest = set(accountId: -1)
        guard guest.avatar.hash != nil else { return false }
        var merged = account
        merged.avatar = guest.avatar
        save(merged, accountId: accountId)
        postChanged()
        return true
    }

    // MARK: 自定义表情库（切片 2）

    enum EmojiAddOutcome: Equatable {
        case added
        case alreadyAdded
        /// 该哈希删过（墓碑在）：墓碑恒胜，不复活。
        case tombstoned
        case full
    }

    /// 活表情哈希（最新在前），选择器列表的本地来源。
    static func liveEmojiHashes(accountId: Int) -> [String] {
        set(accountId: accountId).liveEmojis.map { $0.hash }
    }

    static func emojiRecord(hash: String, accountId: Int) -> BearyEmojiSyncRecord? {
        set(accountId: accountId).emojis.first { $0.hash == hash }
    }

    /// 添加表情：调用方须先经 storeAssetData 落盘校验字节（先落盘、
    /// 后建记录）。已在库回 alreadyAdded；墓碑在回 tombstoned；
    /// 活条目满 100 回 full（不自动淘汰用户已有的，旧服务端同口径）。
    @discardableResult
    static func addEmoji(hash: String, accountId: Int, nowMs: Int64? = nil) -> EmojiAddOutcome {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        var current = set(accountId: accountId)
        if let existing = current.emojis.first(where: { $0.hash == hash }) {
            return existing.deleted ? .tombstoned : .alreadyAdded
        }
        guard current.liveEmojis.count < BearyProfileAssetsSet.emojiMaxCount else {
            return .full
        }
        current.emojis.append(BearyEmojiSyncRecord(
            hash: hash,
            addedAt: nowMs ?? Int64(Date().timeIntervalSince1970 * 1000),
            deleted: false))
        current.emojis.sort { $0.hash < $1.hash }
        save(current, accountId: accountId)
        postChanged()
        return .added
    }

    /// 删除表情：写墓碑本地立即生效；字节不删（已发日记的 [gif:]
    /// 引用保留，延迟回收与评论图同口径）。本机无此记录时也写墓碑，
    /// 防对端旧记录同步回来复活。
    static func removeEmoji(hash: String, accountId: Int, nowMs: Int64? = nil) {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        var current = set(accountId: accountId)
        if let index = current.emojis.firstIndex(where: { $0.hash == hash }) {
            guard !current.emojis[index].deleted else { return }
            current.emojis[index].deleted = true
        } else {
            current.emojis.append(BearyEmojiSyncRecord(
                hash: hash,
                addedAt: nowMs ?? Int64(Date().timeIntervalSince1970 * 1000),
                deleted: true))
            current.emojis.sort { $0.hash < $1.hash }
        }
        save(current, accountId: accountId)
        postChanged()
    }

    /// 游客表情并入账号桶（仿 adoptGuestAvatarIfNeeded）：账号桶尚无
    /// 任何表情记录（活／墓碑皆无）且游客桶有记录时整集并入；
    /// 账号已有记录时不动（登录用户的既有库／删除意图优先）。
    @discardableResult
    static func adoptGuestEmojisIfNeeded(accountId: Int) -> Bool {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard accountId != -1 else { return false }
        let account = set(accountId: accountId)
        guard account.emojis.isEmpty else { return false }
        let guest = set(accountId: -1)
        guard !guest.emojis.isEmpty else { return false }
        var merged = account
        merged.emojis = guest.emojis
        save(merged, accountId: accountId)
        postChanged()
        return true
    }

    // MARK: 旧服务端表情库迁移映射

    private static func emojiMigrationMappingKey(accountId: Int) -> String {
        "beary.v2.profileAssets.migratedEmojis.\(accountId)"
    }

    /// 服务端 key -> 本地哈希映射（值为空串＝该 key 已在本机删除/
    /// 抑制，迁移不再下回）。防重复迁移与防删后复活都靠它。
    static func emojiMigrationMapping(accountId: Int) -> [String: String] {
        guard let data = UserDefaults.standard.data(forKey: emojiMigrationMappingKey(accountId: accountId)),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func recordEmojiMigration(serverKey: String, hash: String, accountId: Int) {
        var mapping = emojiMigrationMapping(accountId: accountId)
        mapping[serverKey] = hash
        if let data = try? JSONEncoder().encode(mapping) {
            UserDefaults.standard.set(data, forKey: emojiMigrationMappingKey(accountId: accountId))
        }
    }

    /// 待迁移的服务端 key：未映射的、去重保序（服务端列表最新在前，
    /// 迁移按此序赋 addedAt 保序）。已映射（含抑制空串）一律跳过。
    static func emojiMigrationPlan(serverKeys: [String], mapping: [String: String]) -> [String] {
        var seen = Set<String>()
        return serverKeys.filter { key in
            mapping[key] == nil && seen.insert(key).inserted
        }
    }

    // MARK: 字节（持久目录＋媒体缓存镜像）

    /// 小资产持久目录：Application Support/profile-assets。
    /// Caches 里的媒体缓存可被系统清，这里是唯一副本的家。
    static func persistentDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("profile-assets", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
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
    static func storeAssetData(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        let hash = BearyCrypto.sha256Hex(data)
        let url = persistentDirectory().appendingPathComponent(hash)
        // 已有同名文件但内容对不上（崩溃半文件／损坏）时原子重写
        // 修复，不让坏文件永久毒化内容寻址存储；对得上才跳过。
        let existingOK = (try? Data(contentsOf: url))
            .map { BearyCrypto.sha256Hex($0) == hash } ?? false
        if !existingOK {
            do {
                try data.write(to: url, options: [.atomic])
            } catch {
                return nil
            }
        }
        guard let readBack = try? Data(contentsOf: url),
              BearyCrypto.sha256Hex(readBack) == hash else {
            return nil
        }
        _ = BearyCloudKitSync.cacheMediaData(data)
        return hash
    }

    /// 收到的字节按期望哈希落盘：哈希对不上即丢弃（对端字节损坏／
    /// 串话时不污染本机），对上才走 storeAssetData。
    @discardableResult
    static func storeAssetData(_ data: Data, expectedHash: String) -> Bool {
        guard BearyCrypto.sha256Hex(data) == expectedHash else { return false }
        return storeAssetData(data) == expectedHash
    }

    /// 本机字节：持久目录优先；只有媒体缓存里有（旧路径落的）时
    /// 提升一份进持久目录再回（缓存被清后仍在）。
    static func assetData(forHash hash: String) -> Data? {
        if let url = persistentFileURL(forHash: hash),
           let data = try? Data(contentsOf: url) {
            return data
        }
        if let cached = BearyCloudKitSync.localMediaData(forKey: hash) {
            _ = storeAssetData(cached, expectedHash: hash)
            return cached
        }
        return nil
    }

    /// 本机是否有该哈希字节（持久目录或媒体缓存任一；只 stat 不读）。
    static func hasAssetData(forHash hash: String) -> Bool {
        if persistentFileURL(forHash: hash) != nil { return true }
        return BearyCloudKitSync.localMediaFileURL(forKey: hash) != nil
    }

    /// 头像字节（记录有哈希且本机有字节才回；未同步到回 nil，
    /// 显示侧走首字母占位）。
    static func avatarData(accountId: Int) -> Data? {
        guard let hash = set(accountId: accountId).avatar.hash else { return nil }
        return assetData(forHash: hash)
    }
}
