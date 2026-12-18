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
// 100 上限截断，见 BearyGIFLibrary）；切片 3 起评论集合正式启用
// （本地 notes store／墓碑／只留本机过滤，见本文件评论段与
// BearyCommentLocal 的旧服务端评论迁移）。
//
// 本文件进 App 与 BearyCoreTests 双 target（与 BearySyncTransport 同款）：
// 只碰 Foundation、UserDefaults、BearyCrypto、BearyCloudKitSync 的媒体
// 缓存静态口与 BearyEntrySyncStore.loadEntries（只留本机过滤读盘，
// 与收藏 syncRecords 同款），均在测试 target 清单内；
// 不碰 SessionManager／UIKit／BearyGIFLibrary（通知名走字面量）。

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
        guard !selectedText.isEmpty, ns.length > 0 else { return nil }
        let paragraphs = Self.paragraphRanges(in: ns)
        let selectedLength = (selectedText as NSString).length

        // ① 同指纹段（多段同指纹取离原段序最近者）内偏移直达。
        let fingerprintMatches = paragraphs.enumerated().filter {
            Self.fingerprint(of: ns.substring(with: $0.element)) == paragraphFingerprint
        }
        if let match = fingerprintMatches.min(by: {
            abs($0.offset - paragraphIndex) < abs($1.offset - paragraphIndex)
        }) {
            let candidate = NSRange(
                location: match.element.location + startOffset, length: selectedLength)
            if candidate.location + candidate.length <= ns.length,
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
            score -= abs(paragraphIndexOfFound - paragraphIndex)
            if best == nil || score > best!.score {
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
/// 与头像／表情同口径）；删评论不删字节（引用保留延迟回收）。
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
                commentByUUID[record.uuid] = BearyCommentSyncRecord.merge(existing, record)
            } else {
                // 单边墓碑也剥离正文：旧版本／对端若带正文的墓碑
                // 同步过来，本地不留已删内容。
                commentByUUID[record.uuid] = record.deleted
                    ? BearyCommentSyncRecord.merge(record, record)
                    : record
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

    /// 某篇的活评论，旧到新（createdAt 升序、uuid 升序破平局，
    /// 与旧服务端列表序一致，详情页直接读它）。
    func liveComments(entryId: String) -> [BearyCommentSyncRecord] {
        comments.filter { !$0.deleted && $0.entryId == entryId }
            .sorted { a, b in
                if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                return a.uuid < b.uuid
            }
    }

    /// 活评论引用的图哈希（去重、排序，字节补齐清单用）。
    var liveCommentImageHashes: [String] {
        Array(Set(comments.filter { !$0.deleted }.compactMap { $0.imageHash })).sorted()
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
    /// （头像＋表情＋评论记录）从 UserDefaults 读出再 JSON 解码一遍，
    /// slug 缓存被解码抵消。缓存以原始字节校验：字节未变直接回
    /// 上次解码结果（值类型 COW 拷贝），字节变了才重解码；外部
    /// 直写/清掉该 key（测试、清数据）字节对不上自动失效，不钉死
    /// 旧集。save 同步更新缓存，本进程写入不回读。独立锁：set()
    /// 常在 mutationLock 内被调用，不能共用同一把非递归锁；
    /// 锁序恒 mutationLock -> cacheLock，set() 只取 cacheLock。
    private static var cachedSetData: Data?
    private static var cachedSet: BearyProfileAssetsSet?
    private static let cacheLock = NSLock()

    /// 该账号的记录集；无记录／损坏一律回空集（头像远古空记录），
    /// 不抛错、不覆盖——下一次 applyRemote／本地设置会重写整集。
    static func set(accountId: Int) -> BearyProfileAssetsSet {
        let data = UserDefaults.standard.data(forKey: key(accountId: accountId))
        cacheLock.lock()
        if data == cachedSetData, let cached = cachedSet {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        guard let data,
              let decoded = try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: data) else {
            cacheLock.lock()
            cachedSetData = data
            cachedSet = .empty
            cacheLock.unlock()
            return .empty
        }
        cacheLock.lock()
        // 并发下后写者胜：只缓存与本次字节对应的结果，字节已被
        // save 换掉时下次调用校验对不上会重解码，不会读到错集。
        if cachedSetData == nil || cachedSetData == data {
            cachedSetData = data
            cachedSet = decoded
        }
        cacheLock.unlock()
        return decoded
    }

    private static func save(_ set: BearyProfileAssetsSet, accountId: Int) {
        guard let data = try? JSONEncoder().encode(set) else { return }
        UserDefaults.standard.set(data, forKey: key(accountId: accountId))
        cacheLock.lock()
        cachedSetData = data
        cachedSet = set
        cacheLock.unlock()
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

    /// 游客头像并入账号桶：按头像 LWW 恒并（updatedAt 新者胜，
    /// 与集合 merge 同裁决）——旧口径账号已有记录就整条漏并，
    /// 游客期新设的头像登录后消失。账号墓碑更新时仍压过游客
    /// 旧头像，移除意图不被复活。游客原件保留，再登录去重。
    @discardableResult
    static func adoptGuestAvatarIfNeeded(accountId: Int) -> Bool {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard accountId != -1 else { return false }
        let account = set(accountId: accountId)
        let guest = set(accountId: -1)
        guard !guest.avatar.isEmpty else { return false }
        var merged = account
        merged.avatar = BearyAvatarSyncRecord.merge(account.avatar, guest.avatar)
        guard merged != account else { return false }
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

    /// 游客表情并入账号桶：按哈希并集恒并（墓碑恒胜、100 上限
    /// 截断与集合 merge 同口径）——旧口径账号已有任一记录就
    /// 整集漏并，游客期收藏的表情登录后消失。游客原件保留，
    /// 再登录并集去重。
    @discardableResult
    static func adoptGuestEmojisIfNeeded(accountId: Int) -> Bool {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard accountId != -1 else { return false }
        let guest = set(accountId: -1)
        guard !guest.emojis.isEmpty else { return false }
        let account = set(accountId: accountId)
        var guestSet = BearyProfileAssetsSet.empty
        guestSet.emojis = guest.emojis
        // 只并表情子集：头像走 adoptGuestAvatarIfNeeded 的 LWW，
        // 评论走 adoptGuestCommentsIfNeeded，不在此顺带改动。
        var merged = BearyProfileAssetsSet.merge(local: account, remote: guestSet)
        merged.avatar = account.avatar
        merged.comments = account.comments
        guard merged != account else { return false }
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

    // MARK: 评论（切片 3）

    /// 示例日记 id（与 BearyEntrySyncStore.sampleEntryIds 同值；
    /// 本文件不引该符号以免耦合，改示例 id 时三处同步改）：
    /// 示例篇评论不并入账号、不外发。
    static let sampleEntryIds: Set<String> = ["sample-1", "sample-2", "sample-3"]

    /// 评论正文上限（与输入框／旧服务端同值）。
    static let commentMaxContentCount = 5000

    /// 某篇活评论（旧到新），详情页评论区的本地来源。
    static func liveComments(entryId: String, accountId: Int) -> [BearyCommentSyncRecord] {
        set(accountId: accountId).liveComments(entryId: entryId)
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
        mutationLock.lock()
        defer { mutationLock.unlock() }
        var current = set(accountId: accountId)
        let recordUUID = uuid ?? UUID().uuidString
        if let existing = current.comments.first(where: { $0.uuid == recordUUID }) {
            return existing
        }
        let record = BearyCommentSyncRecord(
            uuid: recordUUID, entryId: entryId, content: content,
            imageHash: imageHash,
            createdAt: createdAtMs ?? Int64(Date().timeIntervalSince1970 * 1000),
            deleted: false, anchor: anchor)
        current.comments.append(record)
        current.comments.sort { $0.uuid < $1.uuid }
        save(current, accountId: accountId)
        postChanged()
        return record
    }

    /// 删除评论：写墓碑本地立即生效，正文与图哈希剥离、字节不删
    /// （引用保留延迟回收）。本机无此记录时也写墓碑（entryId 由
    /// 调用方给），防对端旧正文同步回来复活。
    static func removeComment(uuid: String, entryId: String, accountId: Int, createdAtMs: Int64 = 0) {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        var current = set(accountId: accountId)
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
        save(current, accountId: accountId)
        postChanged()
    }

    /// 撤销删除（窗口内）：把 UI 持有的原记录写回活态。墓碑若已
    /// 同步到对端，对端墓碑在下轮合并恒胜、评论仍会删掉——调用方
    /// 因此延迟踢同步腿到撤销窗口之后（见详情页评论区），窗口内
    /// 撤销在墓碑外发前完成即真正撤销。
    static func restoreComment(_ record: BearyCommentSyncRecord, accountId: Int) {
        guard !record.deleted else { return }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        var current = set(accountId: accountId)
        if let index = current.comments.firstIndex(where: { $0.uuid == record.uuid }) {
            guard current.comments[index].deleted else { return }
            current.comments[index] = record
        } else {
            current.comments.append(record)
            current.comments.sort { $0.uuid < $1.uuid }
        }
        save(current, accountId: accountId)
        postChanged()
    }

    /// 游客评论并入账号桶：与头像／表情「账号空才并」不同，评论
    /// 按 uuid 并集恒并（游客篇登录并入后 id 不变，评论随篇走；
    /// 账号已有评论不挡游客评论，墓碑在并集中恒胜不复活）。
    /// 示例篇评论不并。游客桶原件保留（退出后游客态仍在，
    /// 再登录并集去重）。
    @discardableResult
    static func adoptGuestCommentsIfNeeded(accountId: Int) -> Bool {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard accountId != -1 else { return false }
        let guest = set(accountId: -1)
        let guestComments = guest.comments.filter { !sampleEntryIds.contains($0.entryId) }
        guard !guestComments.isEmpty else { return false }
        let account = set(accountId: accountId)
        var guestSet = BearyProfileAssetsSet.empty
        guestSet.comments = guestComments
        let merged = BearyProfileAssetsSet.merge(local: account, remote: guestSet)
        guard merged != account else { return false }
        save(merged, accountId: accountId)
        postChanged()
        return true
    }

    /// 单桶迁移：存量账号 profile-assets 整集（头像/表情/评论）并入单桶，
    /// 源键不删。示例篇评论不并。
    @discardableResult
    static func mergeLegacySet(from sourceAccountId: Int) -> Bool {
        if sourceAccountId == -1 { return true }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard let data = UserDefaults.standard.data(forKey: "beary.v2.profileAssets.\(sourceAccountId)") else { return true }
        guard var source = try? JSONDecoder().decode(BearyProfileAssetsSet.self, from: data) else { return false }
        source.comments.removeAll { sampleEntryIds.contains($0.entryId) }
        let local = set(accountId: -1)
        let merged = BearyProfileAssetsSet.merge(local: local, remote: source)
        if merged != local {
            save(merged, accountId: -1)
            postChanged()
        }
        return true
    }

    /// 外发同步集：本地全集滤掉只留本机篇的评论（仿收藏
    /// syncRecords 的 deviceOnly 过滤——只留本机篇不产生同步
    /// 内容，其评论不出本机，本地仍可写可读）。本地找不到的篇
    /// （尚未同步到本机／已删）照发，对端存下、详情打开即显；
    /// 读盘损坏（loadEntries 回 nil）fail-closed：本轮评论一条
    /// 不发（头像／表情照走），不拿猜测的过滤结果外泄。示例篇
    /// 评论恒不发。暗格篇评论照常同步（暗格日记本身默认随
    /// iCloud／LAN／WebDAV 同步，收藏记录同口径；只留本机是
    /// 独立开关，打开才滤）。调用方须在同步／后台队列
    /// （loadEntries 同步读盘）。
    static func syncSet(accountId: Int) -> BearyProfileAssetsSet {
        var result = set(accountId: accountId)
        result.comments.removeAll { sampleEntryIds.contains($0.entryId) }
        guard !result.comments.isEmpty else { return result }
        let ids = Set(result.comments.map { $0.entryId })
        guard let entries = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: ids) else {
            result.comments = []
            return result
        }
        let deviceOnlyIds = Set(entries.filter { $0.isDeviceOnly }.compactMap { $0.id })
        guard !deviceOnlyIds.isEmpty else { return result }
        result.comments.removeAll { deviceOnlyIds.contains($0.entryId) }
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
    static func commentMigrationMapping(accountId: Int) -> [String: String] {
        guard let data = UserDefaults.standard.data(forKey: commentMigrationMappingKey(accountId: accountId)),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func recordCommentMigration(serverNoteId: Int, uuid: String, accountId: Int) {
        var mapping = commentMigrationMapping(accountId: accountId)
        mapping[String(serverNoteId)] = uuid
        if let data = try? JSONEncoder().encode(mapping) {
            UserDefaults.standard.set(data, forKey: commentMigrationMappingKey(accountId: accountId))
        }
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
    static func commentMigratedEntryIds(accountId: Int) -> Set<String> {
        guard let data = UserDefaults.standard.data(forKey: commentMigratedEntriesKey(accountId: accountId)),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(decoded)
    }

    static func markCommentEntryMigrated(entryId: String, accountId: Int) {
        var ids = commentMigratedEntryIds(accountId: accountId)
        guard ids.insert(entryId).inserted else { return }
        if let data = try? JSONEncoder().encode(Array(ids).sorted()) {
            UserDefaults.standard.set(data, forKey: commentMigratedEntriesKey(accountId: accountId))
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
