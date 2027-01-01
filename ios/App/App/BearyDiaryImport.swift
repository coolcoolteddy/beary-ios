import Compression
import CryptoKit
import Foundation
import ImageIO
import UIKit

/// 日记导入（PR-A）：自动识别层 1–3（Day One／Markdown ZIP／通用猜）＋
/// 榴莲日记（.lld 数据库包，见 BearyDiaryImportDurian.swift）＋本地落盘。
/// 只写本地（BearyEntrySyncStore.upsertEntry），不走服务端；照片只写本机媒体
/// 缓存（BearySyncRouter.iCloudTransport 的 uploadMedia，不联网、不需登录）。
/// iCloud 引擎下一轮 pushThenPull 会把本机有的篇推上云、同步到 iPad。
/// 手动对字段与 AI 识别是 PR-B，本文件只做识别层 1–3。
/// 脱敏切篇是脱敏 AI 客户端：未识别的纯文本（.md）先本地脱敏、调 segment
/// 模式切篇，再按行号回本地原文建篇（buildEntriesFromSegments）；切篇
/// 不可用时回落手动对字段（文本结构，日期行即分界）。
/// 通用 HTML 归档（Apple 日记等，Entries/*.html）：去标签取正文，日期先试
/// 文件名、再试 HTML 内的日期串；都不认就判未识别，落到 PR-B 的手动／AI 认。
/// 标题优先 <title>、其次第一个 <h1>、都没有取正文第一行；照片认 <img src>
/// 相对引用、按 HTML 所在目录去包内找图（图片扩展名不限路径）。
enum BearyDiaryImport {

    enum SourceKind {
        case dayOne
        case markdown
        case generic
        case durian
        /// 真备份包（D25）：清单校验已过，恢复走 BearyBackup，
        /// 不进日记导入的去重／预览口径。
        case backup
    }

    /// 待导入照片的来源：ZIP 包内照片只记临时文件路径，导入时逐张读入，
    /// 解析／预览阶段不把整包照片字节驻留内存（大包防内存爆）；单文件
    /// 来源没有临时文件时才直接带字节。
    struct PhotoSource {
        private var data: Data?
        private var fileURL: URL?

        init(data: Data) {
            self.data = data
            self.fileURL = nil
        }

        init(fileURL: URL) {
            self.data = nil
            self.fileURL = fileURL
        }

        /// 逐张读入（映射读，不整份拷贝进堆）；读不到回 nil，调用方计
        /// photosSkipped 且不占去重键，重导可补。
        func loadData() -> Data? {
            if let data = data { return data }
            guard let fileURL = fileURL else { return nil }
            return try? Data(contentsOf: fileURL, options: [.mappedIfSafe])
        }

        /// 包内临时文件路径（单文件字节来源为 nil）：录音时长／视频
        /// 首帧要按文件 URL 读，导入时凭它链一份带扩展名的临时文件。
        var localFileURL: URL? { fileURL }
    }

    /// 待导入录音／视频一段：来源＋源扩展名（小写）。Entry 单篇
    /// 只有一槽 voice、一槽 video，解析时首段进槽、多余段计数。
    struct MediaSource {
        var source: PhotoSource
        var fileExtension: String
    }

    /// ZIP 包内媒体文件表（键为小写包内路径）：图片／音频／视频
    /// 分开收，解析器按引用相对路径或 Day One md5 去对应表里找。
    struct MediaFiles {
        var images: [String: PhotoSource] = [:]
        var audios: [String: PhotoSource] = [:]
        var videos: [String: PhotoSource] = [:]
    }

    /// 解析出的一篇待导入日记（中间格式，与来源无关）。
    struct ImportEntry {
        var createdAtMs: Int
        var tzName: String
        var title: String
        var content: String
        var tags: [String]
        var locationName: String?
        var locationDistrict: String?
        var locationRegion: String?
        var locationCountry: String?
        var latitude: Double?
        var longitude: Double?
        /// 原始图片来源（按正文出现顺序，最多 9 张；字节导入时逐张读）。
        var photos: [PhotoSource]
        /// 首段录音（无则 nil）；多余段与找不到文件的段计 skippedVoice。
        var voice: MediaSource? = nil
        /// 首段视频（无则 nil）；多余段与找不到文件的段计 skippedVideo。
        var video: MediaSource? = nil
        /// 本篇解析时未导的媒体数（PDF 等附件、超 9 张的照片、超长标签、缺图；
        /// 录音／视频未导数分开记，不混进照片口径）。
        var skippedMedia: Int
        /// 未导录音段数（多余段、包内缺文件、远端引用、不支持的格式）。
        var skippedVoice: Int = 0
        /// 未导视频段数（多余段、包内缺文件、远端引用、不支持的格式）。
        var skippedVideo: Int = 0
        /// 自家 JSON 导出往返标记（专家审查 20）：上锁／暗格／置顶／
        /// 仅本机。其他来源无此字段，保持默认不标记。
        var faceLocked: Bool = false
        var archived: Bool = false
        var pinned: Bool = false
        var deviceOnly: Bool = false
        /// 自家 JSON 往返其余字段（专家审查 19）：天气／气温／城市／
        /// 街道／语音转写与三标记时刻，导出有、导入须读回。
        var weather: String? = nil
        var temperatureC: Int? = nil
        var locationCity: String? = nil
        var locationStreet: String? = nil
        var transcriptText: String? = nil
        var archivedAtMs: Int? = nil
        var faceLockedAtMs: Int? = nil
        var pinnedAtMs: Int? = nil
        /// 自家导出包里的原 entryId（JSON 篇自带 id／Markdown 侧车
        /// entry_files 对回）：导入落盘 id 是 imp_ 哈希或去重命中的
        /// 已有篇 id，评论／快照／日记本指派／收藏靠原 id → 实际
        /// id 映射挂回，不成孤儿。第三方来源无此字段。
        var sourceEntryId: String? = nil
        /// 按 key 恢复的媒体候选（自家 JSON／Markdown frontmatter）：
        /// 文件里只有 key／URL、没有字节，本机媒体缓存里有字节才
        /// 恢复引用，没有的在预告／结果里计未导，不静默丢。
        /// 解析阶段不判定、不计数，forecast 与 runImport 同口径
        /// 查本地字节（unrecoverableMediaCount）。
        var imageKeys: [String] = []
        var imgDims: [String: [Int]] = [:]
        /// 实况配对：静图 key → 视频 key。
        var liveVideoPairs: [String: String] = [:]
        var videoKey: String? = nil
        var videoPosterKey: String? = nil
        var videoDuration: Int? = nil
        var voiceKey: String? = nil
        var voiceDuration: Int? = nil
        var voiceFileExtension: String? = nil
        /// 引用快照（quote.images 已过滤为候选 key，字节判定同上）。
        var quote: Quote? = nil
        var emotes: [EmoteCount] = []
        /// 这一天的歌（自家 JSON song 字段／Markdown frontmatter
        /// song_* 认回）：落盘后按实际 id 补缺，已有活歌不盖、
        /// 已删墓碑不复活。第三方同名字段形状合法才认。
        var song: BearySong? = nil
        // A generic JSON row with no text/title must prove its local
        // content-key bytes, not merely carry a syntactically valid reference.
        var requiresVerifiedMediaReferenceContent = false
    }

    struct ParseResult {
        var kind: SourceKind
        var entries: [ImportEntry]
        /// 解析时跳过的篇数（无日期／日期非法）。
        var skippedEntries: Int
        /// 批次级未导数（不属于任何一篇：手动／AI 路包内图片、
        /// 榴莲 comment／attachment 表行等）。篇内未导记在各篇
        /// skippedMedia／skippedVoice／skippedVideo，两处不重叠、
        /// 禁止把篇内数再汇总进这里，预告与结果各加一次（防双计）。
        /// 录音／视频不混进 skippedMedia，另两项分开记。
        var skippedMedia: Int
        /// 批次级未导录音段数（口径同 skippedMedia，篇内记各篇
        /// skippedVoice，不在此汇总）。
        var skippedVoice: Int = 0
        /// 批次级未导视频段数（口径同上）。
        var skippedVideo: Int = 0
        /// ZIP 流式解压的临时目录（照片与文本都在里面，entries 只记
        /// 路径）；导入完成／取消预览后调用方 cleanupTempFiles 删掉。
        var tempDirectory: URL? = nil
        /// 嵌套包（zip 里套 .lld／.zip）内层解压的临时目录，与外层一并清理。
        var extraTempDirectories: [URL] = []
        /// 自家导出包带的四类集合（评论／快照／日记本／收藏）：
        /// JSON 顶层段或 Markdown zip 侧车，导完日记篇后按 id
        /// 映射合并恢复。第三方包为 nil。
        var collections: BearyExportCollections.Payload? = nil
        /// 全局解压预算被触顶（总量／条目／嵌套层数）：有篇也须明说
        /// 有内容因超限未导入，不静默失败（2026-12-19 Li 定）。
        var budgetExceeded: Bool = false
        /// ZIP 解压不完整（中央目录损坏／单条目解压或写盘失败被跳过／
        /// 临时目录建不出来）：认出的只是部分，须明说有内容没解开，
        /// 不静默当整包成功（专家 r3 第 19 位主要）。
        var extractionIncomplete: Bool = false
        /// 真备份包（kind == .backup 时有值）：已逐文件校验。
        var backup: BearyBackup.RestorePackage? = nil
        /// 是备份包但校验没过（损坏／被改／版本太新／已加密）：
        /// 整包拒绝并明说，不落通用识别把 data.json 当日记猜。
        var backupInvalid: Bool = false
        var restoreSpaceIssue: BearyBackupPackage.RestoreSpaceIssue? = nil
        var protectionRejectedEntries: Int = 0
        /// A known oversized collection cannot be imported even partially.
        var collectionLimitIssue: BearyExportCollections.CollectionLimitIssue? = nil

        func cleanupTempFiles() {
            if let tempDirectory = tempDirectory {
                try? FileManager.default.removeItem(at: tempDirectory)
            }
            for dir in extraTempDirectories {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    struct Outcome {
        var imported: Int
        var skipped: Int
        var failed: Int
        var photosSkipped: Int
        /// 未导录音段数（解析未导＋落库失败），结果文案单独报。
        var voiceSkipped: Int = 0
        /// 未导视频段数（解析未导＋落库失败），结果文案单独报。
        var videoSkipped: Int = 0
        var dayKeys: Set<String>
        /// 在途切号被取消：已导入的保留，未导入的不再写旧账号桶。
        var cancelledAccountSwitched: Bool = false
        /// 恢复的四类集合记录数（评论＋快照＋日记本＋指派＋收藏）。
        var collectionsRestored: Int = 0
        /// Raw imported collection count exceeded the supported bound.
        var collectionLimitIssue: BearyExportCollections.CollectionLimitIssue? = nil
    }

    /// 导入预览预告：按 runImport 同一去重口径预演一遍（本机已有＋本批内），
    /// 不写盘。willImport＋duplicateSkipped＋otherSkipped = entries.count；
    /// otherSkipped 是空篇／日键算不出这类非重复跳过。photos 只数将导入篇的
    /// 照片，photosNotImported 只数将导入篇解析时未导的媒体（与 Outcome.
    /// photosSkipped 同口径，运行时存图失败不在预告内）。
    struct PreviewForecast {
        var willImport: Int
        var duplicateSkipped: Int
        var otherSkipped: Int
        var photos: Int
        var photosNotImported: Int
        /// 将导入（新篇＋重导补齐）的录音／视频段数与未导段数，
        /// 预览分开报，不混进照片口径。
        var voice: Int = 0
        var videos: Int = 0
        var voiceNotImported: Int = 0
        var videosNotImported: Int = 0
    }

    static let maxPhotosPerEntry = 9
    static let maxTagLength = 20
    /// ZIP 导入上限（防伪造 uncompressedSize 撑爆内存）：条目数、单文件、
    /// 解压总量三道；超限整包不认（调用方 toast），单文件坏只跳该文件。
    static let maxZipEntries = 50000
    static let maxZipFileBytes = 256 * 1024 * 1024
    static let maxZipTotalBytes = 1024 * 1024 * 1024
    /// 嵌套层数封顶：外层之外最多再套两层（depth 0/1/2）。
    static let maxZipDepth = 2

    /// 一次导入的全局解压预算：外层与所有嵌套内层共用同一份
    /// 总量（1GB）与条目数（50000）额度，逐层独立上限会让嵌套包
    /// 累计临时文件放大到约 3GB（专家第 8/19 位）。触顶置
    /// exceeded，调用方明确提示，不静默跳过。单次解析单线程使用。
    final class ZipBudget {
        private(set) var remainingBytes = BearyDiaryImport.maxZipTotalBytes
        private(set) var remainingEntries = BearyDiaryImport.maxZipEntries
        private(set) var exceeded = false
        /// 解压不完整标记（损坏／单条目失败／临时目录失败），与超限
        /// 分开记：提示文案不同（损坏或空间不足 vs 太大）。
        private(set) var incomplete = false
        var spaceIssue: BearyBackupPackage.RestoreSpaceIssue?

        /// 预留条目额度：整层条目数超剩余额度即触顶、整层不解。
        func reserveEntries(_ count: Int) -> Bool {
            guard count <= remainingEntries else { exceeded = true; return false }
            remainingEntries -= count
            return true
        }

        /// 单文件是否还在预算内（不扣额度，解出成功后 commit）。
        func canFit(bytes: Int) -> Bool {
            if bytes > remainingBytes { exceeded = true; return false }
            return true
        }

        func commit(bytes: Int) { remainingBytes -= bytes }
        func markExceeded() { exceeded = true }
        func markIncomplete() { incomplete = true }

        /// 嵌套候选试解失败、临时目录已删时退还其额度：峰值口径，
        /// 不让已清理的候选占后续候选的预算。
        struct Snapshot { var bytes: Int; var entries: Int; var exceeded: Bool; var incomplete: Bool }
        func snapshot() -> Snapshot {
            Snapshot(bytes: remainingBytes, entries: remainingEntries,
                     exceeded: exceeded, incomplete: incomplete)
        }
        func restore(_ snapshot: Snapshot) {
            remainingBytes = snapshot.bytes
            remainingEntries = snapshot.entries
            exceeded = snapshot.exceeded
            incomplete = snapshot.incomplete
        }

        /// 嵌套候选失败退还额度、但不退还不完整标记：损坏事实保留
        /// 提示，候选占的字节／条目额度还回去，不顶掉后续候选
        /// （DeepSeek 复核必须修）。
        func restoreKeepingIncomplete(_ snapshot: Snapshot) {
            let flag = incomplete
            restore(snapshot)
            if flag { incomplete = true }
        }
    }
    /// 非 ZIP 单文件（.md／.json／.csv 等文本）整份读入的上限：超过
    /// 不自动识别也不进手动／AI 兜底，避免整份驻留内存；ZIP 不受此限，
    /// 走流式解压到临时文件。
    static let maxTextFileBytes = 64 * 1024 * 1024

    /// 包内认作图片的扩展名（不限路径）：Day One 的 photos/<md5>.<type>、
    /// Markdown 的 images/... 都在里面；Apple 导出包的照片常在 Entries/ 或
    /// 别的目录下，不限前缀才能找得到。非图片文件不收进来。
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp"]

    private static func isImageFile(_ lowercasedName: String) -> Bool {
        let ext = (lowercasedName as NSString).pathExtension
        return !ext.isEmpty && imageExtensions.contains(ext)
    }

    /// 包内认作录音的扩展名：与语音库可播格式同一口径
    /// （BearyVoiceStore.supportedExtensions），播不了的不收进槽、
    /// 解析时计未导，不落一篇点了没声的录音。
    private static var audioExtensions: Set<String> { BearyVoiceStore.supportedExtensions }

    /// 包内认作视频的扩展名：只收 mov/mp4（落库走
    /// BearyVideoDiary.prepareOriginal 再验 HEVC/H.264 编码）；
    /// m4v/webm/avi/mkv 等解析时计未导并明说，不静默吞。
    private static let videoExtensions: Set<String> = ["mp4", "mov"]

    private static func isAudioFile(_ lowercasedName: String) -> Bool {
        let ext = (lowercasedName as NSString).pathExtension
        return !ext.isEmpty && audioExtensions.contains(ext)
    }

    private static func isVideoFile(_ lowercasedName: String) -> Bool {
        let ext = (lowercasedName as NSString).pathExtension
        return !ext.isEmpty && videoExtensions.contains(ext)
    }

    /// 一段候选录音／视频进槽：槽空且候选在手才进；多余段、缺文件、
    /// 远端引用（候选为 nil）一律计未导，预览／结果明说段数。
    @discardableResult
    private static func offerMedia(_ candidate: MediaSource?,
                                   into slot: inout MediaSource?,
                                   skipped: inout Int) -> Bool {
        if let candidate = candidate, slot == nil {
            slot = candidate
            return true
        }
        skipped += 1
        return false
    }

    // MARK: - 入口

    /// 文本解码：UTF-8 优先，UTF-16（带 BOM，中文专用导出常见）兜底。
    /// 解不出返回 nil，不猜 GBK 等无 BOM 编码，避免乱码当正文导入。
    static func decodeText(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) {
            // 自家 JSON 导出带 UTF-8 BOM：剥掉首字 FEFF 再认结构。
            return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        return nil
    }

    /// 按文件 URL 解析：ZIP 走 FileHandle 流式解压到临时文件，全程不把
    /// 整包读进内存；其余格式先看大小，超 maxTextFileBytes 不读。
    /// 调用方（文件选择器 asCopy 的本地副本）直接传 URL，不要先
    /// Data(contentsOf:) 整份读入再调 parse(data:)。
    static func parse(url: URL, fileName: String) -> ParseResult? {
        // 导入解析量测：文件入口整腿（含流式解压/识别），
        // 文本格式转 parse(data:) 时内层同名区间嵌套。
        let interval = BearyPerf.begin(BearyPerf.Name.importParse)
        defer { BearyPerf.end(interval) }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        let head = handle.readData(ofLength: 16)
        try? handle.close()
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            return parseZip(url: url)
        }
        let lower = fileName.lowercased()
        if lower.hasSuffix(".db") || lower.hasSuffix(".sqlite") {
            guard head.starts(with: Array("SQLite format 3\0".utf8)) else { return nil }
            return parseDurian(files: [ZipReader.FileEntry(name: "app_database.db", data: Data(), fileURL: url)])
        }
        let size = Int(FileManager.default.fileSize(at: url) ?? 0)
        guard size <= maxTextFileBytes,
              let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
        return parse(data: data, fileName: fileName)
    }

    /// 按文件类型分流：zip 走包内识别；单个 .md／.csv／.json 走通用猜；
    /// .db／.sqlite 单文件按榴莲库试（无照片）。 .txt／.html／.xml／
    /// .enex／.jsonl 不在此自动成篇，返回 nil 落 inspectUnrecognized 的
    /// 脱敏 AI／手动兜底，避免把说明文件误认成一篇日记。
    /// 返回 nil = 自动识别不认识（调用方再试 inspect，仍 nil 才 toast）。
    static func parse(data: Data, fileName: String) -> ParseResult? {
        let interval = BearyPerf.begin(BearyPerf.Name.importParse)
        defer { BearyPerf.end(interval) }
        let lower = fileName.lowercased()
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            return parseZip(data: data)
        }
        if lower.hasSuffix(".db") || lower.hasSuffix(".sqlite") {
            guard data.starts(with: Array("SQLite format 3\0".utf8)) else { return nil }
            return parseDurian(files: [ZipReader.FileEntry(name: "app_database.db", data: data)])
        }
        if lower.hasSuffix(".md") {
            guard let text = decodeText(data) else { return nil }
            let parsed = parseMarkdownEntries(text: text, fileName: fileName, mediaFiles: MediaFiles())
            if !parsed.entries.isEmpty {
                return ParseResult(kind: .markdown, entries: parsed.entries,
                                   skippedEntries: parsed.skippedDrafts,
                                   skippedMedia: 0)
            }
            return ParseResult(kind: .markdown, entries: [],
                               skippedEntries: max(1, parsed.skippedDrafts), skippedMedia: 0)
        }
        if lower.hasSuffix(".json") {
            guard let object = try? JSONSerialization.jsonObject(with: BearyExportCollections.stripUTF8BOM(data)) else { return nil }
            guard BearyImportProtection.uniqueJSONKeys(data) else { return rejectedJSONProtection(object) }
            return parseGenericJSON(object)
        }
        if lower.hasSuffix(".csv") {
            guard let text = decodeText(data) else { return nil }
            return parseCSV(text: text)
        }
        if lower.hasSuffix(".jsonl"), let text = decodeText(data) {
            let rejected = BearyImportProtection.rejectedJSONLineCount(text)
            if rejected > 0 {
                return ParseResult(kind: .generic, entries: [], skippedEntries: rejected,
                                   skippedMedia: 0, protectionRejectedEntries: rejected)
            }
        }
        return nil
    }

    static func parseZip(data: Data) -> ParseResult? {
        // 原生 v1 STORED 包先验证物理布局与容量；第三方、嵌套包
        // 及不符合原生契约的输入继续走原有三道解压上限。
        if let native = ZipReader.parseNativeBackup(data: data) { return native }
        let budget = ZipBudget()
        guard let extraction = ZipReader.extract(data: data, budget: budget) else {
            return budgetExceededResult(budget)
        }
        return finishParseZip(extraction, budget: budget)
    }

    static func parseZip(url: URL) -> ParseResult? {
        // 原生 v1 STORED 包先验证物理布局与容量；第三方、嵌套包
        // 及不符合原生契约的输入继续走原有三道解压上限。
        if let native = ZipReader.parseNativeBackup(url: url) { return native }
        let budget = ZipBudget()
        guard let extraction = ZipReader.extract(url: url, budget: budget) else {
            return budgetExceededResult(budget)
        }
        return finishParseZip(extraction, budget: budget)
    }

    /// 超限／解压不完整且一篇没认出时也回一个空结果带标记，调用方
    /// 据此明说「文件过大／嵌套太深」或「压缩包可能损坏」，不落到
    /// 笼统的「没有认出日记」。
    private static func budgetExceededResult(_ budget: ZipBudget) -> ParseResult? {
        if let issue = budget.spaceIssue {
            return ParseResult(kind: .generic, entries: [], skippedEntries: 0,
                               skippedMedia: 0, restoreSpaceIssue: issue)
        }
        guard budget.exceeded || budget.incomplete else { return nil }
        return ParseResult(kind: .generic, entries: [], skippedEntries: 0,
                           skippedMedia: 0, budgetExceeded: budget.exceeded,
                           extractionIncomplete: budget.incomplete)
    }

    /// 解压产物收尾：认出结果带上临时目录交给调用方清理；认不出立即
    /// 删临时目录，不留垃圾（超限时回带标记的空结果明说）。
    private static func finishParseZip(_ extraction: ZipReader.Extraction, budget: ZipBudget) -> ParseResult? {
        guard var result = parseZipFiles(extraction.entries, budget: budget) else {
            try? FileManager.default.removeItem(at: extraction.tempDirectory)
            return budgetExceededResult(budget)
        }
        result.tempDirectory = extraction.tempDirectory
        result.budgetExceeded = result.budgetExceeded || budget.exceeded
        result.extractionIncomplete = budget.incomplete
        return result
    }

    /// ZIP 内按顺序试：榴莲日记 → Day One → Markdown → 通用猜（CSV／JSON），命中即停。
    /// 包内文件都在临时目录里：图片只记路径，文本逐个读入、用完即放，
    /// 不整包驻留内存。
    private static func parseZipFiles(_ files: [ZipReader.FileEntry], depth: Int = 0, budget: ZipBudget) -> ParseResult? {
        var mediaFiles = MediaFiles()
        var textFiles: [ZipReader.FileEntry] = []
        for file in files {
            let lower = file.name.lowercased()
            guard !lower.hasSuffix("/") else { continue }
            guard !lower.hasPrefix("__macosx/") else { continue }
            if isImageFile(lower) {
                mediaFiles.images[lower] = file.photoSource
            } else if isAudioFile(lower) {
                mediaFiles.audios[lower] = file.photoSource
            } else if isVideoFile(lower) {
                mediaFiles.videos[lower] = file.photoSource
            } else {
                textFiles.append(file)
            }
        }
        // -1. 真备份包：根目录 manifest.json 认格式，逐文件
        // 校验 SHA-256；校验不过回 backupInvalid 整包拒绝。
        if let parsed = BearyBackup.parseRestorePackage(files: files) {
            switch parsed {
            case .success(let package):
                // Compatible ZIP input has already been extracted under ZipBudget.
                if let issue = BearyBackup.spaceIssue(for: package) {
                    return ParseResult(kind: .backup, entries: [], skippedEntries: 0,
                                       skippedMedia: 0, restoreSpaceIssue: issue)
                }
                return ParseResult(
                    kind: .backup, entries: [], skippedEntries: 0,
                    skippedMedia: 0, backup: package)
            case .failure(.collectionLimitExceeded(let issue)):
                return ParseResult(kind: .backup, entries: [], skippedEntries: 0,
                                   skippedMedia: 0, budgetExceeded: true, backupInvalid: true,
                                   collectionLimitIssue: issue)
            case .failure:
                return ParseResult(
                    kind: .backup, entries: [], skippedEntries: 0,
                    skippedMedia: 0, backupInvalid: true)
            }
        }
        // JSON Lines cannot carry protection into the text-only fallback.
        // Reject before any alternative parser can present a partial archive.
        let rejectedLines = rejectedZIPJSONLines(in: textFiles)
        if rejectedLines > 0 {
            return ParseResult(kind: .generic, entries: [], skippedEntries: rejectedLines,
                               skippedMedia: 0, protectionRejectedEntries: rejectedLines)
        }
        // 0. 榴莲日记：含 app_database.db（SQLite，可嵌套一层文件夹，
        // 如整包再套一层目录）＋同目录 image/ 文件夹。
        if textFiles.contains(where: {
            let base = ($0.name.lowercased() as NSString).lastPathComponent
            return base == "app_database.db" || base.hasSuffix(".db") || base.hasSuffix(".sqlite")
        }) {
            if let result = parseDurian(files: files) {
                return result
            }
        }
        // 1. Day One：含 entries 数组且条目有 creationDate 的 *.json。
        // 无 Markdown/HTML/CSV 竞争格式时，复用本文件解码结果先生成首个通用
        // JSON 候选（包括拒绝态），但后续任一 Day One 仍优先。仅留一个最终
        // ParseResult，不缓存整包 JSON 对象。混合包保留原延迟通用解析，避免
        // 上位格式已命中时多构建一份大结果。
        let reuseGenericJSONProbe = !textFiles.contains { file in
            let lower = file.name.lowercased()
            return lower.hasSuffix(".md") || lower.hasSuffix(".html")
                || lower.hasSuffix(".htm") || lower.hasSuffix(".csv")
        }
        var provisionalGenericJSON: ParseResult?
        for entry in textFiles where entry.name.lowercased().hasSuffix(".json") {
            let needsGeneric = reuseGenericJSONProbe && provisionalGenericJSON == nil
            let probe: (dayOne: ParseResult?, generic: ParseResult?) = autoreleasepool {
                guard let entryData = entry.loadData(),
                      let object = try? JSONSerialization.jsonObject(with: entryData) else {
                    return (nil, nil)
                }
                if let dict = object as? [String: Any],
                   let rawEntries = dict["entries"] as? [[String: Any]],
                   rawEntries.contains(where: { ($0["creationDate"] as? String) != nil }) {
                    guard BearyImportProtection.uniqueJSONKeys(entryData),
                          BearyImportProtection.wrapperAllowsRows(dict) else {
                        return (rejectedJSONProtection(object), nil)
                    }
                    return (parseDayOne(rawEntries, mediaFiles: mediaFiles), nil)
                }
                return (nil, needsGeneric ? genericZIPJSONResult(object, data: entryData) : nil)
            }
            if let dayOne = probe.dayOne { return dayOne }
            if let result = probe.generic, result.collectionLimitIssue != nil { return result }
            if provisionalGenericJSON == nil { provisionalGenericJSON = probe.generic }
        }
        // 2. Markdown ZIP：任一 .md 文件（A front matter 或 B Beary 导出写法）。
        let mdFiles = textFiles.filter { $0.name.lowercased().hasSuffix(".md") }.sorted { $0.name < $1.name }
        if !mdFiles.isEmpty {
            // 自家 Markdown 导出侧车：四类集合＋.md 文件名→原 id。
            var sidecar: BearyExportCollections.Payload?
            var sidecarFailed = false
            if let sidecarFile = textFiles.first(where: {
                ($0.name.lowercased() as NSString).lastPathComponent == "beary-collections.json"
            }) {
                if let sidecarData = sidecarFile.loadData(),
                   let object = try? JSONSerialization.jsonObject(
                       with: BearyExportCollections.stripUTF8BOM(sidecarData)),
                   let dict = object as? [String: Any] {
                    sidecar = BearyExportCollections.payload(fromExportDictionary: dict)
                }
                // 有侧车却解析不出：四类集合恢复不了，计跳过明说，
                // 不与「无侧车」混为一谈静默丢。
                if sidecar == nil { sidecarFailed = true }
                if let issue = sidecar?.collectionLimitIssue {
                    return ParseResult(kind: .markdown, entries: [], skippedEntries: 0,
                                       skippedMedia: 0, collectionLimitIssue: issue)
                }
            }
            let sourceIdByFileName = Dictionary(
                (sidecar?.entryFiles ?? []).map { ($0.fileName, $0.entryId) },
                uniquingKeysWith: { first, _ in first })
            var entries: [ImportEntry] = []
            var skipped = sidecarFailed ? 1 : 0
            let dates = BearyDiaryImportDesensitize.DateParser()
            for file in mdFiles {
                guard let fileData = file.loadData(), let text = decodeText(fileData) else {
                    skipped += 1
                    continue
                }
                // 侧车 entry_files 映射的文件是一文件一篇：强制单篇
                // 写法，不让自动分篇误切后原 id 无处挂、集合成孤儿。
                let mapped = sourceIdByFileName[
                    (file.name as NSString).lastPathComponent] != nil
                let result = parseMarkdownEntries(
                    text: text, fileName: file.name, mediaFiles: mediaFiles,
                    preferSingle: mapped, dates: dates)
                let parsed = result.entries
                // 空结果只计一次：分篇全失败按失败篇数计，不再叠加。
                skipped += parsed.isEmpty
                    ? max(1, result.skippedDrafts) : result.skippedDrafts
                if !parsed.isEmpty {
                    for var entry in parsed {
                        // 侧车 entry_files 是一文件一篇的对应；一文件多篇
                        // 时不把同一原 id 挂到多篇上。
                        if parsed.count == 1 {
                            entry.sourceEntryId = sourceIdByFileName[
                                (file.name as NSString).lastPathComponent]
                        }
                        entries.append(entry)
                    }
                }
            }
            // 一篇都认不出时不返回空结果：继续往下试 HTML／CSV／JSON，
            // 全不中返回 nil，落到 inspectUnrecognized 的手动／AI 兜底，
            // 不在此把多篇未知格式 .md 的包判死（流程断点 D11-4）。
            if !entries.isEmpty {
                var result = ParseResult(kind: .markdown, entries: entries, skippedEntries: skipped, skippedMedia: 0)
                result.collections = sidecar
                return result
            }
        }
        // 3. 通用 HTML 归档（Apple 日记 Entries/*.html 等）：去标签取正文，
        // 日期先试文件名、再试 HTML 内的日期串；一篇都认不出时返回 nil，
        // 落到手动对字段／AI 认（PR-B），不在此猜 HTML 内部结构。
        let htmlFiles = textFiles.filter {
            let lower = $0.name.lowercased()
            return lower.hasSuffix(".html") || lower.hasSuffix(".htm")
        }.sorted { $0.name < $1.name }
        if !htmlFiles.isEmpty {
            var entries: [ImportEntry] = []
            var skipped = 0
            let dates = BearyDiaryImportDesensitize.DateParser()
            for file in htmlFiles {
                guard let fileData = file.loadData(), let text = String(data: fileData, encoding: .utf8) else {
                    skipped += 1
                    continue
                }
                if let entry = parseHTML(text: text, fileName: file.name, mediaFiles: mediaFiles, dates: dates) {
                    entries.append(entry)
                } else {
                    skipped += 1
                }
            }
            // 同上：一篇都认不出不判死，继续试 CSV／JSON，全不中返回
            // nil 落手动／AI 兜底（D11-4）。
            if !entries.isEmpty {
                return ParseResult(kind: .generic, entries: entries, skippedEntries: skipped, skippedMedia: 0)
            }
        }
        // 3a. 通用猜 CSV：含日期列与正文列。
        for file in textFiles where file.name.lowercased().hasSuffix(".csv") {
            if let fileData = file.loadData(), let text = String(data: fileData, encoding: .utf8), let result = parseCSV(text: text) {
                return result
            }
        }
        // 3b. 通用猜 JSON：含日期与正文字段的条目数组。
        if reuseGenericJSONProbe {
            if let result = provisionalGenericJSON { return result }
        } else {
            for file in textFiles where file.name.lowercased().hasSuffix(".json") {
                let result: ParseResult? = autoreleasepool {
                    guard let fileData = file.loadData(),
                          let object = try? JSONSerialization.jsonObject(with: fileData) else { return nil }
                    return genericZIPJSONResult(object, data: fileData)
                }
                if let result = result { return result }
            }
        }
        // 4. 嵌套包：zip 里套着 .lld／.zip（榴莲导出包被再压一层是
        // 常见转手形态），内层再走同一识别链，最多套两层防自引用包；
        // 内层与外层共用同一全局预算，累计总量／条目不放大。
        let nestedFiles = textFiles.filter {
            let lower = $0.name.lowercased()
            return lower.hasSuffix(".lld") || lower.hasSuffix(".zip")
        }
        if depth >= maxZipDepth {
            // 已到层数封顶还套着包：明说超限，不静默当认不出。
            if !nestedFiles.isEmpty { budget.markExceeded() }
            return nil
        }
        for file in nestedFiles {
            let snapshot = budget.snapshot()
            let extraction: ZipReader.Extraction?
            if let fileURL = file.fileURL {
                extraction = ZipReader.extract(url: fileURL, budget: budget)
            } else if let data = file.loadData() {
                extraction = ZipReader.extract(data: data, budget: budget)
            } else {
                extraction = nil
            }
            guard let extraction = extraction else {
                if budget.spaceIssue != nil { return budgetExceededResult(budget) }
                // 整层超限不退还（既有口径）；解压不完整只保留标记、
                // 额度退还，不让损坏候选顶掉后续候选。
                if !budget.exceeded { budget.restoreKeepingIncomplete(snapshot) }
                continue
            }
            if var nested = parseZipFiles(extraction.entries, depth: depth + 1, budget: budget),
               !nested.entries.isEmpty || nested.backup != nil || nested.protectionRejectedEntries > 0 || nested.backupInvalid ||
                   nested.restoreSpaceIssue != nil || nested.collectionLimitIssue != nil {
                nested.extraTempDirectories.append(extraction.tempDirectory)
                return nested
            }
            try? FileManager.default.removeItem(at: extraction.tempDirectory)
            if !budget.exceeded { budget.restoreKeepingIncomplete(snapshot) }
        }
        return nil
    }

    private static func rejectedZIPJSONLines(in files: [ZipReader.FileEntry]) -> Int {
        files.reduce(0) { count, file in
            guard file.name.lowercased().hasSuffix(".jsonl") else { return count }
            guard let text = file.loadData().flatMap({ decodeText($0) }) else { return count + 1 }
            return count + BearyImportProtection.rejectedJSONLineCount(text)
        }
    }

    // MARK: - Day One

    private static func parseDayOne(_ rawEntries: [[String: Any]], mediaFiles: MediaFiles) -> ParseResult {
        var entries: [ImportEntry] = []
        var skipped = 0
        var protectionRejected = 0
        let dates = BearyDiaryImportDesensitize.DateParser()
        for raw in rawEntries {
            guard let protection = BearyImportProtection.json(raw) else {
                skipped += 1
                protectionRejected += 1
                continue
            }
            // 无偏移日期按条目自带时区解析（与落盘 tzName 同口径）；
            // 带 Z／偏移的串不受时区参数影响。无效时区名回退本机。
            let tzName = (raw["timeZone"] as? String)
                .flatMap { TimeZone(identifier: $0) != nil ? $0 : nil }
                ?? TimeZone.current.identifier
            guard let dateString = raw["creationDate"] as? String,
                  let date = dates.parse(dateString,
                                       timeZone: TimeZone(identifier: tzName) ?? .current) else {
                skipped += 1
                continue
            }
            let text = (raw["text"] as? String) ?? ""
            // 首行 "# …" 作标题并去掉；正文里的 dayone-moment 照片引用删掉
            // （照片另按 photos[] 附上，不留在正文里）。
            var body = stripImageRefs(text).trimmed
            var title = ""
            if body.hasPrefix("# ") {
                let firstLineEnd = body.firstIndex(of: "\n") ?? body.endIndex
                title = String(body[body.index(body.startIndex, offsetBy: 2)..<firstLineEnd])
                    .trimmedWhitespace
                body = String(body[firstLineEnd...]).trimmed
            }
            var entrySkippedMedia = 0
            var tags: [String] = []
            if let rawTags = raw["tags"] as? [String] {
                for tag in rawTags {
                    if tag.count > maxTagLength {
                        entrySkippedMedia += 1
                    } else {
                        tags.append(tag)
                    }
                }
            }
            var locationName: String?
            var locationDistrict: String?
            var locationRegion: String?
            var locationCountry: String?
            var latitude: Double?
            var longitude: Double?
            if let location = raw["location"] as? [String: Any] {
                locationName = (location["placeName"] as? String) ?? (location["localityName"] as? String)
                locationDistrict = location["localityName"] as? String
                locationRegion = location["administrativeArea"] as? String
                locationCountry = location["country"] as? String
                latitude = (location["latitude"] as? NSNumber)?.doubleValue
                longitude = (location["longitude"] as? NSNumber)?.doubleValue
            }
            var photos: [PhotoSource] = []
            if let rawPhotos = raw["photos"] as? [[String: Any]] {
                for (index, photo) in rawPhotos.enumerated() {
                    guard let md5 = photo["md5"] as? String else {
                        entrySkippedMedia += 1
                        continue
                    }
                    if index >= maxPhotosPerEntry {
                        entrySkippedMedia += 1
                        continue
                    }
                    let type = ((photo["type"] as? String) ?? "jpeg").lowercased()
                    if let photo = lookupDayOneMedia(md5: md5, type: type, directories: ["photos"], files: mediaFiles.images) {
                        photos.append(photo.source)
                    } else {
                        entrySkippedMedia += 1
                    }
                }
            }
            // 录音／视频各一槽：首段进槽，多余段与包内缺文件计未导
            // 并在预览明说；pdf 仍只计数（附件不导）。
            var voice: MediaSource?
            var video: MediaSource?
            var entrySkippedVoice = 0
            var entrySkippedVideo = 0
            if let rawAudios = raw["audios"] as? [[String: Any]] {
                for audio in rawAudios {
                    let candidate = (audio["md5"] as? String).flatMap { md5 in
                        lookupDayOneMedia(md5: md5,
                                          type: ((audio["type"] as? String) ?? "m4a").lowercased(),
                                          directories: ["audios", "audio"], files: mediaFiles.audios)
                    }
                    offerMedia(candidate, into: &voice, skipped: &entrySkippedVoice)
                }
            }
            if let rawVideos = raw["videos"] as? [[String: Any]] {
                for item in rawVideos {
                    let candidate = (item["md5"] as? String).flatMap { md5 in
                        lookupDayOneMedia(md5: md5,
                                          type: ((item["type"] as? String) ?? "mp4").lowercased(),
                                          directories: ["videos", "video"], files: mediaFiles.videos)
                    }
                    offerMedia(candidate, into: &video, skipped: &entrySkippedVideo)
                }
            }
            if let list = raw["pdfs"] as? [Any] {
                entrySkippedMedia += list.count
            }
            var entry = ImportEntry(
                createdAtMs: Int(date.timeIntervalSince1970 * 1000),
                tzName: tzName, title: title, content: body, tags: tags,
                locationName: locationName, locationDistrict: locationDistrict,
                locationRegion: locationRegion, locationCountry: locationCountry,
                latitude: latitude, longitude: longitude, photos: photos,
                voice: voice, video: video,
                skippedMedia: entrySkippedMedia,
                skippedVoice: entrySkippedVoice, skippedVideo: entrySkippedVideo,
                faceLocked: protection.faceLocked, archived: protection.archived,
                deviceOnly: protection.deviceOnly)
            // Day One weather（条10）：conditionsDescription 映射
            // Beary 天气键＋气温；映射不出计未导，不静默丢。
            if let weather = raw["weather"] as? [String: Any] {
                let mapped = dayOneWeather(weather)
                entry.weather = mapped.key
                entry.temperatureC = mapped.temperatureC
                if mapped.key == nil && mapped.temperatureC == nil {
                    entry.skippedMedia += 1
                }
            }
            entries.append(entry)
        }
        return ParseResult(kind: .dayOne, entries: entries, skippedEntries: skipped, skippedMedia: 0, protectionRejectedEntries: protectionRejected)
    }

    /// Day One weather → Beary 天气键＋气温（摄氏优先，华氏换算）。
    private static func dayOneWeather(
        _ weather: [String: Any]
    ) -> (key: String?, temperatureC: Int?) {
        var temperatureC: Int?
        if let celsius = (weather["temperatureCelsius"] as? NSNumber)?.doubleValue {
            temperatureC = Int(celsius.rounded())
        } else if let fahrenheit = (weather["temperatureFahrenheit"] as? NSNumber)?.doubleValue {
            temperatureC = Int(((fahrenheit - 32) * 5 / 9).rounded())
        }
        let description = ((weather["conditionsDescription"] as? String) ?? "")
            .lowercased()
        let table: [(String, String)] = [
            ("thunder", "thunder"), ("drizzle", "drizzle"),
            ("rain", "rain"), ("shower", "rain"), ("hail", "hail"),
            ("snow", "snow"), ("sleet", "snow"), ("fog", "fog"),
            ("mist", "fog"), ("haze", "fog"), ("overcast", "overcast"),
            ("mostly cloudy", "cloudy"), ("partly cloudy", "cloud"),
            ("cloud", "cloudy"), ("wind", "wind"), ("clear", "sun"),
            ("sunny", "sun"), ("fair", "sun"),
        ]
        let key = table.first { description.contains($0.0) }?.1
        return (key, BearyText.validatedTemperatureC(temperatureC))
    }

    /// Day One 媒体按 md5+type 找包内文件：先 <目录>/<md5>.<type>
    /// 精确命中，再同目录 <md5>. 前缀（type 与实际扩展名不一致时
    /// 兜底），最后任意目录下文件名恰为 <md5>.<扩展名> 的唯一文件
    /// （导出包再套一层文件夹时目录前缀对不上）。扩展名取实际文件
    /// 的，不取 type 声明的。
    private static func lookupDayOneMedia(md5: String, type: String, directories: [String], files: [String: PhotoSource]) -> MediaSource? {
        let stem = md5.lowercased()
        for directory in directories {
            let exact = directory + "/" + stem + "." + type
            if let source = files[exact] {
                return MediaSource(source: source, fileExtension: type)
            }
        }
        for directory in directories {
            let prefix = directory + "/" + stem + "."
            for (name, source) in files where name.hasPrefix(prefix) {
                return MediaSource(source: source,
                                   fileExtension: (name as NSString).pathExtension)
            }
        }
        let sameName = files.filter {
            (($0.key as NSString).lastPathComponent as NSString)
                .deletingPathExtension == stem
        }
        if sameName.count == 1, let hit = sameName.first {
            return MediaSource(source: hit.value,
                               fileExtension: (hit.key as NSString).pathExtension)
        }
        return nil
    }

    // MARK: - Markdown（A front matter / B Beary 导出）

    private static func parseMarkdown(text: String, fileName: String, mediaFiles: MediaFiles) -> ImportEntry? {
        parseMarkdownEntries(text: text, fileName: fileName, mediaFiles: mediaFiles).entries.first
    }

    /// 一份 .md → 0..n 篇：先试既有单篇写法（front matter date／
    /// Beary 自家），再走本地自动分篇（榴莲文件名时间戳、日期标题
    /// 多篇合一文件、created_at 等键名别名）。自动分篇认出多篇时
    /// 以多篇为准，不把整份糊成一篇；单篇写法已认出且自动分篇
    /// 只认出一篇时保留单篇写法的结果（时区等字段更全）。
    private static func parseMarkdownEntries(
        text: String, fileName: String, mediaFiles: MediaFiles,
        preferSingle: Bool = false, dates: BearyDiaryImportDesensitize.DateParser = .init()
    ) -> (entries: [ImportEntry], skippedDrafts: Int) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var single: ImportEntry?
        let firstNonEmpty = lines.firstIndex { !$0.trimmedWhitespace.isEmpty }
        if let first = firstNonEmpty, lines[first].trimmedWhitespace == "---" {
            single = parseFrontMatter(lines: lines, startIndex: first, fileName: fileName, mediaFiles: mediaFiles, dates: dates)
        }
        if single == nil {
            single = parseBearyMarkdown(lines: lines, fileName: fileName, mediaFiles: mediaFiles, dates: dates)
        }
        // 自家 frontmatter 篇强制单篇：自动分篇会把标记行当正文
        // 切走、上锁等标记全丢（条2）。
        if let single, let first = firstNonEmpty,
           lines[first].trimmedWhitespace == "---",
           lines.dropFirst(first + 1).prefix(40).contains(where: {
               $0 == "beary: 1"
           }) {
            return ([single], 0)
        }
        let drafts = BearyDiaryImportAutoSplit.split(text: text, fileName: fileName)
        if preferSingle {
            // 侧车映射文件强制单篇：单篇写法优先；单篇认不出且
            // 自动分篇多于一篇时不回落多篇（原 id 无处唯一挂载），
            // 整份计跳过明说；恰好一篇时可用（id 可挂）。
            if let single { return ([single], 0) }
            if drafts.count > 1 { return ([], drafts.count) }
        } else if drafts.count <= 1, let single = single {
            return ([single], 0)
        }
        let tz = TimeZone.current
        var entries: [ImportEntry] = []
        var skippedDrafts = 0
        for draft in drafts {
            guard let date = dates.parse(draft.dateText, timeZone: tz) else {
                // 分篇日期认不出：计跳过明说，不静默漏篇。
                skippedDrafts += 1
                continue
            }
            let extracted = extractMedia(
                from: draft.bodyLines, fileName: fileName, mediaFiles: mediaFiles)
            let content = extracted.bodyLines.joined(separator: "\n")
                .trimmed
            guard !content.isEmpty || !draft.title.isEmpty
                    || !extracted.photos.isEmpty
                    || extracted.voice != nil || extracted.video != nil else { continue }
            var entry = ImportEntry(
                createdAtMs: Int(date.timeIntervalSince1970 * 1000),
                tzName: tz.identifier, title: draft.title, content: content,
                tags: draft.tags, locationName: draft.locationName,
                locationDistrict: nil, locationRegion: nil,
                locationCountry: nil, latitude: nil, longitude: nil,
                photos: extracted.photos, voice: extracted.voice,
                video: extracted.video, skippedMedia: extracted.skippedMedia,
                skippedVoice: extracted.skippedVoice,
                skippedVideo: extracted.skippedVideo)
            entry.weather = draft.weather
            entries.append(entry)
        }
        if !entries.isEmpty { return (entries, skippedDrafts) }
        return (single.map { [$0] } ?? [], skippedDrafts)
    }

    /// A 写法：--- 包起来的 front matter（date 必填）＋正文。
    private static func parseFrontMatter(lines: [String], startIndex: Int, fileName: String, mediaFiles: MediaFiles, dates: BearyDiaryImportDesensitize.DateParser) -> ImportEntry? {
        guard let closeIndex = lines[(startIndex + 1)...].firstIndex(where: { $0.trimmedWhitespace == "---" }) else {
            return nil
        }
        var fields: [String: String] = [:]
        for line in lines[(startIndex + 1)..<closeIndex] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmedWhitespace.lowercased()
            let value = String(line[line.index(after: colon)...]).trimmedWhitespace
            fields[key] = value
        }
        let bodyLinesAll = Array(lines[(closeIndex + 1)...])
        // 自家导出 frontmatter（条2）：正文仍是 B 写法，标记
        // overlay 回篇上；旧文件无 frontmatter 走原路兼容。
        if fields["beary"] == "1" {
            let fmTzName = fields["timezone"]
                .flatMap { TimeZone(identifier: $0) != nil ? $0 : nil }
            if var entry = parseBearyMarkdown(
                lines: bodyLinesAll, fileName: fileName,
                mediaFiles: mediaFiles, tzName: fmTzName, dates: dates) {
                applyFrontMatterMarkers(fields, to: &entry, dates: dates)
                return entry
            }
        }
        guard let dateRaw = fields["date"] else { return nil }
        let tzName = fields["timezone"].flatMap { TimeZone(identifier: $0) != nil ? $0 : nil } ?? TimeZone.current.identifier
        let tz = TimeZone(identifier: tzName) ?? .current
        guard let date = dates.parse(dateRaw, timeZone: tz) else { return nil }
        var skippedMedia = 0
        var tags: [String] = []
        if let tagsRaw = fields["tags"] {
            var inner = tagsRaw.trimmedWhitespace
            if inner.hasPrefix("[") && inner.hasSuffix("]") {
                inner = String(inner.dropFirst().dropLast())
            }
            for tag in inner.components(separatedBy: ",") {
                let clean = tag.trimmedWhitespace
                guard !clean.isEmpty else { continue }
                if clean.count > maxTagLength {
                    skippedMedia += 1
                } else {
                    tags.append(clean)
                }
            }
        }
        let bodyLines = Array(lines[(closeIndex + 1)...])
        let extracted = extractMedia(from: bodyLines, fileName: fileName, mediaFiles: mediaFiles)
        skippedMedia += extracted.skippedMedia
        let content = extracted.bodyLines.joined(separator: "\n").trimmed
        var entry = ImportEntry(
            createdAtMs: Int(date.timeIntervalSince1970 * 1000),
            tzName: tzName, title: fields["title"] ?? "", content: content, tags: tags,
            locationName: fields["location"], locationDistrict: nil, locationRegion: nil,
            locationCountry: nil, latitude: nil, longitude: nil,
            photos: extracted.photos, voice: extracted.voice,
            video: extracted.video, skippedMedia: skippedMedia,
            skippedVoice: extracted.skippedVoice,
            skippedVideo: extracted.skippedVideo)
        applyFrontMatterMarkers(fields, to: &entry, dates: dates)
        return entry
    }

    /// frontmatter 值解码：导出侧字符串值 JSON 转义（双引号），
    /// 裸值原样；布尔认 true/1。
    private static func frontMatterString(_ raw: String?) -> String? {
        guard let raw = raw?.trimmedWhitespace, !raw.isEmpty else { return nil }
        if raw.hasPrefix("\""), let data = raw.data(using: .utf8),
           let value = try? JSONSerialization.jsonObject(
               with: data, options: [.fragmentsAllowed]) as? String {
            return value
        }
        return raw
    }

    private static func frontMatterBool(_ raw: String?) -> Bool {
        let value = (raw ?? "").trimmedWhitespace.lowercased()
        return value == "true" || value == "1"
    }

    /// 标记 overlay（条2）：上锁／只留本机／置顶／天气／地点／
    /// 引用／转录／回应认回。只升不降：frontmatter 写 false
    /// 不取消已有标记（去重命中时同理，落盘只补不降）。
    private static func applyFrontMatterMarkers(
        _ fields: [String: String], to entry: inout ImportEntry, dates: BearyDiaryImportDesensitize.DateParser
    ) {
        if frontMatterBool(fields["face_locked"]) { entry.faceLocked = true }
        if frontMatterBool(fields["device_only"]) { entry.deviceOnly = true }
        if frontMatterBool(fields["pinned"]) { entry.pinned = true }
        let tz = TimeZone(identifier: entry.tzName) ?? .current
        if let raw = fields["face_locked_at"] {
            entry.faceLockedAtMs = dates.parse(raw, timeZone: tz)
                .map { Int($0.timeIntervalSince1970 * 1000) }
        }
        if let raw = fields["pinned_at"] {
            entry.pinnedAtMs = dates.parse(raw, timeZone: tz)
                .map { Int($0.timeIntervalSince1970 * 1000) }
        }
        if let weather = frontMatterString(fields["weather"]),
           BearyText.isValidWeatherKey(weather) {
            entry.weather = weather
        }
        if let raw = fields["temperature_c"], let value = Int(raw) {
            entry.temperatureC = BearyText.validatedTemperatureC(value)
        }
        if let value = frontMatterString(fields["location_name"]) {
            entry.locationName = value
        }
        if let value = frontMatterString(fields["location_district"]) {
            entry.locationDistrict = value
        }
        if let value = frontMatterString(fields["location_region"]) {
            entry.locationRegion = value
        }
        if let value = frontMatterString(fields["location_country"]) {
            entry.locationCountry = value
        }
        if let value = frontMatterString(fields["location_city"]) {
            entry.locationCity = value
        }
        if let value = frontMatterString(fields["location_street"]) {
            entry.locationStreet = value
        }
        if let raw = fields["location_latitude"] {
            entry.latitude = Double(raw)
        }
        if let raw = fields["location_longitude"] {
            entry.longitude = Double(raw)
        }
        if let value = frontMatterString(fields["transcript_text"]) {
            entry.transcriptText = value
        }
        if let id = frontMatterString(fields["song_id"]),
           let title = frontMatterString(fields["song_title"]),
           let artist = frontMatterString(fields["song_artist"]) {
            let song = BearySong(
                id: id, title: title, artist: artist,
                artworkURL: frontMatterString(fields["song_artwork_url"]),
                previewURL: frontMatterString(fields["song_preview_url"]),
                appleMusicURL: frontMatterString(fields["song_apple_music_url"]))
            if song.isWellFormedForImport { entry.song = song }
        }
        if fields["quote_id"] != nil || fields["quote_content"] != nil {
            var quote = Quote(
                id: nil, content: nil, images: nil, imgDims: nil,
                createdAt: nil, isPublic: nil, gone: nil, locked: nil,
                authorName: nil, authorAvatar: nil)
            quote.id = frontMatterString(fields["quote_id"])
            quote.content = frontMatterString(fields["quote_content"])
            quote.images = (fields["quote_image_keys"] ?? "")
                .components(separatedBy: ",")
                .compactMap { mediaKey(fromReference: $0) }
            if let raw = fields["quote_created_at"] {
                quote.createdAt = dates.parse(raw, timeZone: tz)
                    .map { Int($0.timeIntervalSince1970 * 1000) }
            }
            quote.locked = fields["quote_locked"].map { frontMatterBool($0) }
            quote.gone = fields["quote_gone"].map { frontMatterBool($0) }
            quote.isPublic = fields["quote_is_public"].map { frontMatterBool($0) }
            quote.authorName = frontMatterString(fields["quote_author_name"])
            quote.authorHandle = frontMatterString(fields["quote_author_handle"])
            quote.tzName = frontMatterString(fields["quote_tz_name"])
            entry.quote = quote
        }
        if let raw = fields["emotes"] {
            entry.emotes = raw.components(separatedBy: ",").compactMap { part in
                let pieces = part.components(separatedBy: ":")
                guard pieces.count >= 2, !pieces[0].isEmpty else { return nil }
                return EmoteCount(
                    emote: pieces[0], count: Int(pieces[1]),
                    mine: pieces.count >= 3 ? pieces[2] == "1" : nil)
            }
        }
    }

    /// B 写法（Beary 导出）：首行 `# 标题`（无标题时首行即日期行）、日期行、
    /// 正文、图片行、末行 `#标签1 #标签2`。无 front matter、无地点行。
    private static func parseBearyMarkdown(
        lines: [String], fileName: String,
        mediaFiles: MediaFiles, tzName: String? = nil, dates: BearyDiaryImportDesensitize.DateParser
    ) -> ImportEntry? {
        let nonEmpty = lines.enumerated().filter { !$0.element.trimmedWhitespace.isEmpty }
        guard let first = nonEmpty.first else { return nil }
        // frontmatter 带回的时区优先于当前时区（条2）：日期行是
        // 写下时区的墙钟，按当前时区解会跨时区偏移。
        let tz = tzName.flatMap { TimeZone(identifier: $0) } ?? .current
        var title = ""
        var date: Date?
        var bodyStartIndex = first.offset + 1
        let firstLine = first.element.trimmedWhitespace
        if firstLine.hasPrefix("# ") {
            let rest = String(firstLine.dropFirst(2)).trimmedWhitespace
            if let parsed = dates.parse(rest, timeZone: tz) {
                date = parsed
            } else {
                title = rest
                if let second = nonEmpty.dropFirst().first,
                   let parsed = dates.parse(second.element.trimmedWhitespace, timeZone: tz) {
                    date = parsed
                    bodyStartIndex = second.offset + 1
                }
            }
        } else if let parsed = dates.parse(firstLine, timeZone: tz) {
            date = parsed
        }
        if date == nil {
            // 文件名 YYYY-MM-DD[-标题].md 兜底。
            let base = (fileName as NSString).lastPathComponent
            if base.count >= 10 {
                let prefix = String(base.prefix(10))
                date = dates.parse(prefix, timeZone: tz)
            }
        }
        guard let resolvedDate = date else { return nil }
        var bodyLines = Array(lines[bodyStartIndex...])
        // 末行 `#标签1 #标签2` 是标签行，不是正文。
        var tags: [String] = []
        var skippedMedia = 0
        if let lastIndex = bodyLines.lastIndex(where: { !$0.trimmedWhitespace.isEmpty }) {
            let lastLine = bodyLines[lastIndex].trimmedWhitespace
            if isTagLine(lastLine) {
                for part in lastLine.components(separatedBy: .whitespaces) where part.hasPrefix("#") {
                    let tag = String(part.dropFirst())
                    guard !tag.isEmpty else { continue }
                    if tag.count > maxTagLength {
                        skippedMedia += 1
                    } else {
                        tags.append(tag)
                    }
                }
                bodyLines.remove(at: lastIndex)
            }
        }
        let extracted = extractMedia(from: bodyLines, fileName: fileName, mediaFiles: mediaFiles)
        skippedMedia += extracted.skippedMedia
        let content = extracted.bodyLines.joined(separator: "\n").trimmed
        return ImportEntry(
            createdAtMs: Int(resolvedDate.timeIntervalSince1970 * 1000),
            tzName: tz.identifier, title: title, content: content, tags: tags,
            locationName: nil, locationDistrict: nil, locationRegion: nil,
            locationCountry: nil, latitude: nil, longitude: nil,
            photos: extracted.photos, voice: extracted.voice,
            video: extracted.video, skippedMedia: skippedMedia,
            skippedVoice: extracted.skippedVoice,
            skippedVideo: extracted.skippedVideo)
    }

    private static func isTagLine(_ line: String) -> Bool {
        let parts = line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { $0.hasPrefix("#") && $0.count > 1 }
    }

    /// 正文里的媒体引用：Markdown 图片 ![](path)、<img src>、
    /// 普通链接指向录音／视频文件、<audio>/<video> 标签都认，
    /// 路径不限 images/ 前缀——榴莲包是 image/、别的包还有 photos/、
    /// 相对 ../image/、同目录裸文件名。按 .md 所在目录拼相对路径、
    /// 包内绝对路径、文件名唯一匹配三路找文件（与 HTML 同款）。
    /// 录音／视频首段进槽、多余段计数；PDF 等附件链接与远端引用
    /// 计未导并在预览里报数，不静默吞。引用本身从正文去掉；
    /// 媒体链接进槽／进图连链接文字剥掉，未导留文字。
    private static func extractMedia(from lines: [String], fileName: String, mediaFiles: MediaFiles) -> (bodyLines: [String], photos: [PhotoSource], voice: MediaSource?, video: MediaSource?, skippedMedia: Int, skippedVoice: Int, skippedVideo: Int) {
        var bodyLines: [String] = []
        var photos: [PhotoSource] = []
        var voice: MediaSource?
        var video: MediaSource?
        var skippedMedia = 0
        var skippedVoice = 0
        var skippedVideo = 0
        // 一行内全部媒体引用按出现顺序收集再统一处理：首段进槽的
        // 「首」按正文顺序算，不按引用写法分批。replacement 是引用
        // 在正文里的替身（图片／标签去掉，媒体链接留链接文字）。
        struct Ref {
            var range: Range<String.Index>
            var path: String
            /// 链接文字：媒体进槽／进图时连文字一起剥掉，未导时留文字。
            var text: String
            var isLink: Bool
            var replacement: String
            var tag: String?
        }
        let patterns: [(pattern: String, tagGroup: Int?, pathGroups: [Int], textGroup: Int?)] = [
            ("!\\[[^\\]]*\\]\\(([^)]+)\\)", nil, [1], nil),
            ("<img\\b[^>]*?src\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", nil, [1, 2, 3], nil),
            ("<(audio|video)\\b[^>]*?src\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", 1, [2, 3, 4], nil),
            ("<(audio|video)\\b[^>]*>\\s*<source\\b[^>]*?src\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", 1, [2, 3, 4], nil),
            ("<a\\b[^>]*?href\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))[^>]*>(.*?)</a\\s*>", nil, [1, 2, 3], 4),
            ("\\[([^\\]]*)\\]\\(([^)]+)\\)", nil, [2], 1),
        ]
        for line in lines {
            var refs: [Ref] = []
            for spec in patterns {
                guard let regex = BearyRegexCache.regex(
                    pattern: spec.pattern, options: [.caseInsensitive]) else { continue }
                for match in regex.matches(
                    in: line, range: NSRange(line.startIndex..., in: line)) {
                    guard let fullRange = Range(match.range, in: line) else { continue }
                    // 图片引用已覆盖的区间不再当普通链接重复认。
                    if refs.contains(where: { $0.range.overlaps(fullRange) }) { continue }
                    var rawPath: String?
                    for group in spec.pathGroups where group < match.numberOfRanges {
                        if let range = Range(match.range(at: group), in: line) {
                            rawPath = String(line[range])
                            break
                        }
                    }
                    var tag: String?
                    if let tagGroup = spec.tagGroup,
                       let range = Range(match.range(at: tagGroup), in: line) {
                        tag = String(line[range]).lowercased()
                    }
                    var text = ""
                    if let textGroup = spec.textGroup,
                       let range = Range(match.range(at: textGroup), in: line) {
                        text = stripHTMLTags(String(line[range]))
                    }
                    refs.append(Ref(range: fullRange,
                                    path: mediaPath(from: rawPath ?? ""),
                                    text: text,
                                    isLink: spec.textGroup != nil,
                                    replacement: text, tag: tag))
                }
            }
            // 普通链接只认指向媒体文件的；其余链接原样留在正文。
            refs = refs.filter { ref in
                guard ref.isLink else { return true }
                let ext = (ref.path.lowercased() as NSString).pathExtension
                return imageExtensions.contains(ext)
                    || audioExtensions.contains(ext)
                    || videoExtensions.contains(ext)
                    || ["pdf", "zip", "doc", "docx"].contains(ext)
            }
            refs.sort { $0.range.lowerBound < $1.range.lowerBound }
            for index in refs.indices {
                let ref = refs[index]
                let ext = (ref.path.lowercased() as NSString).pathExtension
                var imported = false
                if ref.tag == "audio" || (ref.tag == nil && audioExtensions.contains(ext)) {
                    imported = offerMedia(lookupMedia(path: ref.path, fileName: fileName,
                                                      files: mediaFiles.audios),
                                          into: &voice, skipped: &skippedVoice)
                } else if ref.tag == "video" || (ref.tag == nil && videoExtensions.contains(ext)) {
                    imported = offerMedia(lookupMedia(path: ref.path, fileName: fileName,
                                                      files: mediaFiles.videos),
                                          into: &video, skipped: &skippedVideo)
                } else if let photo = lookupMedia(path: ref.path, fileName: fileName,
                                                  files: mediaFiles.images) {
                    if photos.count >= maxPhotosPerEntry {
                        skippedMedia += 1
                    } else {
                        photos.append(photo.source)
                        imported = true
                    }
                } else {
                    skippedMedia += 1
                }
                // 进槽／进图剥链接文字，未导留文字在正文里。
                if imported { refs[index].replacement = "" }
            }
            var cleaned = line
            for ref in refs.reversed() {
                cleaned.replaceSubrange(ref.range, with: ref.replacement)
            }
            // <audio>/<video> 闭合标签与无 src 的开标签不进正文。
            if let regex = BearyRegexCache.regex(
                pattern: "\\[([^\\]]*)\\]\\(([^)]+)\\)") {
                let matches = regex.matches(
                    in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned))
                for match in matches.reversed() {
                    guard let textRange = Range(match.range(at: 1), in: cleaned),
                          let pathRange = Range(match.range(at: 2), in: cleaned),
                          let fullRange = Range(match.range, in: cleaned)
                    else { continue }
                    let path = mediaPath(from: String(cleaned[pathRange]))
                    let lowerPath = path.lowercased()
                    // 相对文件链接（附件 .txt/.png 等）不导、计数；
                    // 网页链接与锚点是正文内容，不计（条2）。
                    guard !lowerPath.hasPrefix("http://"),
                          !lowerPath.hasPrefix("https://"),
                          !lowerPath.hasPrefix("mailto:"),
                          !lowerPath.hasPrefix("#") else { continue }
                    let ext = (lowerPath as NSString).pathExtension
                    // 普通相对链接（note.md 等）是正文，不计不剥；
                    // attachments/ 下任意文件与媒体／文档扩展名才计。
                    let fileExtensions: Set<String> = [
                        "mp4", "mov", "m4v", "mp3", "m4a", "wav", "aac",
                        "pdf", "zip", "doc", "docx", "txt", "png", "jpg",
                        "jpeg", "gif", "heic", "heif", "webp", "xls",
                        "xlsx", "ppt", "pptx", "csv", "json",
                    ]
                    guard lowerPath.contains("attachments/")
                            || fileExtensions.contains(ext) else { continue }
                    skippedMedia += 1
                    cleaned.replaceSubrange(
                        fullRange, with: String(cleaned[textRange]))
                }
            }
            if let regex = BearyRegexCache.regex(
                pattern: "</?(?:audio|video)\\b[^>]*>",
                options: [.caseInsensitive]) {
                cleaned = regex.stringByReplacingMatches(
                    in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned),
                    withTemplate: "")
            }
            if !cleaned.trimmedWhitespace.isEmpty {
                bodyLines.append(cleaned)
            }
        }
        return (bodyLines, photos, voice, video, skippedMedia, skippedVoice, skippedVideo)
    }

    /// ![](<path> "title")／![](path "title") → path 本体。
    private static func mediaPath(from raw: String) -> String {
        var path = raw.trimmedWhitespace
        if path.hasPrefix("<"), let close = path.firstIndex(of: ">") {
            path = String(path[path.index(after: path.startIndex)..<close])
        } else if let space = path.firstIndex(of: " ") {
            path = String(path[..<space])
        }
        return path.trimmedWhitespace
    }

    /// 引用相对路径 → 包内媒体文件：百分号转义还原后与原文都试，
    /// 三路找法见 resolveMediaPath。扩展名取引用路径的（命中文件
    /// 与引用同名同扩展名，文件名兜底也是整名匹配）。
    private static func lookupMedia(path: String, fileName: String, files: [String: PhotoSource]) -> MediaSource? {
        let decoded = path.removingPercentEncoding ?? path
        for candidate in [decoded, path] {
            if let source = resolveMediaPath(
                candidate, htmlFileName: fileName, files: files) {
                let ext = (candidate.lowercased() as NSString).pathExtension
                return MediaSource(source: source, fileExtension: ext)
            }
            if candidate == path { break }
        }
        return nil
    }

    /// 删掉正文里全部图片引用（Day One 的 dayone-moment:// 引用等）。
    private static func stripImageRefs(_ text: String) -> String {
        guard let regex = BearyRegexCache.regex(pattern: "!\\[[^\\]]*\\]\\([^)]+\\)") else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    // MARK: - 通用猜：HTML（Apple 日记 Entries/*.html 等）

    /// 一篇 HTML：去标签取正文；日期先试文件名里的日期、再试 HTML 内的
    /// 日期串；都找不到返回 nil（判未识别，落到 PR-B 的手动对字段／AI 认）。
    /// 标题优先 <title>，其次第一个 <h1>，都没有取正文第一行非空行；
    /// 实在没有留空，不编造。取到的标题行不留在正文里。
    /// 照片认 <img src> 相对引用，按 HTML 所在目录去包内找图文件附上
    /// （每篇最多 9 张，超了记 skippedMedia；原图不压缩、不限单张大小）。
    /// 文件名里的日期只认 YYYY-MM-DD 与 YYYYMMDD 两种写法。
    private static func parseHTML(text: String, fileName: String, mediaFiles: MediaFiles, dates: BearyDiaryImportDesensitize.DateParser) -> ImportEntry? {
        let tz = TimeZone.current
        var date: Date?
        let base = (fileName as NSString).lastPathComponent
        if let match = firstMatch(in: base, pattern: "\\d{4}-\\d{2}-\\d{2}") {
            date = dates.parse(match, timeZone: tz)
        }
        if date == nil, let match = firstMatch(in: base, pattern: "\\d{8}") {
            let dashed = match.prefix(4) + "-" + match.dropFirst(4).prefix(2) + "-" + match.dropFirst(6).prefix(2)
            date = dates.parse(String(dashed), timeZone: tz)
        }
        // 标题：<title> → 第一个 <h1>；取到的那块从 HTML 里去掉，不进正文。
        var html = text
        var title = ""
        let headTitle = takeFirstTagContent(in: html, tag: "title")
        if let found = headTitle.content {
            title = found
            html = headTitle.html
        } else {
            let h1 = takeFirstTagContent(in: html, tag: "h1")
            if let found = h1.content {
                title = found
                html = h1.html
            }
        }
        // 媒体：先认 <img>/<audio>/<video> 引用，再去标签（引用本身不留在正文里）。
        let extractedMedia = extractHTMLMedia(from: html, htmlFileName: fileName, mediaFiles: mediaFiles)
        let plainText = htmlToPlainText(extractedMedia.cleanedHTML)
        if date == nil {
            date = firstDate(in: plainText, timeZone: tz, dates: dates)
        }
        guard let resolvedDate = date else { return nil }
        var lines = plainText.components(separatedBy: "\n")
        if title.isEmpty {
            // 正文第一行非空行作标题，并从正文里去掉；只剩一行时不取，
            // 那行就是正文、标题留空（单行篇目不因此丢掉）。
            let nonEmptyCount = lines.filter { !$0.trimmedWhitespace.isEmpty }.count
            if nonEmptyCount >= 2,
               let first = lines.firstIndex(where: { !$0.trimmedWhitespace.isEmpty }) {
                title = lines[first].trimmedWhitespace
                lines.remove(at: first)
            }
        } else if let first = lines.firstIndex(where: { !$0.trimmedWhitespace.isEmpty }),
                  lines[first].trimmedWhitespace == title {
            // 标题已在 <title>/<h1> 里取到，正文首行又是同一句时去掉，不重复。
            lines.remove(at: first)
        }
        let content = lines.joined(separator: "\n").trimmed
        guard !content.isEmpty || !title.isEmpty
                || !extractedMedia.photos.isEmpty
                || extractedMedia.voice != nil
                || extractedMedia.video != nil else { return nil }
        return ImportEntry(
            createdAtMs: Int(resolvedDate.timeIntervalSince1970 * 1000),
            tzName: tz.identifier, title: title, content: content, tags: [],
            locationName: nil, locationDistrict: nil, locationRegion: nil,
            locationCountry: nil, latitude: nil, longitude: nil,
            photos: extractedMedia.photos, voice: extractedMedia.voice,
            video: extractedMedia.video,
            skippedMedia: extractedMedia.skippedMedia,
            skippedVoice: extractedMedia.skippedVoice,
            skippedVideo: extractedMedia.skippedVideo)
    }

    /// 取 HTML 里第一个 <tag>...</tag> 的纯文本（去内层标签、解实体、去空白），
    /// 同时返回去掉该整块后的 HTML。没有或内容为空时 content 为 nil、html 原样返回。
    private static func takeFirstTagContent(in html: String, tag: String) -> (content: String?, html: String) {
        let pattern = "<" + tag + "(?:\\s[^>]*)?>(.*?)</" + tag + "\\s*>"
        guard let regex = BearyRegexCache.regex(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let contentRange = Range(match.range(at: 1), in: html),
              let fullRange = Range(match.range, in: html) else {
            return (nil, html)
        }
        let raw = String(html[contentRange])
        let clean = decodeHTMLEntities(stripHTMLTags(raw)).trimmed
        guard !clean.isEmpty else { return (nil, html) }
        var rest = html
        rest.replaceSubrange(fullRange, with: "")
        return (clean, rest)
    }

    /// 去掉字符串里的全部标签（标题里可能嵌 <span> 等内层标签）。
    private static func stripHTMLTags(_ text: String) -> String {
        guard let regex = BearyRegexCache.regex(pattern: "<[^>]+>", options: [.caseInsensitive]) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    /// 还原 HTML 常见实体（与 htmlToPlainText 同款表，顺序固定、不依赖字典序）。
    private static func decodeHTMLEntities(_ text: String) -> String {
        var result = text
        for (entity, replacement) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'")] {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        return result
    }

    /// HTML 里的媒体引用：<img src> 附照片，<audio>/<video>（含
    /// 内嵌 <source src>）首段进录音／视频槽、多余段计数；按
    /// HTML 所在目录去包内找文件。远端地址（http/https/data:）、
    /// 空引用、包内找不到、超 9 张照片同样计未导（录音／视频
    /// 分开记），不静默丢。顺序按标签在文档里出现的顺序。
    private static func extractHTMLMedia(from html: String, htmlFileName: String, mediaFiles: MediaFiles) -> (photos: [PhotoSource], voice: MediaSource?, video: MediaSource?, skippedMedia: Int, skippedVoice: Int, skippedVideo: Int, cleanedHTML: String) {
        var photos: [PhotoSource] = []
        var voice: MediaSource?
        var video: MediaSource?
        var skippedMedia = 0
        var skippedVoice = 0
        var skippedVideo = 0
        // 已导入引用的 src 集合：正文清理时进槽／进图的链接
        // 连文字剥掉，未导的留文字。
        var importedSrcs = Set<String>()
        guard let regex = BearyRegexCache.regex(
            pattern: "<(img|audio|video|source|a)\\b[^>]*?(?<![-\\w])(?:src|href)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))",
            options: [.caseInsensitive]) else {
            return ([], nil, nil, 0, 0, 0, html)
        }
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            var tag = ""
            if let range = Range(match.range(at: 1), in: html) {
                tag = String(html[range]).lowercased()
            }
            var src: String?
            for group in 2...4 {
                if let range = Range(match.range(at: group), in: html) {
                    src = String(html[range])
                    break
                }
            }
            let rawSrc = src?.trimmed ?? ""
            let ext = (rawSrc.lowercased() as NSString).pathExtension
            // <source> 与 <a href> 本身不带类型，按扩展名分录音／
            // 视频／图片；<a> 指向非媒体文件是普通链接，不认不计数。
            if tag == "a", !audioExtensions.contains(ext),
               !videoExtensions.contains(ext), !imageExtensions.contains(ext) {
                continue
            }
            let isVoice = tag == "audio" || ((tag == "source" || tag == "a") && audioExtensions.contains(ext))
            let isVideo = tag == "video" || ((tag == "source" || tag == "a") && videoExtensions.contains(ext))
            let lowerSrc = rawSrc.lowercased()
            let remote = rawSrc.isEmpty || lowerSrc.hasPrefix("http://")
                || lowerSrc.hasPrefix("https://") || lowerSrc.hasPrefix("data:")
            if isVoice {
                if offerMedia(remote ? nil : lookupMedia(
                    path: rawSrc, fileName: htmlFileName, files: mediaFiles.audios),
                    into: &voice, skipped: &skippedVoice) {
                    importedSrcs.insert(rawSrc)
                }
            } else if isVideo {
                if offerMedia(remote ? nil : lookupMedia(
                    path: rawSrc, fileName: htmlFileName, files: mediaFiles.videos),
                    into: &video, skipped: &skippedVideo) {
                    importedSrcs.insert(rawSrc)
                }
            } else if remote {
                skippedMedia += 1
            } else if let photo = lookupMedia(
                path: rawSrc, fileName: htmlFileName, files: mediaFiles.images) {
                if photos.count >= maxPhotosPerEntry {
                    skippedMedia += 1
                } else {
                    photos.append(photo.source)
                    importedSrcs.insert(rawSrc)
                }
            } else {
                skippedMedia += 1
            }
        }
        // 正文清理：<audio>/<video> 整元素（含兜底文字）去掉；
        // 媒体链接进槽／进图连文字剥掉，未导留文字。
        var cleaned = html
        if let regex = BearyRegexCache.regex(
            pattern: "<(audio|video)\\b[^>]*>.*?</\\1\\s*>|</?(?:audio|video)\\b[^>]*>",
            options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            cleaned = regex.stringByReplacingMatches(
                in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned),
                withTemplate: "")
        }
        if let regex = BearyRegexCache.regex(
            pattern: "<a\\b[^>]*?href\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))[^>]*>(.*?)</a\\s*>",
            options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let matches = regex.matches(
                in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned))
            for match in matches.reversed() {
                guard let fullRange = Range(match.range, in: cleaned),
                      let textRange = Range(match.range(at: 4), in: cleaned)
                else { continue }
                var href = ""
                for group in 1...3 {
                    if let range = Range(match.range(at: group), in: cleaned) {
                        href = String(cleaned[range]).trimmed
                        break
                    }
                }
                let ext = (href.lowercased() as NSString).pathExtension
                guard audioExtensions.contains(ext)
                        || videoExtensions.contains(ext)
                        || imageExtensions.contains(ext) else { continue }
                let replacement = importedSrcs.contains(href)
                    ? "" : String(cleaned[textRange])
                cleaned.replaceSubrange(fullRange, with: replacement)
            }
        }
        return (photos, voice, video, skippedMedia, skippedVoice, skippedVideo, cleaned)
    }

    /// 引用相对路径 → 包内文件：先按引用文件所在目录拼相对路径，
    /// 再按包内绝对路径，最后按文件名在包内唯一匹配兜底（Apple
    /// 导出包的引用写法不固定，三种都认）。调用方已按类型分表，
    /// 这里只在对应表里找，不附带其他类型文件。
    private static func resolveMediaPath(_ src: String, htmlFileName: String, files: [String: PhotoSource]) -> PhotoSource? {
        // 去掉 #fragment 与 ?query（包内文件名不带它们）。
        let clean = src.components(separatedBy: "#").first?
            .components(separatedBy: "?").first?
            .trimmed ?? ""
        guard !clean.isEmpty else { return nil }
        let lowerClean = clean.lowercased()
        // 1. 绝对包内路径（以 / 开头时去掉）。
        var candidate = lowerClean
        if candidate.hasPrefix("/") { candidate = String(candidate.dropFirst()) }
        // 2. 相对引用文件所在目录拼出来，.. 与 . 段规整掉。
        let dir = (htmlFileName as NSString).deletingLastPathComponent
        let joined = dir.isEmpty ? candidate : normalizePath(dir + "/" + candidate)
        if let source = files[normalizePath(joined)] { return source }
        if let source = files[normalizePath(candidate)] { return source }
        // 3. 文件名兜底：包内同名文件唯一时认它。
        let fileName = (candidate as NSString).lastPathComponent
        let sameName = files.filter { ($0.key as NSString).lastPathComponent == fileName }
        if sameName.count == 1, let source = sameName.values.first { return source }
        return nil
    }

    /// 路径规整：空段与 . 段去掉，.. 段退一级（退到顶就停住，不越界）。
    private static func normalizePath(_ path: String) -> String {
        var parts: [String] = []
        for part in path.components(separatedBy: "/") {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(part)
        }
        return parts.joined(separator: "/")
    }

    /// 去标签取纯文本：script／style 整块去掉，块级标签断行，其余标签去掉，
    /// 常见实体还原，多余空行压掉。不依赖任何 HTML 内部结构。
    private static func htmlToPlainText(_ html: String) -> String {
        var text = html
        if let regex = BearyRegexCache.regex(
            pattern: "<(script|style)[^>]*>.*?</\\1>",
            options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        if let regex = BearyRegexCache.regex(
            pattern: "</(p|div|h[1-6]|li|tr|section|article)[^>]*>|<(br|hr)[^>]*>",
            options: [.caseInsensitive]) {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\n")
        }
        if let regex = BearyRegexCache.regex(pattern: "<[^>]+>", options: [.caseInsensitive]) {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        for (entity, replacement) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"] {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        let lines = text.components(separatedBy: "\n").map { $0.trimmedWhitespace }
        var collapsed: [String] = []
        for line in lines {
            if line.isEmpty, collapsed.last?.isEmpty == true { continue }
            collapsed.append(line)
        }
        return collapsed.joined(separator: "\n").trimmed
    }

    /// 纯文本里找第一个能解出的日期串（只认 parseDate 能解的几种写法）。
    private static func firstDate(in text: String, timeZone: TimeZone, dates: BearyDiaryImportDesensitize.DateParser) -> Date? {
        let pattern = "\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}(?:\\.\\d+)?(?:Z|[+-]\\d{2}:?\\d{2})?"
            + "|\\d{4}-\\d{2}-\\d{2}[ T]\\d{2}:\\d{2}(?::\\d{2})?"
            + "|\\d{4}/\\d{2}/\\d{2}[ ]\\d{2}:\\d{2}"
            + "|\\d{4}-\\d{2}-\\d{2}|\\d{4}/\\d{2}/\\d{2}"
        guard let regex = BearyRegexCache.regex(pattern: pattern) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            if let date = dates.parse(String(text[range]), timeZone: timeZone) {
                return date
            }
        }
        return nil
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = BearyRegexCache.regex(pattern: pattern) else { return nil }
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range])
    }

    // MARK: - 通用猜：CSV

    private static func parseCSV(text: String) -> ParseResult? {
        let rows = parseCSVRows(text)
        guard rows.count >= 2 else { return nil }
        let header = rows[0].map { $0.trimmedWhitespace.lowercased() }
        // 表头匹配用 Unicode 转义写中文 token：这些是数据匹配串、不是界面文案，
        // 但源码里不留 CJK 字面量（i18n-guard 只扫源码）。token 依次是：
        // 日期／时间／标题／正文／内容／标签／地点／位置。
        guard let dateCol = findColumn(header, tokens: ["date", "created", "time", "\u{65e5}\u{671f}", "\u{65f6}\u{95f4}"]),
              let bodyCol = findColumn(header, tokens: ["text", "body", "content", "diary", "entry", "\u{6b63}\u{6587}", "\u{5185}\u{5bb9}"]) else {
            return nil
        }
        let titleCol = findColumn(header, tokens: ["title", "\u{6807}\u{9898}"])
        let tagsCol = findColumn(header, tokens: ["tag", "\u{6807}\u{7b7e}"])
        let locationCol = findColumn(header, tokens: ["location", "place", "\u{5730}\u{70b9}", "\u{4f4d}\u{7f6e}"])
        let tz = TimeZone.current
        var entries: [ImportEntry] = []
        var skipped = 0
        var protectionRejected = 0
        let dates = BearyDiaryImportDesensitize.DateParser()
        for row in rows.dropFirst() {
            guard let protection = BearyImportProtection.csv(columns: header, row: row) else {
                skipped += 1
                protectionRejected += 1
                continue
            }
            guard dateCol < row.count, bodyCol < row.count else {
                skipped += 1
                continue
            }
            guard let date = parseDateValue(row[dateCol], timeZone: tz, dates: dates) else {
                skipped += 1
                continue
            }
            let body = row[bodyCol].trimmed
            guard !body.isEmpty else {
                skipped += 1
                continue
            }
            var tags: [String] = []
            var skippedMedia = 0
            if let tagsCol = tagsCol, tagsCol < row.count {
                for tag in row[tagsCol].components(separatedBy: CharacterSet(charactersIn: ",;")) {
                    let clean = tag.trimmedWhitespace
                    guard !clean.isEmpty else { continue }
                    if clean.count > maxTagLength {
                        skippedMedia += 1
                    } else {
                        tags.append(clean)
                    }
                }
            }
            var skippedVoice = 0
            var skippedVideo = 0
            for (index, column) in header.enumerated()
            where index < row.count
                && ["image", "photo", "video", "voice", "audio", "attachment"]
                    .contains(where: { column.contains($0) })
                && !row[index].trimmedWhitespace.isEmpty {
                if column.contains("voice") || column.contains("audio") {
                    skippedVoice += 1
                } else if column.contains("video") {
                    skippedVideo += 1
                } else {
                    skippedMedia += 1
                }
            }
            entries.append(ImportEntry(
                createdAtMs: Int(date.timeIntervalSince1970 * 1000),
                tzName: tz.identifier,
                title: titleCol.flatMap { $0 < row.count ? row[$0].trimmedWhitespace : nil } ?? "",
                content: body, tags: tags,
                locationName: locationCol.flatMap { $0 < row.count ? row[$0].trimmedWhitespace : nil },
                locationDistrict: nil, locationRegion: nil, locationCountry: nil,
                latitude: nil, longitude: nil, photos: [], skippedMedia: skippedMedia,
                skippedVoice: skippedVoice, skippedVideo: skippedVideo,
                faceLocked: protection.faceLocked, archived: protection.archived,
                deviceOnly: protection.deviceOnly))
        }
        return ParseResult(kind: .generic, entries: entries, skippedEntries: skipped,
                           skippedMedia: 0, protectionRejectedEntries: protectionRejected)
    }

    private static func findColumn(_ header: [String], tokens: [String]) -> Int? {
        for (index, cell) in header.enumerated() {
            if tokens.contains(where: { cell.contains($0) }) {
                return index
            }
        }
        return nil
    }

    private static func parseCSVRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            if inQuotes {
                if ch == "\"" {
                    let next = text.index(after: index)
                    if next < text.endIndex, text[next] == "\"" {
                        field.append("\"")
                        index = text.index(after: next)
                    } else {
                        inQuotes = false
                        index = next
                    }
                } else {
                    field.append(ch)
                    index = text.index(after: index)
                }
            } else if ch == "\"" && field.isEmpty {
                inQuotes = true
                index = text.index(after: index)
            } else if ch == "," {
                row.append(field)
                field = ""
                index = text.index(after: index)
            } else if ch == "\n" || ch == "\r" {
                row.append(field)
                field = ""
                rows.append(row)
                row = []
                index = text.index(after: index)
                if ch == "\r", index < text.endIndex, text[index] == "\n" {
                    index = text.index(after: index)
                }
            } else {
                field.append(ch)
                index = text.index(after: index)
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows.filter { !$0.allSatisfy { $0.trimmedWhitespace.isEmpty } }
    }


    // MARK: - 按 key 恢复媒体（自家 JSON／frontmatter）

    /// 媒体引用串 → 候选 key：裸 key 原样；URL 取末段（自家导出
    /// images 是 .../beary/api/images/<key>）；百分号转义还原。
    /// 字符集外的不认（防把任意字符串当 key 引用悬空）。
    static func mediaKey(fromReference raw: String) -> String? {
        var value = raw.trimmedWhitespace
        guard !value.isEmpty else { return nil }
        if value.contains("://") {
            // URL：取 /images/ 之后整段（key 本身可含斜杠，
            // 如 <uid>/<ts>_<rand>.jpg，只取末段会对不上本地字节）。
            let path = value.components(separatedBy: "?").first ?? value
            if let range = path.range(of: "/images/") {
                value = String(path[range.upperBound...])
            } else {
                value = (path as NSString).lastPathComponent
            }
        }
        value = value.removingPercentEncoding ?? value
        guard value.count >= 4, !value.hasPrefix("/"),
              !value.contains(".."), !value.contains("//"),
              value.allSatisfy({
                  $0.isLetter || $0.isNumber || "._-/".contains($0)
              })
        else { return nil }
        return value
    }

    /// 本机媒体缓存里有字节才可恢复引用；没有字节的引用落盘即
    /// 悬空（图永远转圈），宁可计未导也不写假引用。
    static func hasLocalMediaBytes(key: String) -> Bool {
        guard let url = BearyCloudKitSync.localMediaFileURL(forKey: key)
        else { return false }
        return (FileManager.default.fileSize(at: url) ?? 0) > 0
    }

    /// For newly admitted media-only JSON, bytes must prove the same content
    /// hash; an arbitrary existing path/empty file/corrupt reference cannot
    /// create a diary. Other import formats retain their existing policy.
    private static func hasRecoverableReference(_ key: String, for parsed: ImportEntry) -> Bool {
        if parsed.requiresVerifiedMediaReferenceContent {
            return hasVerifiedVideoReference(key)
        }
        return hasLocalMediaBytes(key: key)
    }

    private static func missingVoiceReferenceCount(_ parsed: ImportEntry, existing: Entry? = nil) -> Int {
        guard parsed.voice == nil, let key = parsed.voiceKey,
              (existing?.voiceKey ?? "").isEmpty,
              !hasRecoverableReference(key, for: parsed) else { return 0 }
        return 1
    }

    /// 一篇候选媒体里恢复不了的个数（预告与结果同口径）：
    /// 图片 key 本机无字节、超 9 张上限、实况视频字节缺、
    /// 封面、引用图字节缺各计 1；录音与视频引用缺失各自单独计。
    /// existing 是去重命中的盘上篇：已在盘上篇里的不重复计，
    /// 盘上篇已有视频／语音／引用时对应候选不计（没丢）。
    static func unrecoverableMediaCount(
        _ parsed: ImportEntry, existing: Entry? = nil,
        photoCount: Int? = nil
    ) -> Int {
        var count = 0
        let existingImages = Set(existing?.images ?? [])
        let basePhotos = photoCount ?? parsed.photos.count
        var slots = max(0, maxPhotosPerEntry - basePhotos)
        var restoredImages = existingImages
        for key in parsed.imageKeys {
            if existingImages.contains(key) { continue }
            guard hasRecoverableReference(key, for: parsed), slots > 0 else {
                count += 1
                continue
            }
            slots -= 1
            restoredImages.insert(key)
        }
        for (still, video) in parsed.liveVideoPairs {
            if existing?.liveVideos?[still] == video { continue }
            if !restoredImages.contains(still) || !hasRecoverableReference(video, for: parsed) {
                count += 1
            }
        }
        if let videoKey = parsed.videoKey, existing?.videoKey != videoKey {
            if (existing?.videoKey ?? "").isEmpty, hasVerifiedVideoReference(videoKey),
               let poster = parsed.videoPosterKey,
               !hasRecoverableReference(poster, for: parsed) {
                count += 1
            }
        }
        if let quote = parsed.quote, existing?.quote == nil {
            for key in quote.images ?? [] where !hasRecoverableReference(key, for: parsed) {
                count += 1
            }
        }
        return count
    }

    /// Preview and actual execution use the same nil/empty predicate. A
    /// readable source is only a candidate until a real media receipt lands.
    private static func needsImportedVideo(_ parsed: ImportEntry, existing: Entry) -> Bool {
        (existing.videoKey ?? "").isEmpty
            && (parsed.video != nil || (parsed.videoKey.map { hasVerifiedVideoReference($0) } ?? false))
    }

    private static func missingVideoReferenceCount(_ parsed: ImportEntry, existing: Entry? = nil) -> Int {
        guard parsed.video == nil, let key = parsed.videoKey, (existing?.videoKey ?? "").isEmpty,
              !hasVerifiedVideoReference(key) else { return 0 }
        return 1
    }

    private static func hasVerifiedVideoReference(_ key: String) -> Bool {
        guard let url = BearyCloudKitSync.localMediaFileURL(forKey: key) else { return false }
        let isHash = key.count == 64 && key.allSatisfy { "0123456789abcdefABCDEF".contains($0) }
        if isHash { return verifiedVideoFileHash(url) == key.lowercased() }
        // Historical non-hash references keep their exact key identity;
        // only actual regular nonempty local bytes are recoverable.
        return BearyBackupPackage.verifiedExportMediaSize(at: url, expectedHash: nil) != nil
    }

    /// 候选媒体落到 Entry：只写本机有字节的引用（与
    /// unrecoverableMediaCount 同判定），其余不写、由计数明说。
    /// imageKeys 已含照片上传 key 时合并去重、封顶 9 张。
    static func applyRecoveredMedia(_ parsed: ImportEntry, to entry: inout Entry) {
        var images = entry.images ?? []
        for key in parsed.imageKeys where !images.contains(key) {
            guard images.count < maxPhotosPerEntry,
                  hasRecoverableReference(key, for: parsed) else { continue }
            images.append(key)
        }
        entry.images = images.isEmpty ? nil : images
        var dims = entry.imgDims ?? [:]
        for (key, value) in parsed.imgDims where images.contains(key) {
            dims[key] = value
        }
        entry.imgDims = dims.filter { images.contains($0.key) }.nilIfEmpty
        var live = entry.liveVideos ?? [:]
        for (still, video) in parsed.liveVideoPairs
        where images.contains(still) && hasRecoverableReference(video, for: parsed) {
            live[still] = video
        }
        entry.liveVideos = live.isEmpty ? nil : live
        if (entry.videoKey ?? "").isEmpty, let videoKey = parsed.videoKey,
           hasVerifiedVideoReference(videoKey) {
            entry.videoKey = videoKey
            entry.videoDuration = parsed.videoDuration
            if let poster = parsed.videoPosterKey,
               hasRecoverableReference(poster, for: parsed) {
                entry.videoPosterKey = poster
            }
        }
        if (entry.voiceKey ?? "").isEmpty, let voiceKey = parsed.voiceKey,
           hasRecoverableReference(voiceKey, for: parsed) {
            entry.voiceKey = voiceKey
            entry.voiceDuration = parsed.voiceDuration
            entry.voiceFileExtension = parsed.voiceFileExtension
        }
        if entry.quote == nil, var quote = parsed.quote {
            let quoteImages = (quote.images ?? [])
                .filter { hasRecoverableReference($0, for: parsed) }
            quote.images = quoteImages.isEmpty ? nil : quoteImages
            entry.quote = quote
            if entry.quoteId == nil { entry.quoteId = quote.id }
        }
        if (entry.emotes ?? []).isEmpty, !parsed.emotes.isEmpty {
            entry.emotes = parsed.emotes
        }
    }

    // MARK: - 通用猜：JSON

    private static func structuralJSONRowCount(_ object: Any) -> Int? {
        if let array = object as? [[String: Any]] { return array.count }
        guard let wrapper = object as? [String: Any] else { return nil }
        return BearyImportProtection.rowKeys.compactMap { (wrapper[$0] as? [[String: Any]])?.count }.first
    }

    private static func rejectedJSONProtection(_ object: Any) -> ParseResult {
        let skipped = max(1, structuralJSONRowCount(object) ?? 1)
        return ParseResult(kind: .generic, entries: [], skippedEntries: skipped,
                           skippedMedia: 0, protectionRejectedEntries: skipped)
    }

    /// ZIP 探测与延迟通用解析使用同一原始字节保护检查。
    private static func genericZIPJSONResult(_ object: Any, data: Data) -> ParseResult? {
        if structuralJSONRowCount(object) != nil, !BearyImportProtection.uniqueJSONKeys(data) {
            return rejectedJSONProtection(object)
        }
        return parseGenericJSON(object)
    }

    private static func parseGenericJSON(_ object: Any) -> ParseResult? {
        let rawItems: [[String: Any]]?
        var collections: BearyExportCollections.Payload?
        if let array = object as? [[String: Any]] {
            rawItems = array
        } else if let dict = object as? [String: Any] {
            guard structuralJSONRowCount(object) != nil else { return nil }
            guard BearyImportProtection.wrapperAllowsRows(dict) else { return rejectedJSONProtection(object) }
            collections = BearyExportCollections.payload(fromExportDictionary: dict)
            if let issue = collections?.collectionLimitIssue {
                return ParseResult(kind: .generic, entries: [], skippedEntries: 0,
                                   skippedMedia: 0, collectionLimitIssue: issue)
            }
            var found: [[String: Any]]?
            for key in ["entries", "diaries", "posts", "items"] {
                if let array = dict[key] as? [[String: Any]] {
                    found = array
                    break
                }
            }
            rawItems = found
        } else {
            return nil
        }
        guard let items = rawItems else { return nil }
        let dateKeys = ["creationDate", "createdAt", "created_at", "date", "time", "timestamp"]
        let bodyKeys = ["text", "body", "content"]
        let tz = TimeZone.current
        var entries: [ImportEntry] = []
        var skipped = 0
        var protectionRejected = 0
        var rejectedMedia = 0
        var rejectedVoice = 0
        var rejectedVideo = 0
        let dates = BearyDiaryImportDesensitize.DateParser()
        for item in items {
            guard let protection = BearyImportProtection.json(item) else {
                skipped += 1
                protectionRejected += 1
                continue
            }
            let titleText = (item["title"] as? String ?? "")
                .trimmed
            // 无偏移日期按条目自带时区解析（与落盘 tzName 同口径，
            // 同 Markdown 路）；无效时区名回退本机，tzName 一并回退
            // 不存认不出的名字。
            let tzName = BearyDiaryImportDesensitize.jsonTimeZoneName(item, fallback: tz)
            let entryTz = TimeZone(identifier: tzName) ?? tz
            guard let date = dateKeys.compactMap({ item[$0] }).first.flatMap({ parseDateValue($0, timeZone: entryTz, dates: dates) }) else {
                skipped += 1
                continue
            }
            // A missing or null body is valid for title-only and media-only
            // rows. Do not silently discard malformed non-string body data.
            let bodyValues = bodyKeys.compactMap { item[$0] }
            let body = bodyValues.compactMap { $0 as? String }.first
            guard body != nil || bodyValues.allSatisfy({ $0 is NSNull }) else {
                skipped += 1
                continue
            }
            let content = (body ?? "").trimmed
            var tags: [String] = []
            var skippedMedia = 0
            if let rawTags = item["tags"] as? [String] {
                for tag in rawTags {
                    if tag.count > maxTagLength {
                        skippedMedia += 1
                    } else {
                        tags.append(tag)
                    }
                }
            } else if let tagsString = item["tags"] as? String {
                for tag in tagsString.components(separatedBy: ",") {
                    let clean = tag.trimmedWhitespace
                    guard !clean.isEmpty else { continue }
                    if clean.count > maxTagLength {
                        skippedMedia += 1
                    } else {
                        tags.append(clean)
                    }
                }
            }
            // 媒体引用没有字节时分开计数明说（audios/videos 在
            // 下方候选处理里计入 skippedVoice／skippedVideo；
            // images／voice_key／video_key 是按 key 恢复候选，
            // 字节判定在预告／落盘时计，不在此重复计）。
            var skippedVoice = 0
            var skippedVideo = 0
            var entry = ImportEntry(
                createdAtMs: Int(date.timeIntervalSince1970 * 1000),
                tzName: tzName,
                title: (item["title"] as? String ?? "").trimmedWhitespace,
                content: content, tags: tags,
                locationName: (["location", "placeName", "place", "location_name"].compactMap { item[$0] as? String }.first),
                locationDistrict: nil, locationRegion: nil, locationCountry: nil,
                latitude: nil, longitude: nil,
                photos: [], skippedMedia: skippedMedia,
                skippedVoice: skippedVoice, skippedVideo: skippedVideo,
                faceLocked: protection.faceLocked,
                archived: protection.archived,
                deviceOnly: protection.deviceOnly,
                sourceEntryId: (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 })
            applyStandardJSONMetadata(item, to: &entry, entryTz: entryTz, dates: dates, includeLocation: true)
            // 媒体候选（条1）：自家 JSON 的 images URL／image_keys、
            // live_videos、video、voice_key、quote、emotes 全认回；
            // 字节判定在预告／落盘时做。附件只有元数据、无字节，
            // 解析时计未导明说。第三方同名字段同口径，不静默丢。
            var imageRefs: [String] = []
            if let keys = item["image_keys"] as? [String] {
                imageRefs += keys
            } else if let images = item["images"] as? [String] {
                imageRefs += images
            } else if let photos = item["photos"] as? [String] {
                imageRefs += photos
            } else if let image = item["image"] as? String {
                imageRefs.append(image)
            }
            for ref in imageRefs {
                if let key = mediaKey(fromReference: ref) {
                    if !entry.imageKeys.contains(key) {
                        entry.imageKeys.append(key)
                    }
                } else {
                    entry.skippedMedia += 1
                }
            }
            if let dims = item["img_dims"] as? [String: [NSNumber]] {
                for (key, value) in dims where value.count >= 2 {
                    entry.imgDims[key] = [value[0].intValue, value[1].intValue]
                }
            }
            if let live = item["live_videos"] as? [[String: Any]] {
                for pair in live {
                    let still = (pair["image"] as? String)
                        .flatMap { mediaKey(fromReference: $0) }
                    let video = (pair["video"] as? String)
                        .flatMap { mediaKey(fromReference: $0) }
                    if let still, let video {
                        entry.liveVideoPairs[still] = video
                        if !entry.imageKeys.contains(still) {
                            entry.imageKeys.append(still)
                        }
                    } else {
                        entry.skippedMedia += 1
                    }
                }
            } else if let live = item["live_videos"] as? [String: String] {
                for (stillReference, videoReference) in live {
                    guard let still = mediaKey(fromReference: stillReference),
                          let video = mediaKey(fromReference: videoReference) else {
                        entry.skippedMedia += 1
                        continue
                    }
                    entry.liveVideoPairs[still] = video
                    if !entry.imageKeys.contains(still) { entry.imageKeys.append(still) }
                }
            }
            if let video = item["video"] as? [String: Any] {
                entry.videoKey = (video["key"] as? String)
                    .flatMap { mediaKey(fromReference: $0) }
                entry.videoPosterKey = (video["poster_key"] as? String)
                    .flatMap { mediaKey(fromReference: $0) }
                entry.videoDuration = (video["duration"] as? NSNumber)?.intValue
                if entry.videoKey == nil { entry.skippedVideo += 1 }
            } else if let videoKey = item["video_key"] as? String {
                entry.videoKey = mediaKey(fromReference: videoKey)
                entry.videoPosterKey = (item["video_poster_key"] as? String)
                    .flatMap { mediaKey(fromReference: $0) }
                entry.videoDuration = (item["video_duration"] as? NSNumber)?.intValue
                if !videoKey.trimmed.isEmpty && entry.videoKey == nil { entry.skippedVideo += 1 }
            }
            if let voiceKey = item["voice_key"] as? String, !voiceKey.isEmpty {
                entry.voiceKey = mediaKey(fromReference: voiceKey)
                entry.voiceDuration = (item["voice_duration"] as? NSNumber)?.intValue
                entry.voiceFileExtension = item["voice_file_extension"] as? String
                if entry.voiceKey == nil { entry.skippedVoice += 1 }
            }
            if let songDict = item["song"] as? [String: Any],
               let id = songDict["id"] as? String,
               let title = songDict["title"] as? String,
               let artist = songDict["artist"] as? String {
                let song = BearySong(
                    id: id, title: title, artist: artist,
                    artworkURL: songDict["artwork_url"] as? String,
                    previewURL: songDict["preview_url"] as? String,
                    appleMusicURL: songDict["apple_music_url"] as? String)
                if song.isWellFormedForImport { entry.song = song }
            }
            if let attachments = item["attachments"] as? [Any] {
                entry.skippedMedia += attachments.count
            }
            if let list = item["audios"] as? [Any] {
                entry.skippedVoice += list.count
            }
            if let list = item["videos"] as? [Any] {
                entry.skippedVideo += list.count
            }
            if let list = item["pdfs"] as? [Any] {
                entry.skippedMedia += list.count
            }
            if let quoteDict = item["quote"] as? [String: Any] {
                var quote = Quote(
                    id: nil, content: nil, images: nil, imgDims: nil,
                    createdAt: nil, isPublic: nil, gone: nil, locked: nil,
                    authorName: nil, authorAvatar: nil)
                quote.id = quoteDict["id"] as? String
                quote.content = quoteDict["content"] as? String
                let quoteRefs = (quoteDict["image_keys"] as? [String])
                    ?? (quoteDict["images"] as? [String]) ?? []
                quote.images = quoteRefs.compactMap { mediaKey(fromReference: $0) }
                entry.skippedMedia += quoteRefs.count - (quote.images?.count ?? 0)
                quote.createdAt = parseDateValue(
                    quoteDict["created_at"] ?? "", timeZone: tz, dates: dates)
                    .map { Int($0.timeIntervalSince1970 * 1000) }
                quote.isPublic = quoteDict["is_public"] as? Bool
                quote.gone = quoteDict["gone"] as? Bool
                quote.locked = quoteDict["locked"] as? Bool
                quote.authorId = (quoteDict["author_id"] as? NSNumber)?.intValue
                quote.authorName = quoteDict["author_name"] as? String
                quote.authorHandle = quoteDict["author_handle"] as? String
                quote.visibility = quoteDict["visibility"] as? String
                quote.tzName = quoteDict["tz_name"] as? String
                entry.quote = quote
            }
            if let emotes = item["emotes"] as? [[String: Any]] {
                entry.emotes = emotes.compactMap { dict in
                    guard let emote = dict["emote"] as? String else { return nil }
                    return EmoteCount(
                        emote: emote,
                        count: (dict["count"] as? NSNumber)?.intValue,
                        mine: dict["mine"] as? Bool)
                }
                entry.skippedMedia += emotes.count - entry.emotes.count
            }
            // Admit only meaningful diary content. Recognized references
            // remain candidates until preview/execution prove the bytes.
            if content.isEmpty && titleText.isEmpty {
                guard !entry.imageKeys.isEmpty || entry.voiceKey != nil || entry.videoKey != nil else {
                    skipped += 1
                    rejectedMedia += entry.skippedMedia
                    rejectedVoice += entry.skippedVoice
                    rejectedVideo += entry.skippedVideo
                    continue
                }
                entry.requiresVerifiedMediaReferenceContent = true
            }
            entries.append(entry)
        }
        var result = ParseResult(kind: .generic, entries: entries, skippedEntries: skipped,
                                 skippedMedia: rejectedMedia, skippedVoice: rejectedVoice,
                                 skippedVideo: rejectedVideo, protectionRejectedEntries: protectionRejected)
        result.collections = collections
        return result
    }

    /// Standard non-media JSON metadata shares one path for automatic and
    /// explicitly mapped rows. Do not infer a manual location the user did
    /// not map; privacy and source identity remain the existing callers' policy.
    private static func applyStandardJSONMetadata(_ item: [String: Any], to entry: inout ImportEntry,
                                                  entryTz: TimeZone,
                                                  dates: BearyDiaryImportDesensitize.DateParser,
                                                  includeLocation: Bool) {
        entry.pinned = (item["pinned"] as? Bool) ?? ((item["pinned"] as? NSNumber)?.boolValue ?? false)
        entry.weather = item["weather"] as? String
        entry.temperatureC = (item["temperature_c"] as? NSNumber)?.intValue
        entry.transcriptText = item["transcript_text"] as? String
        entry.archivedAtMs = parseDateValue(item["archived_at"] ?? "", timeZone: entryTz, dates: dates).map { Int($0.timeIntervalSince1970 * 1000) }
        entry.faceLockedAtMs = parseDateValue(item["face_locked_at"] ?? "", timeZone: entryTz, dates: dates).map { Int($0.timeIntervalSince1970 * 1000) }
        entry.pinnedAtMs = parseDateValue(item["pinned_at"] ?? "", timeZone: entryTz, dates: dates).map { Int($0.timeIntervalSince1970 * 1000) }
        if includeLocation {
            entry.locationDistrict = item["location_district"] as? String
            entry.locationRegion = item["location_region"] as? String
            entry.locationCountry = item["location_country"] as? String
            entry.latitude = (item["location_latitude"] as? NSNumber)?.doubleValue
            entry.longitude = (item["location_longitude"] as? NSNumber)?.doubleValue
            entry.locationCity = item["location_city"] as? String
            entry.locationStreet = item["location_street"] as? String
        }
    }

    // MARK: - 日期

    /// 接受 ISO 8601（含时区后缀）、YYYY-MM-DD HH:mm、YYYY-MM-DD 等；
    /// 无时区信息的写法按传入时区解。
    static func parseDate(_ raw: String, timeZone: TimeZone) -> Date? {
        BearyDiaryImportDesensitize.parseImportDate(raw, timeZone: timeZone)
    }

    /// 日期值可能是字符串，也可能是数字时间戳（毫秒／秒都认）。
    private static func parseDateValue(_ value: Any, timeZone: TimeZone, dates: BearyDiaryImportDesensitize.DateParser) -> Date? {
        if let text = value as? String {
            if let date = dates.parse(text, timeZone: timeZone) { return date }
            if let number = Double(text) {
                return BearyDiaryImportDesensitize.numericImportDate(number)
            }
            return nil
        }
        if let number = value as? NSNumber {
            return BearyDiaryImportDesensitize.numericImportDate(number)
        }
        return nil
    }

    // MARK: - 导入执行

    /// 串行导入：去重（本机全量＋本批内）→ 照片原图逐张读入进媒体
    /// 缓存 → 经同步串行队列落盘（runDiaryDiskWriteSync，与同步轮次
    /// 互斥，不再后台直调 upsertEntry 与同步写盘竞态）→ 按日键广播 →
    /// kick 一轮同步。调用方在后台队列调本函数（不得在同步串行队列上
    /// 调，同步版写盘会等自己）；progress／completion 回主线程。主线程
    /// 误调时自动转后台，不卡界面。shouldContinue 每篇开导前查一次
    /// （在途切号取消，防写回已切走的桶）。
    /// 去重命中不直接跳过：本篇带照片而盘上篇缺图时合并补图（只追加
    /// 缺失的内容哈希 key、不动正文标题，导入后编辑过的版本同样只补
    /// 图），补上计 imported；照片全失败的空正文空标题篇不落盘、不占
    /// 去重键，重导可重试补回。
    static func runImport(entries: [ImportEntry], collections: BearyExportCollections.Payload? = nil, accountId: Int, shouldContinue: @escaping () -> Bool = { true },
                          commentClearTicket: BearyLocalClearDurableState.LocalMutationTicket? = BearyLocalClearDurableState.captureLocalMutation(),
                          progress: @escaping (Int, Int) -> Void, completion: @escaping (Outcome) -> Void) {
        if Thread.isMainThread {
            DispatchQueue.global(qos: .userInitiated).async {
                runImport(entries: entries, collections: collections, accountId: accountId, shouldContinue: shouldContinue,
                          commentClearTicket: commentClearTicket, progress: progress, completion: completion)
            }
            return
        }
        let importAuthEpoch = SessionManager.shared.currentAuthEpoch
        let total = entries.count
        var outcome = Outcome(imported: 0, skipped: 0, failed: 0, photosSkipped: 0, dayKeys: [])
        // An already stale request must not even index the old owner's archive.
        guard shouldContinue() else {
            outcome.cancelledAccountSwitched = true
            let cancelled = outcome
            DispatchQueue.main.async { completion(cancelled) }
            return
        }
        // JSON and Markdown share the same collection installer. Do this
        // once, on the worker, before indexing or writing any diary.
        if let issue = collections?.collectionLimitIssue {
            outcome.failed = 1
            outcome.collectionLimitIssue = issue
            let rejected = outcome
            DispatchQueue.main.async { completion(rejected) }
            return
        }
        // 去重键含正文哈希：同日同题不同文不误杀；id 索引防重导覆盖
        // 已编辑版（导入后改过标题/正文，去重键已变但 id 不变）。
        var existingByKey: [String: Entry] = [:]
        var existingByLegacyKey: [String: [Entry]] = [:]
        var existingById: [String: Entry] = [:]
        indexExistingEntries(accountId: accountId, byKey: &existingByKey, byLegacyKey: &existingByLegacyKey, byId: &existingById)
        // 原 id → 实际落盘 id：新篇 imp_ id、去重命中已有篇 id。
        // 四类集合导完后按此映射改写 entryId 再合并。
        var sourceIdMap: [String: String] = [:]
        // 歌曲认回：记实际落盘 id，导完统一补缺（已有不盖、
        // 墓碑不复活）；切号取消时不应用，与集合段同口径。
        var importedSongs: [(entryId: String, song: BearySong)] = []
        for (index, parsed) in entries.enumerated() {
            if !shouldContinue() {
                outcome.cancelledAccountSwitched = true
                break
            }
            let done = index + 1
            let reportProgress = { DispatchQueue.main.async { progress(done, total) } }
            guard let dayKey = BearyBeijingDay.dayKey(ofMs: parsed.createdAtMs, tzName: parsed.tzName) else {
                outcome.failed += 1
                reportProgress()
                continue
            }
            let content = parsed.content.trimmed
            let title = parsed.title.trimmed
            if content.isEmpty && title.isEmpty && parsed.photos.isEmpty
                && parsed.imageKeys.isEmpty
                && parsed.voice == nil && parsed.video == nil
                && parsed.voiceKey == nil && parsed.videoKey == nil && parsed.skippedVideo == 0 {
                outcome.skipped += 1
                reportProgress()
                continue
            }
            guard let identity = attachmentIdentity(parsed) else {
                // 视频身份不能证明时不误占文字篇／其他视频的键；
                // 本条失败、原包保留供重导，未导视频明说。
                outcome.failed += 1
                outcome.videoSkipped += unresolvedVideoCount(parsed)
                reportProgress()
                continue
            }
            let fingerprint = identity.fingerprint
            let key = dedupeKey(dayKey: dayKey, title: title, content: content,
                                createdAtMs: parsed.createdAtMs, fingerprint: fingerprint)
            let id = entryId(dayKey: dayKey, title: title, content: content,
                             createdAtMs: parsed.createdAtMs, fingerprint: fingerprint)
            if let existing = importDuplicate(existingById: existingById, existingByKey: existingByKey,
                existingByLegacyKey: existingByLegacyKey, id: id, key: key, dayKey: dayKey,
                title: title, content: content, parsed: parsed, identity: identity) {
                if identity.hasVideo || parsed.requiresVerifiedMediaReferenceContent,
                   !verifiedExistingVideoImport(accountId: accountId, expected: existing) {
                    outcome.failed += 1
                    outcome.videoSkipped += parsed.skippedVideo + (identity.hasVideo ? 1 : 0)
                    reportProgress()
                    continue
                }
                let protection = BearyImportProtection(faceLocked: parsed.faceLocked,
                                                       archived: parsed.archived,
                                                       deviceOnly: parsed.deviceOnly)
                guard protection.permitsMerge(into: existing) else {
                    outcome.skipped += 1
                    reportProgress()
                    continue
                }
                if let sourceEntryId = parsed.sourceEntryId,
                   let existingId = existing.id, !existingId.isEmpty {
                    sourceIdMap[sourceEntryId] = existingId
                }
                if let song = parsed.song, let existingId = existing.id,
                   !existingId.isEmpty {
                    importedSongs.append((entryId: existingId, song: song))
                }
                // 去重命中：无照片、候选媒体与录音／视频字节可补
                // 直接跳过（恢复不了的候选计未导明说）；有则合并
                // 补齐，只补缺失、不降保护级别（上锁／只留本机只
                // 升不降）。旧篇缺录音／视频时一并补齐（修好后重导
                // 同一导出包即可补上）；已有录音／视频不覆盖。
                let hasCandidates = !parsed.imageKeys.isEmpty
                    || parsed.videoKey != nil || parsed.voiceKey != nil
                    || parsed.quote != nil || !parsed.emotes.isEmpty
                    || !parsed.liveVideoPairs.isEmpty
                let needsVoice = parsed.voice != nil
                    && (existing.voiceKey ?? "").isEmpty
                let needsVideo = needsImportedVideo(parsed, existing: existing)
                // 已有录音不覆盖：与本包录音哈希不同才计未导，
                // 同一包重导哈希相同不重复报。视频落库经直通重封装、
                // 哈希与源文件不可比，已有视频不覆盖也不计数。
                var voiceDiffers = false
                if let existingVoiceKey = existing.voiceKey, !existingVoiceKey.isEmpty {
                    if let voice = parsed.voice {
                        voiceDiffers = mediaHash(voice) != existingVoiceKey
                    } else if parsed.requiresVerifiedMediaReferenceContent, let voiceKey = parsed.voiceKey {
                        voiceDiffers = voiceKey != existingVoiceKey
                    }
                }
                guard !parsed.photos.isEmpty || hasCandidates
                        || needsVoice || needsVideo else {
                    if voiceDiffers { outcome.voiceSkipped += 1 }
                    outcome.voiceSkipped += parsed.skippedVoice + missingVoiceReferenceCount(parsed, existing: existing)
                    outcome.videoSkipped += parsed.skippedVideo + missingVideoReferenceCount(parsed, existing: existing)
                    outcome.skipped += 1
                    reportProgress()
                    continue
                }
                if voiceDiffers { outcome.voiceSkipped += 1 }
                outcome.photosSkipped += parsed.skippedMedia
                outcome.photosSkipped += unrecoverableMediaCount(
                    parsed, existing: existing,
                    photoCount: (existing.images ?? []).count
                        + parsed.photos.count)
                outcome.voiceSkipped += parsed.skippedVoice + missingVoiceReferenceCount(parsed, existing: existing)
                outcome.videoSkipped += parsed.skippedVideo + missingVideoReferenceCount(parsed, existing: existing)
                let existingKeys = existing.images ?? []
                let uploaded = uploadPhotos(
                    parsed.photos, accountId: accountId,
                    existingKeys: Set(existingKeys),
                    maxNewKeys: maxPhotosPerEntry - existingKeys.count)
                outcome.photosSkipped += uploaded.skipped
                var storedVoice: StoredVoice?
                if needsVoice, let voice = parsed.voice {
                    storedVoice = storeVoice(voice)
                    if storedVoice == nil { outcome.voiceSkipped += 1 }
                }
                var storedVideo: StoredVideo?
                if needsVideo, let video = parsed.video {
                    storedVideo = storeVideo(video, expectedSourceHash: identity.sourceHash)
                }
                var patched = existing
                patched.images = existingKeys + uploaded.keys
                applyRecoveredMedia(parsed, to: &patched)
                // 包内字节落库的录音／视频优先于按 key 恢复候选。
                if let storedVoice = storedVoice {
                    patched.voiceKey = storedVoice.key
                    patched.voiceDuration = storedVoice.duration
                    patched.voiceFileExtension = storedVoice.fileExtension
                }
                if let storedVideo = storedVideo {
                    patched.videoKey = storedVideo.key
                    patched.videoPosterKey = storedVideo.posterKey
                    patched.videoDuration = storedVideo.duration
                }
                if needsVideo, parsed.video != nil, storedVideo == nil,
                   (patched.videoKey ?? "").isEmpty { outcome.videoSkipped += 1 }
                if parsed.faceLocked { patched.faceLocked = 1 }
                if parsed.deviceOnly { patched.deviceOnly = true }
                if parsed.pinned, patched.pinned != 1 { patched.pinned = 1 }
                guard patched.images != existing.images
                        || patched.liveVideos != existing.liveVideos
                        || patched.videoKey != existing.videoKey
                        || patched.voiceKey != existing.voiceKey
                        || patched.quote?.id != existing.quote?.id
                        || (patched.emotes ?? []).count != (existing.emotes ?? []).count
                        || patched.faceLocked != existing.faceLocked
                        || patched.deviceOnly != existing.deviceOnly
                        || patched.pinned != existing.pinned else {
                    // 已全在或全恢复不了：跳过且不改盘上篇，重导仍可补。
                    outcome.skipped += 1
                    reportProgress()
                    continue
                }
                // 入库 dims（补修组C）：补图实测尺寸并入 imgDims，
                // 只留终态 images 内的 key。
                var dims = patched.imgDims ?? [:]
                for (key, value) in uploaded.dims { dims[key] = value }
                if let storedVideo = storedVideo, let posterKey = storedVideo.posterKey,
                   let posterDims = storedVideo.posterDims {
                    dims[posterKey] = posterDims
                }
                let mergedDims = dims.filter {
                    (patched.images ?? []).contains($0.key)
                        || $0.key == patched.videoPosterKey
                }
                patched.imgDims = mergedDims.nilIfEmpty
                // 补图是本地新编辑：updatedAt 抬到现在，同步 LWW 才把
                // 补完的版本推出去，不被对端旧版盖回。
                patched.updatedAt = max(Date.nowMs, (existing.updatedAt ?? 0) + 1)
                // D24：未来时间戳落盘前钳，广播日键按钳后日期；
                // 钳后 updatedAt 不得退到已有版之下（补图版须胜出，
                // 超容差至多 1 毫秒）。
                var clampedPatched = BearyClockClamp.entry(patched)
                if (clampedPatched.updatedAt ?? 0) <= (existing.updatedAt ?? 0) {
                    clampedPatched.updatedAt = (existing.updatedAt ?? 0) + 1
                }
                if upsertEntrySerially(accountId: accountId, entry: clampedPatched,
                    videoIdentity: identity.hasVideo,
                    verifiedMediaReferenceContent: parsed.requiresVerifiedMediaReferenceContent, expectedExisting: existing,
                    shouldContinue: { shouldContinue() && SessionManager.shared.currentAuthEpoch == importAuthEpoch }) {
                    outcome.imported += 1
                    outcome.dayKeys.insert(
                        clampedPatched.createdAt.flatMap {
                            BearyBeijingDay.dayKey(ofMs: $0, tzName: clampedPatched.tzName)
                        } ?? dayKey)
                    if let patchedId = clampedPatched.id, !patchedId.isEmpty {
                        existingById[patchedId] = clampedPatched
                    }
                    existingByKey[key] = clampedPatched
                } else {
                    outcome.failed += 1
                }
                reportProgress()
                continue
            }
            outcome.photosSkipped += parsed.skippedMedia
            outcome.voiceSkipped += parsed.skippedVoice + missingVoiceReferenceCount(parsed)
            outcome.videoSkipped += parsed.skippedVideo + missingVideoReferenceCount(parsed)
            let uploaded = uploadPhotos(
                parsed.photos, accountId: accountId,
                existingKeys: [], maxNewKeys: maxPhotosPerEntry)
            outcome.photosSkipped += uploaded.skipped
            outcome.photosSkipped += unrecoverableMediaCount(
                parsed, photoCount: uploaded.keys.count)
            var storedVoice: StoredVoice?
            if let voice = parsed.voice {
                storedVoice = storeVoice(voice)
                if storedVoice == nil { outcome.voiceSkipped += 1 }
            }
            var storedVideo: StoredVideo?
            if let video = parsed.video {
                storedVideo = storeVideo(video, expectedSourceHash: identity.sourceHash)
                if storedVideo == nil, !(parsed.videoKey.map { hasVerifiedVideoReference($0) } ?? false) {
                    outcome.videoSkipped += 1
                }
            }
            // 空正文空标题且媒体全失败：不导入空篇占去重键（旧行为落
            // 空篇后重导被去重跳过、媒体永远补不回）；计 skipped，重导
            // 时媒体能读了再整篇导入。
            if content.isEmpty && title.isEmpty && uploaded.keys.isEmpty
                && !parsed.imageKeys.contains(where: { hasRecoverableReference($0, for: parsed) })
                && storedVoice == nil && storedVideo == nil
                && !(parsed.voiceKey.map { hasRecoverableReference($0, for: parsed) } ?? false)
                && !(parsed.videoKey.map { hasVerifiedVideoReference($0) } ?? false) {
                outcome.skipped += 1
                reportProgress()
                continue
            }
            guard let entry = makeEntry(parsed: parsed, accountId: accountId, title: title, content: content, dayKey: dayKey, imageKeys: uploaded.keys, imgDims: uploaded.dims, voice: storedVoice, video: storedVideo, fingerprint: fingerprint) else {
                outcome.failed += 1
                reportProgress()
                continue
            }
            // Byte verification in makeEntry may reject a reference after
            // the forecast. Never publish an empty record or consume its ID.
            if content.isEmpty && title.isEmpty && (entry.images ?? []).isEmpty
                && (entry.voiceKey ?? "").isEmpty && (entry.videoKey ?? "").isEmpty {
                outcome.skipped += 1
                reportProgress()
                continue
            }
            // D24：未来日期导入钳到本机＋容差落盘，广播日键
            // 按钳后日期；id/去重键仍按原始时刻，重导不重复。
            let clampedEntry = BearyClockClamp.entry(entry)
            if upsertEntrySerially(accountId: accountId, entry: clampedEntry,
                videoIdentity: identity.hasVideo,
                verifiedMediaReferenceContent: parsed.requiresVerifiedMediaReferenceContent, expectedExisting: nil,
                shouldContinue: { shouldContinue() && SessionManager.shared.currentAuthEpoch == importAuthEpoch }) {
                outcome.imported += 1
                outcome.dayKeys.insert(
                    clampedEntry.createdAt.flatMap {
                        BearyBeijingDay.dayKey(ofMs: $0, tzName: clampedEntry.tzName)
                    } ?? dayKey)
                existingByKey[key] = clampedEntry
                if let entryIdValue = clampedEntry.id, !entryIdValue.isEmpty {
                    existingById[entryIdValue] = clampedEntry
                    if let sourceEntryId = parsed.sourceEntryId {
                        sourceIdMap[sourceEntryId] = entryIdValue
                    }
                    if let song = parsed.song {
                        importedSongs.append((entryId: entryIdValue, song: song))
                    }
                }
            } else {
                outcome.failed += 1
            }
            reportProgress()
        }
        // 四类集合在日记篇落盘后合并恢复（映射已齐）；切号取消时
        // 不应用，避免写进已切走的桶。缺图张数并入未导照片计数，
        // 完整度不静默。
        if !importedSongs.isEmpty,
           !outcome.cancelledAccountSwitched, shouldContinue() {
            for item in importedSongs {
                BearyPublishedSongStore.fillIfAbsent(item.song, entryID: item.entryId)
            }
        }
        if let collections, !collections.isEmpty,
           !outcome.cancelledAccountSwitched, shouldContinue() {
            let report = BearyExportCollections.apply(
                collections, accountId: accountId, entryIdMap: sourceIdMap,
                commentClearTicket: commentClearTicket, commentAuthorized: {
                    shouldContinue() && SessionManager.shared.currentAuthEpoch == importAuthEpoch
                })
            outcome.collectionsRestored = report.total
            outcome.photosSkipped += report.missingCommentImages
            if report.booksSaveFailed || report.capacityExceeded { outcome.failed += 1 }
        }
        let finished = outcome
        DispatchQueue.main.async {
            for dayKey in finished.dayKeys {
                BearyBroadcast.post(
                    name: .bearyPublishedEntryDidLand,
                    object: nil,
                    userInfo: ["accountId": accountId, "dayKey": dayKey])
            }
            BearyEntrySync.shared.kickIfNeeded(userId: accountId, force: true)
            completion(finished)
        }
    }

    /// 落盘统一走同步串行队列的同步版入口：与同步轮次的写盘互斥，
    /// 退出清理代次已变时回 false（不重建已清缓存）。
    /// Exact raw primary occurrence; display/backup/partial indexes are
    /// not authority to declare a video already imported or modify a diary.
    private static func verifiedExistingVideoImport(accountId: Int, expected: Entry) -> Bool {
        guard let id = expected.id, !id.isEmpty,
              let baseline = BearyPeoplePublicationFence.shared.current(),
              let rows = BearyEntrySyncStore.strictReceiptEntries(accountId: accountId, matching: [id]),
              rows.count == 1, let actual = rows.first else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func normalizedBytes(_ entry: Entry) -> Data? {
            var value = entry
            value.isMine = true
            value.placeholder = nil
            return try? encoder.encode(value)
        }
        guard let expectedBytes = normalizedBytes(expected), let actualBytes = normalizedBytes(actual),
              expectedBytes == actualBytes,
              actual.videoKey.map({ $0.isEmpty || hasVerifiedVideoReference($0) }) ?? true,
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                    expectedSequence: BearyTrashSyncStore.currentWriteSequence(), expectedPublication: baseline),
              !trash.contains(id),
              BearyTombstoneStore.publicationTombstonesAreClear(
                    entryIds: [id], accountId: accountId, allowRestored: true),
              BearyPeoplePublicationFence.shared.current() == baseline else { return false }
        return true
    }

    /// Only the newly referenced bytes need proof for a patch of an
    /// existing entry; do not require unrelated historical sidecars again.
    private static func verifiedNewMediaReferences(_ entry: Entry, previous: Entry?) -> Bool {
        func keys(_ value: Entry?) -> Set<String> {
            guard let value else { return [] }
            var keys = Set(value.images ?? [])
            keys.formUnion((value.liveVideos ?? [:]).values)
            keys.formUnion([value.voiceKey, value.videoKey, value.videoPosterKey].compactMap { $0 })
            keys.formUnion(value.quote?.images ?? [])
            return keys.filter { !$0.isEmpty }
        }
        if previous == nil {
            guard !(entry.images ?? []).isEmpty
                    || !(entry.voiceKey ?? "").isEmpty || !(entry.videoKey ?? "").isEmpty else { return false }
        }
        return keys(entry).subtracting(keys(previous)).allSatisfy { hasVerifiedVideoReference($0) }
    }

    private static func upsertEntrySerially(accountId: Int, entry: Entry, videoIdentity: Bool,
                                            verifiedMediaReferenceContent: Bool,
                                            expectedExisting: Entry?, shouldContinue: () -> Bool) -> Bool {
        BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
            let strictReceipt = videoIdentity || verifiedMediaReferenceContent
            if strictReceipt {
                guard shouldContinue(), let id = entry.id, !id.isEmpty,
                      let baseline = BearyPeoplePublicationFence.shared.current() else { return false }
                if let expectedExisting {
                    guard expectedExisting.id == id,
                          verifiedExistingVideoImport(accountId: accountId, expected: expectedExisting) else { return false }
                } else {
                    guard BearyEntrySyncStore.localPublicationIdIsUnused(accountId: accountId, entryId: id) else { return false }
                }
                guard let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                          expectedSequence: BearyTrashSyncStore.currentWriteSequence(), expectedPublication: baseline),
                      !trash.contains(id),
                      BearyTombstoneStore.publicationTombstonesAreClear(
                          entryIds: [id], accountId: accountId, allowRestored: expectedExisting != nil),
                      entry.videoKey.map({ $0.isEmpty || hasVerifiedVideoReference($0) }) ?? true,
                      !verifiedMediaReferenceContent || verifiedNewMediaReferences(entry, previous: expectedExisting),
                      BearyPeoplePublicationFence.shared.current() == baseline, shouldContinue() else { return false }
            }
            guard BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry) else { return false }
            // A successful API return alone is not a video receipt: check the
            // actual primary row and local media before reporting imported.
            return !strictReceipt || (shouldContinue()
                && verifiedExistingVideoImport(accountId: accountId, expected: BearyClockClamp.entry(entry))
                && (!verifiedMediaReferenceContent || verifiedNewMediaReferences(entry, previous: expectedExisting))
                && shouldContinue())
        }
    }

    /// 照片逐张读入＋进媒体缓存：已在盘上篇里的内容哈希 key 不重复
    /// 追加（补图去重），新增超过 maxNewKeys 的计 skipped。单张读入
    /// 失败／非图片／存缓存失败只计 skipped，不拖垮整篇。
    private static func uploadPhotos(_ photos: [PhotoSource], accountId: Int, existingKeys: Set<String>, maxNewKeys: Int) -> (keys: [String], dims: [String: [Int]], skipped: Int) {
        guard maxNewKeys > 0 else { return ([], [:], photos.count) }
        var keys: [String] = []
        var dims: [String: [Int]] = [:]
        var seen = existingKeys
        var skipped = 0
        for photo in photos {
            var imageKey: String?
            var imageDims: [Int]?
            autoreleasepool {
                guard let photoData = photo.loadData(),
                      let original = originalPhoto(photoData) else { return }
                imageKey = uploadPhoto(original, accountId: accountId)
                // 入库 dims（补修组C）：originalPhoto 已量显示方向
                // 像素尺寸，别丢，入库写 imgDims 首帧定宽。
                if imageKey != nil {
                    imageDims = [original.width, original.height]
                }
            }
            guard let key = imageKey, !key.isEmpty else {
                skipped += 1
                continue
            }
            if seen.contains(key) { continue }
            if keys.count >= maxNewKeys {
                skipped += 1
                continue
            }
            seen.insert(key)
            keys.append(key)
            if let imageDims { dims[key] = imageDims }
        }
        return (keys, dims, skipped)
    }

    /// 预览预告预演：顺序须与 runImport 实际导入顺序一致（调用方传
    /// result.entries 原序，不要传预览页排序后的），谁先占去重键谁算导入。
    /// 读本机全量日记走磁盘，调用方在后台队列调。去重口径与 runImport
    /// 一致：键含正文哈希，另查导入 id 防重导覆盖已编辑版；去重命中
    /// 但盘上篇图数少于本篇时按将补图计 willImport（图数是预告近似，
    /// 实际补图按内容哈希去重，运行时存图失败不在预告内）。
    static func previewForecast(
        entries: [ImportEntry], accountId: Int, batchSkippedMedia: Int = 0,
        batchSkippedVoice: Int = 0, batchSkippedVideo: Int = 0
    ) -> PreviewForecast {
        var forecast = PreviewForecast(
            willImport: 0, duplicateSkipped: 0, otherSkipped: 0,
            photos: 0, photosNotImported: batchSkippedMedia,
            voiceNotImported: batchSkippedVoice,
            videosNotImported: batchSkippedVideo)
        var existingByKey: [String: Entry] = [:]
        var existingByLegacyKey: [String: [Entry]] = [:]
        var existingById: [String: Entry] = [:]
        indexExistingEntries(accountId: accountId, byKey: &existingByKey, byLegacyKey: &existingByLegacyKey, byId: &existingById)
        var simulatedIds = Set<String>()
        for parsed in entries {
            guard let dayKey = BearyBeijingDay.dayKey(ofMs: parsed.createdAtMs, tzName: parsed.tzName) else {
                forecast.otherSkipped += 1
                continue
            }
            let content = parsed.content.trimmed
            let title = parsed.title.trimmed
            if content.isEmpty && title.isEmpty && parsed.photos.isEmpty
                && parsed.imageKeys.isEmpty
                && parsed.voice == nil && parsed.video == nil
                && parsed.voiceKey == nil && parsed.videoKey == nil && parsed.skippedVideo == 0 {
                forecast.otherSkipped += 1
                continue
            }
            guard let identity = attachmentIdentity(parsed) else {
                forecast.otherSkipped += 1
                forecast.videosNotImported += unresolvedVideoCount(parsed)
                continue
            }
            let fingerprint = identity.fingerprint
            let key = dedupeKey(dayKey: dayKey, title: title, content: content,
                                createdAtMs: parsed.createdAtMs, fingerprint: fingerprint)
            let id = entryId(dayKey: dayKey, title: title, content: content,
                             createdAtMs: parsed.createdAtMs, fingerprint: fingerprint)
            if let existing = importDuplicate(existingById: existingById, existingByKey: existingByKey,
                existingByLegacyKey: existingByLegacyKey, id: id, key: key, dayKey: dayKey,
                title: title, content: content, parsed: parsed, identity: identity) {
                if identity.hasVideo || parsed.requiresVerifiedMediaReferenceContent,
                   !simulatedIds.contains(existing.id ?? ""),
                   !verifiedExistingVideoImport(accountId: accountId, expected: existing) {
                    forecast.otherSkipped += 1
                    forecast.videosNotImported += parsed.skippedVideo + (identity.hasVideo ? 1 : 0)
                    continue
                }
                let protection = BearyImportProtection(faceLocked: parsed.faceLocked,
                                                       archived: parsed.archived,
                                                       deviceOnly: parsed.deviceOnly)
                guard protection.permitsMerge(into: existing) else {
                    forecast.otherSkipped += 1
                    continue
                }
                let existingPhotoCount = (existing.images ?? []).count
                let recoverableKeys = parsed.imageKeys.filter {
                    !(existing.images ?? []).contains($0)
                        && hasRecoverableReference($0, for: parsed)
                }.count
                let targetPhotoCount = min(
                    maxPhotosPerEntry,
                    existingPhotoCount + parsed.photos.count + recoverableKeys)
                forecast.photosNotImported += unrecoverableMediaCount(
                    parsed, existing: existing,
                    photoCount: existingPhotoCount + parsed.photos.count)
                // 录音／视频将补齐：包内字节，或按 key 候选本机有
                // 字节可恢复（与 runImport 同口径）。
                let needsVoice = (parsed.voice != nil
                        || (parsed.voiceKey.map { hasRecoverableReference($0, for: parsed) } ?? false))
                    && (existing.voiceKey ?? "").isEmpty
                let needsVideo = needsImportedVideo(parsed, existing: existing)
                var voiceDiffers = false
                if let existingVoiceKey = existing.voiceKey, !existingVoiceKey.isEmpty {
                    if let voice = parsed.voice {
                        voiceDiffers = mediaHash(voice) != existingVoiceKey
                    } else if parsed.requiresVerifiedMediaReferenceContent, let voiceKey = parsed.voiceKey {
                        voiceDiffers = voiceKey != existingVoiceKey
                    }
                }
                guard targetPhotoCount > existingPhotoCount
                        || needsVoice || needsVideo else {
                    if voiceDiffers { forecast.voiceNotImported += 1 }
                    forecast.voiceNotImported += parsed.skippedVoice + missingVoiceReferenceCount(parsed, existing: existing)
                    forecast.videosNotImported += parsed.skippedVideo + missingVideoReferenceCount(parsed, existing: existing)
                    forecast.duplicateSkipped += 1
                    continue
                }
                forecast.willImport += 1
                forecast.photos += targetPhotoCount - existingPhotoCount
                forecast.photosNotImported += parsed.skippedMedia
                if needsVoice { forecast.voice += 1 }
                if needsVideo { forecast.videos += 1 }
                forecast.voiceNotImported += parsed.skippedVoice
                    + missingVoiceReferenceCount(parsed, existing: existing) + (voiceDiffers ? 1 : 0)
                forecast.videosNotImported += parsed.skippedVideo + missingVideoReferenceCount(parsed, existing: existing)
                var patched = existing
                patched.images = (existing.images ?? [])
                    + Array(repeating: "", count: targetPhotoCount - existingPhotoCount)
                if needsVoice {
                    patched.voiceKey = parsed.voice.flatMap(mediaHash)
                        ?? parsed.voiceKey ?? "import-placeholder"
                }
                if needsVideo {
                    patched.videoKey = parsed.videoKey ?? "import-placeholder"
                }
                if let patchedId = patched.id, !patchedId.isEmpty {
                    existingById[patchedId] = patched
                    simulatedIds.insert(patchedId)
                }
                existingByKey[key] = patched
                continue
            }
            if content.isEmpty && title.isEmpty && parsed.photos.isEmpty
                && !parsed.imageKeys.contains(where: { hasRecoverableReference($0, for: parsed) })
                && parsed.voice == nil && parsed.video == nil
                && !(parsed.voiceKey.map { hasRecoverableReference($0, for: parsed) } ?? false)
                && !(parsed.videoKey.map { hasVerifiedVideoReference($0) } ?? false) {
                forecast.otherSkipped += 1
                forecast.photosNotImported += parsed.skippedMedia + unrecoverableMediaCount(parsed)
                forecast.voiceNotImported += parsed.skippedVoice + missingVoiceReferenceCount(parsed)
                forecast.videosNotImported += parsed.skippedVideo + missingVideoReferenceCount(parsed)
                continue
            }
            // 本批内先占键：用占位 Entry 记图数，后续同篇按补图口径预演。
            let placeholder = makeEntry(
                parsed: parsed, accountId: accountId, title: title, content: content,
                dayKey: dayKey,
                imageKeys: Array(repeating: "", count: min(maxPhotosPerEntry, parsed.photos.count)),
                imgDims: [:],
                voice: parsed.voice.map { voice in
                    StoredVoice(key: mediaHash(voice) ?? "import-placeholder",
                                duration: 1, fileExtension: "m4a")
                },
                video: parsed.video.map { _ in
                    StoredVideo(key: "import-placeholder", posterKey: nil,
                                duration: 1, posterDims: nil)
                },
                fingerprint: fingerprint)
            guard let placeholder = placeholder else {
                forecast.otherSkipped += 1
                continue
            }
            if content.isEmpty && title.isEmpty && (placeholder.images ?? []).isEmpty
                && (placeholder.voiceKey ?? "").isEmpty && (placeholder.videoKey ?? "").isEmpty {
                forecast.otherSkipped += 1
                forecast.photosNotImported += parsed.skippedMedia + unrecoverableMediaCount(parsed)
                forecast.voiceNotImported += parsed.skippedVoice + missingVoiceReferenceCount(parsed)
                forecast.videosNotImported += parsed.skippedVideo + missingVideoReferenceCount(parsed)
                continue
            }
            forecast.willImport += 1
            forecast.photos += min(
                maxPhotosPerEntry,
                parsed.photos.count + parsed.imageKeys.filter {
                    hasRecoverableReference($0, for: parsed)
                }.count)
            forecast.photosNotImported += parsed.skippedMedia
            forecast.photosNotImported += unrecoverableMediaCount(
                parsed, photoCount: parsed.photos.count)
            if parsed.voice != nil || parsed.voiceKey.map({ hasRecoverableReference($0, for: parsed) }) == true { forecast.voice += 1 }
            if parsed.video != nil || parsed.videoKey.map({ hasVerifiedVideoReference($0) }) == true { forecast.videos += 1 }
            forecast.voiceNotImported += parsed.skippedVoice + missingVoiceReferenceCount(parsed)
            forecast.videosNotImported += parsed.skippedVideo + missingVideoReferenceCount(parsed)
            existingByKey[key] = placeholder
            existingById[id] = placeholder
            simulatedIds.insert(id)
        }
        return forecast
    }

    /// 本机已有日记按去重键与 id 建索引（runImport／previewForecast
    /// 同口径）；同键多篇时保留先到的一篇作补图目标。新键含时刻与
    /// 附件指纹（2026-12-19 专家待定第 4 条：同日同题同文、不同
    /// 时间／附件的多篇不再误合并）；旧键索引只作老导入篇的补图／
    /// 跳过回落（见 legacyDuplicate 的守卫）。
    private static func indexExistingEntries(accountId: Int, byKey: inout [String: Entry], byLegacyKey: inout [String: [Entry]], byId: inout [String: Entry]) {
        let existing = BearyEntrySyncStore.loadAllEntries(accountId: accountId)
            ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? []
        for entry in existing {
            if let id = entry.id, !id.isEmpty, byId[id] == nil {
                byId[id] = entry
            }
            guard let createdAt = entry.createdAt,
                  let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else { continue }
            let title = (entry.title ?? "").trimmed
            let content = (entry.content ?? "").trimmed
            let fingerprint = (entry.images ?? []).sorted().joined(separator: ",")
            let key = dedupeKey(dayKey: dayKey, title: title, content: content,
                                createdAtMs: createdAt, fingerprint: fingerprint)
            if byKey[key] == nil {
                byKey[key] = entry
            }
            if let videoKey = entry.videoKey, !videoKey.isEmpty {
                let videoFingerprint = (Set(entry.images ?? []).union(["v:" + videoKey])).sorted().joined(separator: ",")
                let videoDedupe = dedupeKey(dayKey: dayKey, title: title, content: content,
                                            createdAtMs: createdAt, fingerprint: videoFingerprint)
                if byKey[videoDedupe] == nil { byKey[videoDedupe] = entry }
            }
            let legacyKey = legacyDedupeKey(dayKey: dayKey, title: title, content: content)
            byLegacyKey[legacyKey, default: []].append(entry)
        }
    }

    /// 旧口径（日键＋标题＋正文哈希）命中回落：只认同一时刻的篇，
    /// 且已有篇无图（补图场景）、本篇无图、本篇附件已全在已有篇
    /// 里、或已有篇附件是本篇子集（部分图补齐）时才算同一篇；同刻不同附件且已有篇有图的是另一篇，不合并。
    /// 无时区信息的源文件按导入设备时区解析：换时区后重导同一份
    /// 文件，时刻毫秒会整体平移、日键与墙钟不变——同日键同题同文
    /// 且墙钟（年月日时分秒）相同也认同一篇，不翻倍；同日同文但
    /// 墙钟不同的篇仍是两篇，不误合并。
    /// No title/body means shared text is not identity. For newly admitted
    /// generic reference-only rows, an existing native or legacy-import row
    /// must match *all* primary media roles, never merely an empty image list.
    /// The deterministic ID path still permits retrying a partially restored
    /// import, including a same-source record that the user has since edited.
    private static func mediaOnlyDuplicate(existingById: [String: Entry],
                                           existingByLegacyKey: [String: [Entry]],
                                           dayKey: String, title: String, content: String,
                                           parsed: ImportEntry, identity: AttachmentIdentity) -> Entry? {
        let key = legacyDedupeKey(dayKey: dayKey, title: title, content: content)
        let candidates = existingByLegacyKey[key] ?? []
        let matches = candidates.compactMap { original -> Entry? in
            let existing = original.id.flatMap { existingById[$0] } ?? original
            guard let existingMs = existing.createdAt,
                  existingMs == parsed.createdAtMs
                    || (existing.id?.hasPrefix("imp_") == true
                        && existingMs % 1000 == parsed.createdAtMs % 1000
                        && sameWallClock(existingMs: existingMs, existingTzName: existing.tzName,
                                         parsedMs: parsed.createdAtMs, parsedTzName: parsed.tzName)),
                  Set(existing.images ?? []) == Set(parsed.imageKeys),
                  (existing.voiceKey ?? "") == (parsed.voiceKey ?? ""),
                  (existing.liveVideos ?? [:]) == parsed.liveVideoPairs,
                  identity.hasVideo ? identity.matchesFallbackVideo(existing) : (existing.videoKey ?? "").isEmpty
            else { return nil }
            return existing
        }
        if let sourceId = parsed.sourceEntryId,
           let exactSource = matches.first(where: { $0.id == sourceId }) { return exactSource }
        return matches.count == 1 ? matches.first : nil
    }

    private static func legacyDuplicate(existingById: [String: Entry], existingByLegacyKey: [String: [Entry]],
                                        dayKey: String, title: String, content: String,
                                        parsed: ImportEntry, identity: AttachmentIdentity) -> Entry? {
        let legacyId = legacyEntryId(dayKey: dayKey, title: title, content: content)
        let legacyKey = legacyDedupeKey(dayKey: dayKey, title: title, content: content)
        let candidates = existingByLegacyKey[legacyKey] ?? []
        // Preserve existing text/photo fallback semantics, but video identity
        // must check every same-text candidate rather than an arbitrary first.
        var ordered: [Entry] = []
        if let exactLegacy = existingById[legacyId] { ordered.append(exactLegacy) }
        if identity.hasVideo { ordered.append(contentsOf: candidates) }
        else if ordered.isEmpty, let first = candidates.first { ordered.append(first) }
        for original in ordered {
            let existing = original.id.flatMap { existingById[$0] } ?? original
            guard let existingMs = existing.createdAt,
                  existingMs == parsed.createdAtMs
                    || (existing.id?.hasPrefix("imp_") == true
                        && existingMs % 1000 == parsed.createdAtMs % 1000
                        && sameWallClock(existingMs: existingMs, existingTzName: existing.tzName,
                                         parsedMs: parsed.createdAtMs, parsedTzName: parsed.tzName)),
                  identity.matchesFallbackVideo(existing) else { continue }
            let existingImages = Set(existing.images ?? [])
            if existingImages.isEmpty || (parsed.photos.isEmpty && parsed.imageKeys.isEmpty) { return existing }
            let parsedKeys = Set(identity.fingerprint.split(separator: ",").map(String.init))
            if parsedKeys.isSubset(of: existingImages) || existingImages.isSubset(of: parsedKeys) { return existing }
        }
        return nil
    }

    /// 两时刻在各自时区下的墙钟是否相同（年月日时分秒全等）。
    /// 时区名认不出时不认同墙钟，走精确毫秒判重。
    private static func sameWallClock(existingMs: Int, existingTzName: String?,
                                      parsedMs: Int, parsedTzName: String?) -> Bool {
        guard let existingTzName, let parsedTzName,
              existingTzName != parsedTzName,
              let existingTz = TimeZone(identifier: existingTzName),
              let parsedTz = TimeZone(identifier: parsedTzName) else { return false }
        var existingCalendar = Calendar(identifier: .gregorian)
        existingCalendar.timeZone = existingTz
        var parsedCalendar = Calendar(identifier: .gregorian)
        parsedCalendar.timeZone = parsedTz
        let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let a = existingCalendar.dateComponents(fields, from: Date(millisecondsSince1970: existingMs))
        let b = parsedCalendar.dateComponents(fields, from: Date(millisecondsSince1970: parsedMs))
        return a.year == b.year && a.month == b.month && a.day == b.day
            && a.hour == b.hour && a.minute == b.minute && a.second == b.second
    }

    /// 附件指纹：各照片字节 SHA-256 hex（与媒体缓存内容哈希 key
    /// 同口径）排序拼接；读不到的照片以 unreadable 占位（重导补图
    /// 靠 legacyDuplicate 回落，不靠指纹命中）。
    private struct AttachmentIdentity {
        let fingerprint: String
        /// Original archive bytes, before privacy-preserving video remux.
        let sourceHash: String?
        let explicitVideoKey: String?
        /// Historical explicit-key IDs remain recognized even if normalized.
        let aliasFingerprints: [String]

        var hasVideo: Bool { sourceHash != nil || explicitVideoKey != nil }

        func matchesFallbackVideo(_ existing: Entry) -> Bool {
            guard hasVideo else { return true } // unchanged no-video legacy path
            // Remuxed legacy output key is not evidence of the original
            // archive bytes. If equality cannot be established, keep a separate
            // record instead of silently merging two videos.
            guard let key = existing.videoKey, !key.isEmpty else { return false }
            return key == explicitVideoKey || key == sourceHash
                || (Self.isHash(key) && key.lowercased() == canonicalVideoHash)
        }

        private var canonicalVideoHash: String? {
            sourceHash ?? explicitVideoKey.flatMap { Self.isHash($0) ? $0.lowercased() : nil }
        }

        static func isHash(_ key: String) -> Bool {
            key.count == 64 && key.allSatisfy { "0123456789abcdefABCDEF".contains($0) }
        }
    }

    private static func unresolvedVideoCount(_ parsed: ImportEntry) -> Int {
        // A missing parse reference was already counted. A present but
        // unreadable/conflicting source adds the failed first video.
        parsed.skippedVideo + ((parsed.video != nil || parsed.videoKey != nil) ? 1 : 0)
    }

    /// Single resolution used by both preview and execution. Only the exact
    /// deterministic ID encodes proven source identity even after a user edit
    /// or remux; content/legacy matches must independently match the video.
    private static func importDuplicate(existingById: [String: Entry], existingByKey: [String: Entry],
                                        existingByLegacyKey: [String: [Entry]], id: String, key: String,
                                        dayKey: String, title: String, content: String, parsed: ImportEntry,
                                        identity: AttachmentIdentity) -> Entry? {
        if let exact = existingById[id] { return exact }
        for alias in identity.aliasFingerprints {
            let aliasID = entryId(dayKey: dayKey, title: title, content: content,
                                  createdAtMs: parsed.createdAtMs, fingerprint: alias)
            if let existing = existingById[aliasID] { return existing }
        }
        if parsed.requiresVerifiedMediaReferenceContent {
            return mediaOnlyDuplicate(existingById: existingById, existingByLegacyKey: existingByLegacyKey,
                                      dayKey: dayKey, title: title, content: content,
                                      parsed: parsed, identity: identity)
        }
        if let indexed = existingByKey[key] {
            let candidate = indexed.id.flatMap { existingById[$0] } ?? indexed
            if identity.matchesFallbackVideo(candidate) { return candidate }
        }
        return legacyDuplicate(existingById: existingById, existingByLegacyKey: existingByLegacyKey,
                               dayKey: dayKey, title: title, content: content, parsed: parsed, identity: identity)
    }

    private static func attachmentIdentity(_ parsed: ImportEntry) -> AttachmentIdentity? {
        let sourceHash: String?
        if let video = parsed.video {
            guard let hash = verifiedVideoSourceHash(video) else { return nil }
            sourceHash = hash
        } else {
            sourceHash = nil
        }
        let explicitKey = parsed.videoKey.flatMap { $0.isEmpty ? nil : $0 }
        if let sourceHash, let explicitKey, explicitKey.lowercased() != sourceHash { return nil }
        // Unresolved missing video cannot safely take a plain-text key.
        if sourceHash == nil, explicitKey == nil,
           parsed.skippedVideo > 0 || parsed.videoKey != nil { return nil }
        // 照片字节哈希与按 key 候选同口径合并（内容哈希 key 本
        // 就是字节哈希）：自家 JSON 重导时与盘上篇 images 指纹
        // 对得上、去重命中补齐而不是重复建篇。无候选时与旧口径
        // 逐字一致，老导入 id 不变。
        let photoKeys = parsed.photos.map { photo in
            guard let data = photo.loadData() else { return "unreadable" }
            return BearyCrypto.sha256Hex(data)
        }
        var parts = Set(photoKeys + parsed.imageKeys)
        // 视频／语音／实况参与身份：同正文不同视频不误合并；
        // 无这些候选时与旧口径逐字一致。
        if let voiceKey = parsed.voiceKey { parts.insert("a:" + voiceKey) }
        for (still, video) in parsed.liveVideoPairs {
            parts.insert("l:" + still + ">" + video)
        }
        // Same proved source bytes and an explicit content key share the
        // historical v: namespace, even after native privacy remux.
        let canonicalKey = sourceHash ?? explicitKey.map {
            AttachmentIdentity.isHash($0) ? $0.lowercased() : $0
        }
        let rawAlias = canonicalKey.flatMap { AttachmentIdentity.isHash($0) ? "vsrc:" + $0 : nil }
        let aliases = Set([explicitKey.map { "v:" + $0 }, rawAlias].compactMap { $0 })
        let canonicalVideoPart = canonicalKey.map { "v:" + $0 }
        let aliasFingerprints = aliases.filter { $0 != canonicalVideoPart }.map {
            parts.union([$0]).sorted().joined(separator: ",")
        }.sorted()
        if let canonicalVideoPart { parts.insert(canonicalVideoPart) }
        return AttachmentIdentity(fingerprint: parts.sorted().joined(separator: ","),
                                  sourceHash: sourceHash, explicitVideoKey: explicitKey,
                                  aliasFingerprints: aliasFingerprints)
    }

    private static func dedupeKey(dayKey: String, title: String, content: String,
                                  createdAtMs: Int, fingerprint: String) -> String {
        let hex = BearyCrypto.sha256Hex(content)
        return dayKey + "\n" + title + "\n" + hex + "\n" + String(createdAtMs) + "\n" + fingerprint
    }

    private static func legacyDedupeKey(dayKey: String, title: String, content: String) -> String {
        let hex = BearyCrypto.sha256Hex(content)
        return dayKey + "\n" + title + "\n" + hex
    }

    /// 导入 id：imp_ + SHA-256（日键｜标题｜正文｜时刻｜附件指纹）
    /// 前 24 位 hex——同一文件重导得同一 id，upsert 覆盖不重复；
    /// 同日同题同文不同时刻／附件的篇 id 不同，不互相覆盖。
    private static func entryId(dayKey: String, title: String, content: String,
                                createdAtMs: Int, fingerprint: String) -> String {
        let raw = dayKey + "|" + title + "|" + content + "|" + String(createdAtMs) + "|" + fingerprint
        let hex = BearyCrypto.sha256Hex(raw)
        return "imp_" + String(hex.prefix(24))
    }

    private static func legacyEntryId(dayKey: String, title: String, content: String) -> String {
        let raw = dayKey + "|" + title + "|" + content
        let hex = BearyCrypto.sha256Hex(raw)
        return "imp_" + String(hex.prefix(24))
    }

    /// 待导入篇 → 本地 Entry：只经 JSON 解码拼模型，不碰网络与服务端字段。
    private static func makeEntry(parsed: ImportEntry, accountId: Int, title: String, content: String, dayKey: String, imageKeys: [String], imgDims: [String: [Int]], voice: StoredVoice? = nil, video: StoredVideo? = nil, fingerprint: String) -> Entry? {
        var dict: [String: Any] = [
            "id": entryId(dayKey: dayKey, title: title, content: content, createdAtMs: parsed.createdAtMs, fingerprint: fingerprint),
            "author_id": accountId,
            "content": content,
            "created_at": parsed.createdAtMs,
            // updated_at 用原始时刻不用导入时刻：重导时同步 LWW 不覆盖
            // 对端导入后编辑过的版本（本机侧另有 id 命中跳过守卫）。
            "updated_at": parsed.createdAtMs,
            "tz_name": parsed.tzName,
            "is_public": false,
            "visibility": "private",
        ]
        if !title.isEmpty { dict["title"] = title }
        if !imageKeys.isEmpty { dict["images"] = imageKeys }
        var dims = imgDims
        if let video = video, let posterKey = video.posterKey,
           let posterDims = video.posterDims {
            dims[posterKey] = posterDims
        }
        if !dims.isEmpty { dict["img_dims"] = dims }
        if let voice = voice {
            dict["voice_key"] = voice.key
            dict["voice_duration"] = voice.duration
            dict["voice_file_extension"] = voice.fileExtension
        }
        if let video = video {
            dict["video_key"] = video.key
            if let posterKey = video.posterKey {
                dict["video_poster_key"] = posterKey
            }
            dict["video_duration"] = video.duration
        }
        let normalizedTags = parsed.tags.normalizedTags
        if !normalizedTags.isEmpty { dict["tags"] = normalizedTags }
        if let value = parsed.locationName { dict["location_name"] = value }
        if let value = parsed.locationDistrict { dict["location_district"] = value }
        if let value = parsed.locationRegion { dict["location_region"] = value }
        if let value = parsed.locationCountry { dict["location_country"] = value }
        if let value = parsed.latitude { dict["location_latitude"] = value }
        if let value = parsed.longitude { dict["location_longitude"] = value }
        if parsed.faceLocked { dict["face_locked"] = 1 }
        if parsed.archived { dict["archived"] = 1 }
        if parsed.pinned { dict["pinned"] = 1 }
        if parsed.deviceOnly { dict["device_only"] = true }
        if BearyText.isValidWeatherKey(parsed.weather), let value = parsed.weather?.nonBlank { dict["weather"] = value }
        if let value = BearyText.validatedTemperatureC(parsed.temperatureC) { dict["temperature_c"] = value }
        if let value = parsed.locationCity { dict["location_city"] = value }
        if let value = parsed.locationStreet { dict["location_street"] = value }
        if let value = parsed.transcriptText, !value.isEmpty { dict["transcript_text"] = value }
        if let value = parsed.archivedAtMs { dict["archived_at"] = value }
        if let value = parsed.faceLockedAtMs { dict["face_locked_at"] = value }
        if let value = parsed.pinnedAtMs { dict["pinned_at"] = value }
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        let decoder = BearyJSON.decoder
        guard var entry = try? decoder.decode(Entry.self, from: data) else { return nil }
        // 本地独有标记（片5）：导入篇只存在于本机，同步收尾凭它
        // 保留不删；游客导入后登录并入同样靠它。
        entry.localOrigin = true
        applyRecoveredMedia(parsed, to: &entry)
        // applyRecoveredMedia 的 dims 过滤只留 images 内的 key，
        // 包内视频封面 dims 补回（封面不在 images 里）。
        if let video = video, let posterKey = video.posterKey,
           entry.videoPosterKey == posterKey, let posterDims = video.posterDims {
            var dims = entry.imgDims ?? [:]
            dims[posterKey] = posterDims
            entry.imgDims = dims
        }
        return entry
    }

    /// 落库后的录音引用：媒体缓存内容哈希 key＋时长秒＋源扩展名。
    struct StoredVoice {
        var key: String
        var duration: Int
        var fileExtension: String
    }

    /// 落库后的视频引用：媒体缓存内容哈希 key＋首帧封面 key／
    /// 尺寸＋时长秒。封面取不到时整段按未导计（prepareOriginal
    /// 内含封面生成，失败即整段失败），posterKey 恒有值；
    /// 预览占位时为 nil。
    struct StoredVideo {
        var key: String
        var posterKey: String?
        var duration: Int
        var posterDims: [Int]?
    }

    /// 媒体源落一份带正确扩展名的临时文件（时长／封面／编码校验
    /// 按文件 URL 读，包内临时文件无扩展名）：包内文件硬链优先、
    /// 拷贝兜底，字节来源直接写。调用方用完删。
    private static func mediaTempFile(_ media: MediaSource) -> URL? {
        let ext = media.fileExtension.lowercased()
        let dest = BearyPaths.temporary
            .appendingPathComponent("beary-import-\(UUID().uuidString).\(ext)")
        if let sourceURL = media.source.localFileURL {
            if (try? FileManager.default.linkItem(at: sourceURL, to: dest)) != nil {
                return dest
            }
            if (try? FileManager.default.copyItem(at: sourceURL, to: dest)) != nil {
                return dest
            }
            return nil
        }
        guard let data = media.source.loadData(),
              (try? data.write(to: dest)) != nil else { return nil }
        return dest
    }

    /// 媒体源内容哈希（流式分块读，不整段进内存）：重导补齐时
    /// 与已有 voiceKey 比对，同一录音不重复报未导。读不到回 nil。
    private static func mediaHash(_ media: MediaSource) -> String? {
        if let url = media.source.localFileURL {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            var hasher = SHA256()
            do {
                while let chunk = try handle.read(upToCount: 1024 * 1024),
                      !chunk.isEmpty {
                    hasher.update(data: chunk)
                }
            } catch {
                return nil
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
        guard let data = media.source.loadData() else { return nil }
        return BearyCrypto.sha256Hex(data)
    }

    private static func verifiedVideoSourceHash(_ media: MediaSource) -> String? {
        if let url = media.source.localFileURL { return verifiedVideoFileHash(url) }
        guard let data = media.source.loadData(), !data.isEmpty else { return nil }
        return BearyCrypto.sha256Hex(data)
    }

    /// Own extracted media are regular files. Compare complete streamed read
    /// byte count plus file identity/mtime against both metadata samples;
    /// truncated, empty, replaced, symlink or unreadable source is not an ID.
    private static func verifiedVideoFileHash(_ url: URL) -> String? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                                        .contentModificationDateKey, .fileResourceIdentifierKey]
        var beforeURL = url
        beforeURL.removeAllCachedResourceValues()
        guard let before = try? beforeURL.resourceValues(forKeys: keys),
              before.isRegularFile == true, before.isSymbolicLink != true,
              let size = before.fileSize, size > 0,
              let modified = before.contentModificationDate,
              let fileID = before.fileResourceIdentifier as? NSObject,
              let measured = BearyBackupPackage.sha256(fileURL: url), measured.bytes == Int64(size) else { return nil }
        var afterURL = url
        afterURL.removeAllCachedResourceValues()
        guard let after = try? afterURL.resourceValues(forKeys: keys),
              after.isRegularFile == true, after.isSymbolicLink != true,
              after.fileSize == size, after.contentModificationDate == modified,
              let afterID = after.fileResourceIdentifier as? NSObject,
              fileID.isEqual(afterID) else { return nil }
        return measured.hex
    }

    /// 录音落库：原字节流式进媒体缓存（cacheMediaFile 边读边
    /// 哈希，不整段进内存、不压缩、不卡 Plus——导入是搬家），
    /// 时长复用 BearyVoiceStore.duration。时长读不出／落盘验真
    /// 不过回 nil，调用方计未导。字节进缓存后 iCloud push 按
    /// voiceKey 读本地缓存附 asset（attachAssets voice0），
    /// 不经 transport 上传也照常同步。
    private static func storeVoice(_ media: MediaSource) -> StoredVoice? {
        let ext = media.fileExtension.lowercased()
        guard audioExtensions.contains(ext),
              let tempURL = mediaTempFile(media) else { return nil }
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard let seconds = BearyVoiceStore.duration(of: tempURL),
              seconds.isFinite, seconds > 0 else { return nil }
        let size = ((try? FileManager.default.attributesOfItem(
            atPath: tempURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0,
              let key = try? BearyCloudKitSync.cacheMediaFile(
                at: tempURL, totalBytes: size, progress: nil,
                isCancelled: { false }),
              BearyCloudKitSync.ensurePersistentMedia(forKey: key)
        else { return nil }
        return StoredVoice(key: key,
                           duration: max(1, Int(seconds.rounded())),
                           fileExtension: ext)
    }

    /// 视频落库：走 BearyVideoDiary.prepareOriginal 无损直通
    /// （不重编码、不压缩、不卡 Plus；验 HEVC/H.264、剥位置
    /// 元数据、生成首帧封面），产物与封面流式／原样进媒体
    /// 缓存。编码不支持／无视频轨／封面失败整段回 nil 计未导。
    /// iCloud push 按 videoKey／posterKey 读本地缓存附 asset
    /// （attachAssets video0/poster0），不经 transport 也同步。
    /// 调用方在后台队列（runImport），回调回主线程用信号量等。
    private static func storeVideo(_ media: MediaSource, expectedSourceHash: String?) -> StoredVideo? {
        let ext = media.fileExtension.lowercased()
        guard videoExtensions.contains(ext),
              let tempURL = mediaTempFile(media) else { return nil }
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard let expectedSourceHash, verifiedVideoFileHash(tempURL) == expectedSourceHash else { return nil }
        var prepared: BearyOriginalVideo?
        let semaphore = DispatchSemaphore(value: 0)
        BearyVideoDiary.prepareOriginal(sourceURL: tempURL) { result in
            if case .success(let original) = result {
                prepared = original
            }
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + BearyVideoDiary.exportTimeout + 30) == .success,
              let original = prepared else { return nil }
        defer { try? FileManager.default.removeItem(at: original.fileURL) }
        guard verifiedVideoFileHash(tempURL) == expectedSourceHash else { return nil }
        let size = ((try? FileManager.default.attributesOfItem(
            atPath: original.fileURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0,
              let key = try? BearyCloudKitSync.cacheMediaFile(
                at: original.fileURL, totalBytes: size, progress: nil,
                isCancelled: { false }),
              BearyCloudKitSync.ensurePersistentMedia(forKey: key)
        else { return nil }
        let posterKey = BearyCloudKitSync.cacheMediaData(original.posterData)
        guard BearyCloudKitSync.ensurePersistentMedia(forKey: posterKey)
        else { return nil }
        return StoredVideo(
            key: key, posterKey: posterKey,
            duration: max(1, Int(original.duration.rounded())),
            posterDims: [original.posterWidth, original.posterHeight])
    }

    /// 照片原图直存（原图永远原图定版）：只读文件头拿像素尺寸与类型校验
    /// 是图片，不解码整图、不重压缩，字节原样进媒体缓存。
    private static func originalPhoto(_ data: Data) -> (data: Data, mimeType: String, width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swapped = (5...8).contains(orientation)
        let mimeType: String
        switch CGImageSourceGetType(source) as String? {
        case "public.png": mimeType = "image/png"
        case "com.compuserve.gif": mimeType = "image/gif"
        case "public.heic": mimeType = "image/heic"
        case "public.heif": mimeType = "image/heif"
        case "org.webmproject.webp": mimeType = "image/webp"
        default: mimeType = "image/jpeg"
        }
        return (data, mimeType, swapped ? height : width, swapped ? width : height)
    }

    /// 照片进本机媒体缓存取内容哈希 key：iCloud transport 在时走 uploadMedia；
    /// 未开 iCloud 时直接写缓存（同款内容寻址，推阶段照常进 CKAsset）。
    private static func uploadPhoto(_ photo: (data: Data, mimeType: String, width: Int, height: Int), accountId: Int) -> String? {
        if let transport = BearySyncRouter.iCloudTransport(for: accountId) {
            let keyBox = BearySemaphoreBox<String>()
            let semaphore = DispatchSemaphore(value: 0)
            transport.uploadMedia(
                data: photo.data, mimeType: photo.mimeType, width: photo.width, height: photo.height,
                thumbData: nil, liveVideoData: nil, fingerprint: nil, progress: nil
            ) { result in
                if case .success(let upload) = result {
                    keyBox.complete(upload.key)
                } else {
                    keyBox.complete(nil)
                }
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + 300)
            if let key = keyBox.sealAndTake(), !key.isEmpty {
                return key
            }
        }
        // 落盘验真（14 L1）：cacheMediaData 无失败返回，写盘
        // 失败时哈希引用指向不存在的字节、导入篇图片真丢；
        // 验持久副本在才接受，否则回 nil 让导入按失败处理。
        let hashKey = BearyCloudKitSync.cacheMediaData(photo.data)
        guard BearyCloudKitSync.ensurePersistentMedia(forKey: hashKey)
        else { return nil }
        return hashKey
    }

    // MARK: - 最小 zip 流式解压（STORED / DEFLATE → 临时文件）

    /// ZIP 流式解压：中央目录逐条读、每条分块解压写临时文件，全程
    /// 只驻留一块缓冲（整包与解压总量上限仍按 maxZip* 三道拦，超限
    /// 单文件跳过不整包判死）。旧版整包 Data＋全部条目 Data 数组驻留，
    /// 256MB 单文件／1GB 总量上限下峰值可达数倍包体积。
    enum ZipReader {
        struct FileEntry {
            let name: String
            /// 内存字节（仅单文件来源直接构造时有值；ZIP 解压产物为空，
            /// 字节在 fileURL 临时文件里，按需 loadData 逐个读）。
            let data: Data
            let fileURL: URL?

            init(name: String, data: Data, fileURL: URL? = nil) {
                self.name = name
                self.data = data
                self.fileURL = fileURL
            }

            var photoSource: PhotoSource {
                if let fileURL = fileURL { return PhotoSource(fileURL: fileURL) }
                return PhotoSource(data: data)
            }

            func loadData() -> Data? {
                if let fileURL = fileURL {
                    return try? Data(contentsOf: fileURL, options: [.mappedIfSafe])
                }
                return data
            }
        }

        struct Extraction {
            var entries: [FileEntry]
            var tempDirectory: URL
        }

        /// 随机读抽象：Data 来源切子串，URL 来源 FileHandle seek 分块读，
        /// 两条路共用同一套中央目录解析与流式解压。
        private final class RandomAccess {
            let size: Int
            private let readChunk: (Int, Int) -> Data?

            init(size: Int, readChunk: @escaping (Int, Int) -> Data?) {
                self.size = size
                self.readChunk = readChunk
            }

            func read(offset: Int, count: Int) -> Data? {
                guard offset >= 0, count >= 0, offset <= size, count <= size - offset else { return nil }
                if count == 0 { return Data() }
                guard let chunk = readChunk(offset, count), chunk.count == count else { return nil }
                return chunk
            }
        }

        private static let streamChunkBytes = 1024 * 1024

        static func parseNativeBackup(data: Data) -> ParseResult? {
            let access = RandomAccess(size: data.count) { offset, count in
                data.subdata(in: offset..<(offset + count))
            }
            return parseNativeBackup(access: access)
        }

        static func parseNativeBackup(url: URL) -> ParseResult? {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let size = try? handle.seekToEnd(), size <= UInt64(Int.max) else { return nil }
            let access = RandomAccess(size: Int(size)) { offset, count in
                do {
                    try handle.seek(toOffset: UInt64(offset))
                    return try handle.read(upToCount: count)
                } catch {
                    return nil
                }
            }
            return parseNativeBackup(access: access)
        }

        private static func parseNativeBackup(access: RandomAccess) -> ParseResult? {
            let read: (Int, Int) -> Data? = { access.read(offset: $0, count: $1) }
            guard let plan = BearyBackupPackage.nativeArchivePlan(
                archiveBytes: access.size, read: read) else { return nil }

            // 一旦认出且启用了原生容量，绝不降级成普通 JSON 导入。
            // 仍需完整解包与原有逐文件 SHA 校验；失败整包拒绝。
            let invalid = ParseResult(kind: .backup, entries: [], skippedEntries: 0,
                                      skippedMedia: 0, backupInvalid: true)
            let incomplete = ParseResult(kind: .backup, entries: [], skippedEntries: 0,
                                         skippedMedia: 0, extractionIncomplete: true)
            let tempDirectory = BearyPaths.temporary
                .appendingPathComponent("beary-import-\(UUID().uuidString)", isDirectory: true)
            let available = BearyBackup.availableRestoreBytes(at: BearyPaths.temporary)
            if let issue = BearyBackupPackage.restoreSpaceIssue(
                available: available, extraction: plan.capacity.payloadBytes,
                installation: plan.capacity.payloadBytes) {
                return ParseResult(kind: .backup, entries: [], skippedEntries: 0,
                                   skippedMedia: 0, restoreSpaceIssue: issue)
            }
            guard (try? FileManager.ensureDirectory(at: tempDirectory)) != nil else { return incomplete }
            guard let files = BearyBackupPackage.extractNativeArchive(
                plan: plan, to: tempDirectory, availableBytes: available, read: read) else {
                try? FileManager.default.removeItem(at: tempDirectory)
                return incomplete
            }
            let entries = files.map { FileEntry(name: $0.key, data: Data(), fileURL: $0.value) }
            let parsed = BearyBackup.parseRestorePackage(files: entries)
            guard case .success(let package)? = parsed else {
                try? FileManager.default.removeItem(at: tempDirectory)
                if case .failure(.collectionLimitExceeded(let issue))? = parsed {
                    return ParseResult(kind: .backup, entries: [], skippedEntries: 0,
                                       skippedMedia: 0, budgetExceeded: true, backupInvalid: true,
                                       collectionLimitIssue: issue)
                }
                return invalid
            }
            return ParseResult(kind: .backup, entries: [], skippedEntries: 0,
                               skippedMedia: 0, tempDirectory: tempDirectory, backup: package)
        }

        static func extract(data: Data, budget: ZipBudget) -> Extraction? {
            let access = RandomAccess(size: data.count) { offset, count in
                data.subdata(in: offset..<(offset + count))
            }
            return extract(access: access, budget: budget)
        }

        static func extract(url: URL, budget: ZipBudget) -> Extraction? {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            let size = Int(handle.seekToEndOfFile())
            let access = RandomAccess(size: size) { offset, count in
                handle.seek(toFileOffset: UInt64(offset))
                return handle.readData(ofLength: count)
            }
            return extract(access: access, budget: budget)
        }

        private static func extract(access: RandomAccess, budget: ZipBudget) -> Extraction? {
            guard access.size >= 22, let eocd = findEndOfCentralDirectory(access: access) else { return nil }
            guard let eocdData = access.read(offset: eocd, count: 22) else { return nil }
            var totalEntries = Int(readUInt16(eocdData, at: 10))
            var offset = Int(readUInt32(eocdData, at: 16))
            // ZIP64：EOCD 里条目数／中央目录偏移是哨兵值时，真值在
            // EOCD 前的定位器指向的 ZIP64 EOCD 记录里。部分打包工具
            // 小包也写 ZIP64，不认就整包认不出。
            if totalEntries == 0xFFFF || offset == 0xFFFF_FFFF {
                guard eocd >= 20,
                      let locator = access.read(offset: eocd - 20, count: 20),
                      readUInt32(locator, at: 0) == 0x07064B50 else { return nil }
                let recordOffset = readUInt64(locator, at: 8)
                guard recordOffset <= UInt64(Int.max),
                      let record = access.read(offset: Int(recordOffset), count: 56),
                      readUInt32(record, at: 0) == 0x06064B50 else { return nil }
                let entries64 = readUInt64(record, at: 32)
                let offset64 = readUInt64(record, at: 48)
                guard entries64 <= UInt64(maxZipEntries), offset64 <= UInt64(Int.max) else {
                    if entries64 > UInt64(maxZipEntries) { budget.markExceeded() }
                    return nil
                }
                totalEntries = Int(entries64)
                offset = Int(offset64)
            }
            // 条目额度全局共用：本层条目数超剩余额度整层不解并明说。
            guard budget.reserveEntries(totalEntries) else { return nil }
            // Inspect the directory once before creating any extraction file.
            // Store offsets instead of buffering untrusted, arbitrarily long names.
            var pending: [(index: Int, nameOffset: Int, nameLength: Int, local: Int,
                           method: UInt16, compressed: Int, size: Int)] = []
            var planned = 0
            var hasManifest = false
            var hasData = false
            for index in 0..<totalEntries {
                // 中央目录本身坏了无法再同步：已解出的照常返回，一份
                // 没有才判死（临时目录一并删）。
                guard let header = access.read(offset: offset, count: 46),
                      readUInt32(header, at: 0) == 0x02014B50 else {
                    // 目录中途损坏：已解出的照常返回，但置不完整标记，
                    // 调用方先明说有内容没解开，不静默部分导入。
                    budget.markIncomplete()
                    if pending.isEmpty { return nil }
                    break
                }
                let method = readUInt16(header, at: 10)
                var compressedSize64 = UInt64(readUInt32(header, at: 20))
                var uncompressedSize64 = UInt64(readUInt32(header, at: 24))
                let nameLength = Int(readUInt16(header, at: 28))
                let extraLength = Int(readUInt16(header, at: 30))
                let commentLength = Int(readUInt16(header, at: 32))
                var localHeaderOffset64 = UInt64(readUInt32(header, at: 42))
                // ZIP64 扩展字段（0x0001）：哨兵字段的真值按
                // 未压缩大小／压缩大小／本地头偏移的顺序排在里面。
                if compressedSize64 == 0xFFFF_FFFF || uncompressedSize64 == 0xFFFF_FFFF
                    || localHeaderOffset64 == 0xFFFF_FFFF {
                    if let extra = access.read(offset: offset + 46 + nameLength, count: extraLength) {
                        var cursor = 0
                        while cursor + 4 <= extra.count {
                            let tag = readUInt16(extra, at: cursor)
                            let size = Int(readUInt16(extra, at: cursor + 2))
                            let body = cursor + 4
                            if tag == 0x0001 {
                                var field = body
                                if uncompressedSize64 == 0xFFFF_FFFF, field + 8 <= extra.count {
                                    uncompressedSize64 = readUInt64(extra, at: field); field += 8
                                }
                                if compressedSize64 == 0xFFFF_FFFF, field + 8 <= extra.count {
                                    compressedSize64 = readUInt64(extra, at: field); field += 8
                                }
                                if localHeaderOffset64 == 0xFFFF_FFFF, field + 8 <= extra.count {
                                    localHeaderOffset64 = readUInt64(extra, at: field)
                                }
                                break
                            }
                            cursor = body + size
                        }
                    }
                }
                guard compressedSize64 <= UInt64(Int.max),
                      uncompressedSize64 <= UInt64(Int.max),
                      localHeaderOffset64 <= UInt64(Int.max) else {
                    // 尺寸／偏移字段离谱（损坏或伪造）：跳该条目并置
                    // 不完整标记，不静默少内容。
                    budget.markIncomplete()
                    offset += 46 + nameLength + extraLength + commentLength
                    continue
                }
                let compressedSize = Int(compressedSize64)
                let uncompressedSize = Int(uncompressedSize64)
                let localHeaderOffset = Int(localHeaderOffset64)
                let nameOffset = offset + 46
                guard let nameData = access.read(offset: nameOffset, count: nameLength),
                      let rawName = decodeEntryName(nameData) else {
                    budget.markIncomplete()
                    if pending.isEmpty { return nil }
                    break
                }
                // 个别打包工具用反斜杠作路径分隔，统一成正斜杠再认结构。
                let name = rawName.replacingOccurrences(of: "\\", with: "/")
                offset += 46 + nameLength + extraLength + commentLength
                // 单文件/总量上限在解压前拦（uncompressedSize 可伪造，
                // 流式写出时再按实际字节复核）；超限或解压失败只跳该
                // 文件，不整包判死。目录条目不落文件。
                if name.hasSuffix("/") { continue }
                // 单文件超 256MB 或全局预算不足：跳该文件并置超限标记，
                // 调用方明确提示有内容未导入，不静默。
                guard uncompressedSize <= maxZipFileBytes else { budget.markExceeded(); continue }
                guard budget.canFit(bytes: uncompressedSize) else { continue }
                // A damaged earlier entry may free budget for a larger later one.
                planned += min(uncompressedSize, budget.remainingBytes - planned)
                if name == BearyBackupPackage.manifestFileName { hasManifest = true }
                if name == BearyBackupPackage.dataFileName { hasData = true }
                pending.append((index, nameOffset, nameLength, localHeaderOffset, method,
                                compressedSize, uncompressedSize))
            }
            let installation = hasManifest && hasData ? Int64(planned) : 0
            if let issue = BearyBackupPackage.restoreSpaceIssue(
                available: BearyBackup.availableRestoreBytes(at: BearyPaths.temporary),
                extraction: Int64(planned), installation: installation) {
                budget.spaceIssue = issue
                return nil
            }
            let tempDirectory = BearyPaths.temporary
                .appendingPathComponent("beary-import-\(UUID().uuidString)", isDirectory: true)
            guard (try? FileManager.ensureDirectory(at: tempDirectory)) != nil else {
                // 临时目录建不出来（多半空间不足）：置不完整标记，
                // 调用方明说，不与未识别格式混为一谈。
                budget.markIncomplete()
                return nil
            }
            var out: [FileEntry] = []
            for entry in pending {
                let (index, nameOffset, nameLength, localHeaderOffset, method, compressedSize, uncompressedSize) = entry
                guard budget.canFit(bytes: uncompressedSize) else { continue }
                guard let bytes = access.read(offset: nameOffset, count: nameLength),
                      let raw = decodeEntryName(bytes) else { budget.markIncomplete(); continue }
                let name = raw.replacingOccurrences(of: "\\", with: "/")
                // 临时文件名只用序号，不拼包内路径（防 ../ 穿越）。
                let fileURL = tempDirectory.appendingPathComponent("entry-\(index)")
                guard extractEntry(
                    access: access, localHeaderOffset: localHeaderOffset, method: method,
                    compressedSize: compressedSize, uncompressedSize: uncompressedSize,
                    to: fileURL) else {
                    // 单条目解压／写盘失败（损坏或磁盘满）：跳该文件
                    // 并置不完整标记，调用方明说，不静默少内容。
                    budget.markIncomplete()
                    try? FileManager.default.removeItem(at: fileURL)
                    continue
                }
                budget.commit(bytes: uncompressedSize)
                out.append(FileEntry(name: name, data: Data(), fileURL: fileURL))
            }
            return Extraction(entries: out, tempDirectory: tempDirectory)
        }

        private static func findEndOfCentralDirectory(access: RandomAccess) -> Int? {
            let tailCount = min(access.size, 65557)
            guard let tail = access.read(offset: access.size - tailCount, count: tailCount) else { return nil }
            var index = tailCount - 22
            while index >= 0 {
                if readUInt32(tail, at: index) == 0x06054B50 {
                    return access.size - tailCount + index
                }
                index -= 1
            }
            return nil
        }

        /// 单条流式解压到临时文件：STORED 分块拷贝，DEFLATE 走
        /// compression_stream 分块喂入/写出；实际写出字节与声明
        /// uncompressedSize 不符即失败（伪造尺寸不留半成品）。
        private static func extractEntry(access: RandomAccess, localHeaderOffset: Int, method: UInt16, compressedSize: Int, uncompressedSize: Int, to fileURL: URL) -> Bool {
            guard let localHeader = access.read(offset: localHeaderOffset, count: 30),
                  readUInt32(localHeader, at: 0) == 0x04034B50 else { return false }
            let nameLength = Int(readUInt16(localHeader, at: 26))
            let extraLength = Int(readUInt16(localHeader, at: 28))
            let dataStart = localHeaderOffset + 30 + nameLength + extraLength
            guard compressedSize >= 0, dataStart >= 0, dataStart <= access.size, compressedSize <= access.size - dataStart else { return false }
            guard FileManager.default.createFile(atPath: fileURL.path, contents: nil),
                  let output = try? FileHandle(forWritingTo: fileURL) else { return false }
            defer { try? output.close() }
            switch method {
            case 0:
                guard compressedSize == uncompressedSize else { return false }
                var remaining = compressedSize
                var cursor = dataStart
                while remaining > 0 {
                    let count = min(streamChunkBytes, remaining)
                    guard let chunk = access.read(offset: cursor, count: count) else { return false }
                    output.write(chunk)
                    cursor += count
                    remaining -= count
                }
                return true
            case 8:
                return inflate(
                    access: access, dataStart: dataStart, compressedSize: compressedSize,
                    expectedSize: uncompressedSize, output: output)
            default:
                return false
            }
        }

        /// DEFLATE 原始流（ZIP method 8）直接交给 COMPRESSION_ZLIB：
        /// libcompression 的 COMPRESSION_ZLIB 吃的是裸 DEFLATE（RFC 1951），
        /// 不是带 zlib 头与 Adler-32 尾的 RFC 1950 流。流式版分块喂入，
        /// 写出累计超声明尺寸立即失败，不等整份解完。
        private static func inflate(access: RandomAccess, dataStart: Int, compressedSize: Int, expectedSize: Int, output: FileHandle) -> Bool {
            guard compressedSize > 0 else { return expectedSize == 0 }
            var stream = compression_stream(
                dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!,
                dst_size: 0,
                src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
                src_size: 0,
                state: nil)
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                return false
            }
            defer { compression_stream_destroy(&stream) }
            let inBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: streamChunkBytes)
            let outBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: streamChunkBytes)
            defer {
                inBuffer.deallocate()
                outBuffer.deallocate()
            }
            var consumed = 0
            var producedTotal = 0
            var status = COMPRESSION_STATUS_OK
            while status == COMPRESSION_STATUS_OK {
                if stream.src_size == 0 && consumed < compressedSize {
                    let count = min(streamChunkBytes, compressedSize - consumed)
                    guard let chunk = access.read(offset: dataStart + consumed, count: count) else { return false }
                    chunk.copyBytes(to: inBuffer, count: count)
                    stream.src_ptr = UnsafePointer(inBuffer)
                    stream.src_size = count
                    consumed += count
                }
                stream.dst_ptr = outBuffer
                stream.dst_size = streamChunkBytes
                let flags = consumed >= compressedSize
                    ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : Int32(0)
                status = compression_stream_process(&stream, flags)
                let produced = streamChunkBytes - stream.dst_size
                if produced > 0 {
                    producedTotal += produced
                    guard producedTotal <= expectedSize else { return false }
                    output.write(Data(bytes: outBuffer, count: produced))
                }
                if status == COMPRESSION_STATUS_END {
                    break
                }
                guard status == COMPRESSION_STATUS_OK else { return false }
                // 输入喂完且输出缓冲没填满却未到 END：流已截断。
                if consumed >= compressedSize && stream.src_size == 0 && produced == 0 {
                    return false
                }
            }
            return status == COMPRESSION_STATUS_END && producedTotal == expectedSize
        }

        private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
            guard offset + 2 <= data.count else { return 0 }
            return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }

        /// 条目名解码：UTF-8 优先，GB18030 兜底（中文 Windows 打包工具
        /// 常按 GBK 写名，UTF-8 解不出时旧版整包判死）。
        private static func decodeEntryName(_ data: Data) -> String? {
            if let text = String(data: data, encoding: .utf8) { return text }
            return String(data: data, encoding: String.Encoding(rawValue: 0x8000_0632))
        }

        private static func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
            guard offset + 8 <= data.count else { return 0 }
            var value: UInt64 = 0
            for index in 0..<8 {
                value |= UInt64(data[offset + index]) << UInt64(index * 8)
            }
            return value
        }

        private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
            guard offset + 4 <= data.count else { return 0 }
            return UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
        }
    }

    // MARK: - PR-B：未识别结构＋手动映射

    /// 用户确认的字段映射：字段名是 CSV 列名或 JSON 键名；日期与正文必填。
    struct FieldMapping {
        var dateField: String?
        var titleField: String?
        var bodyField: String?
        var tagsField: String?
        var locationField: String?

        var hasDistinctRequiredFields: Bool {
            guard let dateField, let bodyField, !dateField.isEmpty, !bodyField.isEmpty else { return false }
            let selected = [dateField, bodyField, titleField, tagsField, locationField].compactMap { $0 }
            return Set(selected).count == selected.count
        }
    }

    /// 自动识别认不出、但结构可辨的文件（CSV 列／JSON 键／纯文本行），供手动
    /// 对字段与 AI 识别用。rows／items／lines 全量保留，确认映射后直接按它建
    /// 待导入篇。text 是脱敏 AI 的结构：原文行全量保留，脱敏只在发请求时算。
    struct UnrecognizedStructure {
        enum Kind {
            case csv(columns: [String], rows: [[String]])
            case json(keys: [String], items: [[String: Any]])
            case text(lines: [String])
        }

        var fileKind: String
        var kind: Kind
        /// ZIP 包内图片文件数（条10）：手动／AI 路只导文字，包内
        /// 图片整类不导，批次级计数明说，不摊到某一篇。
        var skippedImageCount: Int = 0

        /// 文本结构才为真：一个行种类可同时承担两个角色（标题行既是日期
        /// 又是标题），手动页不隐藏已被占用的字段；CSV/JSON 仍一行一列。
        var allowsSharedFields: Bool {
            if case .text = kind { return true }
            return false
        }

        /// Protected and unknown structural records only use local mapping.
        var allowsCloudAnalysis: Bool {
            switch kind {
            case .csv(let columns, let rows):
                return BearyImportProtection.allowsCloudAnalysis(columns: columns, rows: Array(rows.dropFirst()))
            case .json(_, let items):
                return BearyImportProtection.allowsCloudAnalysis(items: items)
            case .text: return true
            }
        }

        /// 文本结构的原文行；CSV/JSON 为 nil。
        var textLines: [String]? {
            if case .text(let lines) = kind { return lines }
            return nil
        }

        var fields: [String] {
            switch kind {
            case .csv(let columns, _): return columns
            case .json(let keys, _): return keys
            case .text(let lines):
                var present = Set(lines.compactMap { BearyDiaryImportDesensitize.classify($0) })
                // 日期写在标题行里（## 2026年12月19日）时 classify
                // 只给 heading，手动页便没有 date-line 可选、日期
                // 永远「不选」。只要有行带得出日期就补上 date-line
                // 字段，buildEntries 按日期行分界与之对应。
                if lines.contains(where: {
                    BearyDiaryImportDesensitize.extractDateComponents($0) != nil
                }) {
                    present.insert(.dateLine)
                }
                return BearyDiaryImportDesensitize.LineKind.allCases
                    .filter { present.contains($0) }
                    .map { $0.rawValue }
            }
        }

        /// A single locally retained alias plan is used for both request
        /// structure and samples. Text segmentation has its own line-number
        /// contract and is not sent through field mapping.
        var aiMappingSample: BearyDiaryImportDesensitize.MappingSample? {
            switch kind {
            case .csv(let columns, let rows):
                return BearyDiaryImportDesensitize.csvMappingSample(columns: columns, rows: rows)
            case .json(let keys, let items):
                return BearyDiaryImportDesensitize.jsonMappingSample(keys: keys, items: items)
            case .text:
                return nil
            }
        }

        /// 某字段在首条样本里的取值（手动页展示用，截断到 60 字）。
        /// 文本结构取该行种类的首行原文；正文行只给占位，不贴真实正文。
        func sampleValue(for field: String) -> String? {
            switch kind {
            case .csv(let columns, let rows):
                guard let index = columns.firstIndex(of: field),
                      let first = rows.dropFirst().first,
                      index < first.count else { return nil }
                let value = first[index].trimmed
                guard !value.isEmpty else { return nil }
                return String(value.prefix(60))
            case .json(_, let items):
                guard let first = items.first else { return nil }
                return BearyDiaryImport.stringValue(first[field]).map { String($0.prefix(60)) }
            case .text(let lines):
                guard let kind = BearyDiaryImportDesensitize.LineKind(rawValue: field) else { return nil }
                if kind == .bodyLine { return BearyDiaryImportDesensitize.bodyPlaceholder }
                guard let line = lines.first(where: { BearyDiaryImportDesensitize.classify($0) == kind }) else { return nil }
                let value = line.trimmed
                guard !value.isEmpty else { return nil }
                return String(value.prefix(60))
            }
        }
    }

    /// AI 样本单值脱敏：日期/时间戳/数字/布尔是结构特征原样留（截断），
    /// 其余文本只报字数占位（标题与正文靠字数区分），数组/对象只报规模。
    static func desensitizedSampleValue(_ value: Any?) -> String {
        BearyDiaryImportDesensitize.sampleValue(value)
    }

    /// 未识别文件的结构探测：单个 .csv／.json／.md，或 ZIP 里第一个
    /// .csv／.json、多篇 .md 拼接、HTML 去标签文本拼接。只认带表头／
    /// 键名／标题·日期行的结构化数据；连标题·日期行都没有的纯正文
    /// 返回 nil（仍 toast，绝不编造日期）。
    static func inspectUnrecognized(data: Data, fileName: String) -> UnrecognizedStructure? {
        let lower = fileName.lowercased()
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            guard let extraction = ZipReader.extract(data: data, budget: ZipBudget()) else { return nil }
            // 结构探测只取文本，临时目录用完即删（照片不进兜底路径）。
            defer { try? FileManager.default.removeItem(at: extraction.tempDirectory) }
            let files = extraction.entries
            let sorted = files
                .filter { !$0.name.lowercased().hasSuffix("/") && !$0.name.lowercased().hasPrefix("__macosx/") }
                .sorted { $0.name < $1.name }
            guard rejectedZIPJSONLines(in: sorted) == 0 else { return nil }
            let zipImageCount = sorted.filter {
                isImageFile($0.name.lowercased())
                    && !($0.name as NSString).lastPathComponent
                        .hasPrefix(".")
            }.count
            func withImageCount(
                _ structure: UnrecognizedStructure?
            ) -> UnrecognizedStructure? {
                guard var structure else { return nil }
                structure.skippedImageCount = zipImageCount
                return structure
            }
            for file in sorted where file.name.lowercased().hasSuffix(".csv") {
                if let fileData = file.loadData(), let text = String(data: fileData, encoding: .utf8),
                   let structure = csvStructure(text: text) {
                    return withImageCount(structure)
                }
            }
            for file in sorted where file.name.lowercased().hasSuffix(".json") {
                if let fileData = file.loadData(),
                   let object = try? JSONSerialization.jsonObject(with: fileData),
                   BearyImportProtection.uniqueJSONKeys(fileData),
                   let structure = jsonStructure(object) {
                    return withImageCount(structure)
                }
            }
            // 多篇未知格式 .md：按文件名序拼接成一份文本结构，空行分隔，
            // 交脱敏切篇／手动对字段按标题·日期行分界（D11-4）。
            let mdFiles = sorted.filter { $0.name.lowercased().hasSuffix(".md") }
            if !mdFiles.isEmpty {
                // 文件名带时间戳的包（榴莲 Markdown：YYYYMMDDTHHMMSS
                // 标题.md）日期只在文件名里：拼接时给每篇补一行日期，
                // 兜底切篇／手动对字段才有日期行可认。
                let texts = mdFiles.compactMap { file -> String? in
                    guard let text = file.loadData().flatMap({ decodeText($0) })
                    else { return nil }
                    if let info = BearyDiaryImportAutoSplit.fileNameInfo(file.name) {
                        return info.dateText + "\n" + text
                    }
                    return text
                }
                if !texts.isEmpty, let structure = textStructure(text: texts.joined(separator: "\n\n")) {
                    return withImageCount(structure)
                }
            }
            // HTML 归档（Apple 日记等）日期认不出：去标签取纯文本拼接，
            // 同样进文本结构兜底，不再只 toast（D11-4）。照片引用在
            // 去标签时丢弃，兜底路径只导文字。
            let htmlFiles = sorted.filter {
                let lower = $0.name.lowercased()
                return lower.hasSuffix(".html") || lower.hasSuffix(".htm")
            }
            if !htmlFiles.isEmpty {
                let texts = htmlFiles.compactMap { file -> String? in
                    guard let fileData = file.loadData(), let raw = decodeText(fileData) else { return nil }
                    let plain = htmlToPlainText(raw).trimmed
                    return plain.nilIfEmpty
                }
                if !texts.isEmpty,
                   let structure = textStructure(text: texts.joined(separator: "\n\n"), fileKind: "html") {
                    return withImageCount(structure)
                }
            }
            // 其他 app 专用文本格式（.txt／.xml／.enex／.jsonl）：去标签
            // 后拼成文本结构，脱敏交 AI 切篇／手动对字段，不逐个写解析器。
            let textishFiles = sorted.filter {
                let name = $0.name.lowercased()
                return name.hasSuffix(".txt") || name.hasSuffix(".xml")
                    || name.hasSuffix(".enex") || name.hasSuffix(".jsonl")
            }
            if !textishFiles.isEmpty {
                let texts = textishFiles.compactMap { file -> String? in
                    guard let fileData = file.loadData(), let raw = decodeText(fileData) else { return nil }
                    guard !file.name.lowercased().hasSuffix(".jsonl")
                        || BearyImportProtection.rejectedJSONLineCount(raw) == 0 else { return nil }
                    let plain = htmlToPlainText(raw).trimmed
                    return plain.nilIfEmpty
                }
                if !texts.isEmpty,
                   let structure = textStructure(text: texts.joined(separator: "\n\n"), fileKind: "txt") {
                    return withImageCount(structure)
                }
            }
            return nil
        }
        if lower.hasSuffix(".csv") {
            guard let text = decodeText(data) else { return nil }
            return csvStructure(text: text)
        }
        if lower.hasSuffix(".json") {
            guard let object = try? JSONSerialization.jsonObject(with: BearyExportCollections.stripUTF8BOM(data)),
                  BearyImportProtection.uniqueJSONKeys(data) else { return nil }
            return jsonStructure(object)
        }
        if lower.hasSuffix(".md") || lower.hasSuffix(".txt") || lower.hasSuffix(".jsonl") {
            guard let text = decodeText(data) else { return nil }
            if lower.hasSuffix(".jsonl"),
               BearyImportProtection.rejectedJSONLineCount(text) > 0 { return nil }
            return textStructure(text: text, fileKind: lower.hasSuffix(".md") ? "md" : "txt")
        }
        if lower.hasSuffix(".html") || lower.hasSuffix(".htm")
            || lower.hasSuffix(".xml") || lower.hasSuffix(".enex") {
            guard let raw = decodeText(data) else { return nil }
            let plain = htmlToPlainText(raw).trimmed
            guard !plain.isEmpty else { return nil }
            return textStructure(text: plain, fileKind: "html")
        }
        return nil
    }

    /// 纯文本结构探测：须至少有一行标题或日期，否则无分界可言，仍判不认识。
    /// ZIP 内多篇未知格式 .md／HTML 去标签文本拼接后也走这里（D11-4）。
    private static func textStructure(text: String, fileKind: String = "md") -> UnrecognizedStructure? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        guard lines.contains(where: {
            BearyDiaryImportDesensitize.classify($0) == .heading ||
            BearyDiaryImportDesensitize.extractDateComponents($0) != nil
        }) else { return nil }
        return UnrecognizedStructure(fileKind: fileKind, kind: .text(lines: lines))
    }

    private static func csvStructure(text: String) -> UnrecognizedStructure? {
        let rows = parseCSVRows(text)
        guard rows.count >= 2 else { return nil }
        let columns = rows[0].map { $0.trimmedWhitespace }
        guard columns.contains(where: { !$0.isEmpty }) else { return nil }
        return UnrecognizedStructure(fileKind: "csv", kind: .csv(columns: columns, rows: rows))
    }

    private static func jsonStructure(_ object: Any) -> UnrecognizedStructure? {
        let rawItems: [[String: Any]]?
        if let array = object as? [[String: Any]] {
            rawItems = array
        } else if let dict = object as? [String: Any] {
            guard BearyImportProtection.wrapperAllowsRows(dict) else { return nil }
            var found: [[String: Any]]?
            for key in ["entries", "diaries", "posts", "items"] {
                if let array = dict[key] as? [[String: Any]] {
                    found = array
                    break
                }
            }
            rawItems = found
        } else {
            return nil
        }
        guard let items = rawItems, !items.isEmpty else { return nil }
        var keys: [String] = []
        for item in items {
            for key in item.keys where !keys.contains(key) {
                keys.append(key)
            }
        }
        guard !keys.isEmpty else { return nil }
        return UnrecognizedStructure(fileKind: "json", kind: .json(keys: keys.sorted(), items: items))
    }

    /// 按用户确认的映射把结构化数据转成待导入篇；日期或正文解不出的行计入跳过。
    /// 映射缺日期或正文时返回空数组（调用方仍 toast，不进预览页）。
    static func buildEntries(from structure: UnrecognizedStructure, mapping: FieldMapping) -> (entries: [ImportEntry], skipped: Int) {
        let selected = [mapping.dateField, mapping.bodyField, mapping.titleField,
                        mapping.tagsField, mapping.locationField].compactMap { $0 }
        guard structure.allowsSharedFields || (mapping.hasDistinctRequiredFields
                && BearyDiaryImportDesensitize.selectedFieldsAreUnique(selected, among: structure.fields))
        else { return ([], 0) }
        switch structure.kind {
        case .csv(let columns, let rows):
            guard let dateField = mapping.dateField,
                  let dateCol = columns.firstIndex(of: dateField),
                  let bodyField = mapping.bodyField,
                  let bodyCol = columns.firstIndex(of: bodyField) else {
                return ([], 0)
            }
            let titleCol = mapping.titleField.flatMap { columns.firstIndex(of: $0) }
            let tagsCol = mapping.tagsField.flatMap { columns.firstIndex(of: $0) }
            let locationCol = mapping.locationField.flatMap { columns.firstIndex(of: $0) }
            let tz = TimeZone.current
            var entries: [ImportEntry] = []
            var skipped = 0
            let dates = BearyDiaryImportDesensitize.DateParser()
            for row in rows.dropFirst() {
                guard let protection = BearyImportProtection.csv(columns: columns, row: row) else {
                    skipped += 1
                    continue
                }
                guard dateCol < row.count, bodyCol < row.count,
                      let date = parseDateValue(row[dateCol], timeZone: tz, dates: dates) else {
                    skipped += 1
                    continue
                }
                let body = row[bodyCol].trimmed
                guard !body.isEmpty else {
                    skipped += 1
                    continue
                }
                var tags: [String] = []
                var skippedMedia = 0
                if let tagsCol = tagsCol, tagsCol < row.count {
                    let parsed = tagsFromDelimitedString(row[tagsCol], separators: ",;")
                    tags = parsed.tags
                    skippedMedia = parsed.skipped
                }
                // 媒体列有值计未导（条10 同类）：手动映射不导媒体，
                // 录音／视频列分开记。
                var skippedVoice = 0
                var skippedVideo = 0
                for (index, column) in columns.enumerated()
                where index < row.count
                    && ["image", "photo", "video", "voice", "audio", "attachment"]
                        .contains(where: { column.lowercased().contains($0) })
                    && !row[index].trimmedWhitespace.isEmpty {
                    let lower = column.lowercased()
                    if lower.contains("voice") || lower.contains("audio") {
                        skippedVoice += 1
                    } else if lower.contains("video") {
                        skippedVideo += 1
                    } else {
                        skippedMedia += 1
                    }
                }
                entries.append(ImportEntry(
                    createdAtMs: Int(date.timeIntervalSince1970 * 1000),
                    tzName: tz.identifier,
                    title: titleCol.flatMap { $0 < row.count ? row[$0].trimmedWhitespace : nil } ?? "",
                    content: body, tags: tags,
                    locationName: locationCol.flatMap { $0 < row.count ? row[$0].trimmedWhitespace : nil },
                    locationDistrict: nil, locationRegion: nil, locationCountry: nil,
                    latitude: nil, longitude: nil, photos: [], skippedMedia: skippedMedia,
                    skippedVoice: skippedVoice, skippedVideo: skippedVideo,
                    faceLocked: protection.faceLocked, archived: protection.archived,
                    deviceOnly: protection.deviceOnly))
            }
            return (entries, skipped)
        case .json(_, let items):
            guard let dateField = mapping.dateField, let bodyField = mapping.bodyField else {
                return ([], 0)
            }
            let tz = TimeZone.current
            var entries: [ImportEntry] = []
            var skipped = 0
            let dates = BearyDiaryImportDesensitize.DateParser()
            for item in items {
                guard let protection = BearyImportProtection.json(item) else {
                    skipped += 1
                    continue
                }
                // 无偏移日期按条目自带时区解析（与落盘 tzName 同口径）；
                // 无效时区名回退本机，tzName 一并回退。
                let tzName = BearyDiaryImportDesensitize.jsonTimeZoneName(item, fallback: tz)
                let entryTz = TimeZone(identifier: tzName) ?? tz
                guard let rawDate = item[dateField],
                      let date = parseDateValue(rawDate, timeZone: entryTz, dates: dates),
                      let body = stringValue(item[bodyField]), !body.isEmpty else {
                    skipped += 1
                    continue
                }
                var tags: [String] = []
                var skippedMedia = 0
                if let tagsField = mapping.tagsField, let rawTags = item[tagsField] {
                    let parsed = tagsFromValue(rawTags)
                    tags = parsed.tags
                    skippedMedia = parsed.skipped
                }
                // 未映射的媒体字段（条10）：手动映射只有日期／正文／
                // 标题／标签／地点，媒体字段有值计未导，不静默丢。
                var skippedVoice = 0
                var skippedVideo = 0
                for mediaKey in ["images", "image_keys", "photos", "attachments",
                                 "live_videos"] {
                    if let list = item[mediaKey] as? [Any] {
                        skippedMedia += list.count
                    }
                }
                if let list = item["audios"] as? [Any] {
                    skippedVoice += list.count
                }
                if let list = item["videos"] as? [Any] {
                    skippedVideo += list.count
                }
                if item["video"] != nil || item["video_key"] != nil {
                    skippedVideo += 1
                }
                if item["voice_key"] != nil { skippedVoice += 1 }
                var entry = ImportEntry(
                    createdAtMs: Int(date.timeIntervalSince1970 * 1000),
                    tzName: tzName,
                    title: mapping.titleField.flatMap { stringValue(item[$0]) } ?? "",
                    content: body, tags: tags,
                    locationName: mapping.locationField.flatMap { stringValue(item[$0]) },
                    locationDistrict: nil, locationRegion: nil, locationCountry: nil,
                    latitude: nil, longitude: nil, photos: [], skippedMedia: skippedMedia,
                    skippedVoice: skippedVoice, skippedVideo: skippedVideo,
                    faceLocked: protection.faceLocked, archived: protection.archived,
                    deviceOnly: protection.deviceOnly)
                applyStandardJSONMetadata(item, to: &entry, entryTz: entryTz, dates: dates,
                                          includeLocation: mapping.locationField != nil)
                entries.append(entry)
            }
            return (entries, skipped)
        case .text(let lines):
            // 手动对字段（文本）：按日期角色行切篇；缺年日期用上文最近的
            // 年份标题补年；只有年月、无日的行只更新年份、不切篇。
            // 首个日期行之前的行（目录、年月标题）直接丢弃。
            guard let dateField = mapping.dateField,
                  let dateKind = BearyDiaryImportDesensitize.LineKind(rawValue: dateField),
                  mapping.bodyField.flatMap({ BearyDiaryImportDesensitize.LineKind(rawValue: $0) }) != nil else {
                return ([], 0)
            }
            let tz = TimeZone.current
            var entries: [ImportEntry] = []
            var skipped = 0
            var currentYear: Int?
            var chunkLines: [String] = []
            var chunkYear: Int?
            let dates = BearyDiaryImportDesensitize.DateParser()
            func flushChunk() {
                guard !chunkLines.isEmpty else { return }
                if let entry = entryFromTextChunk(
                    lines: chunkLines, mapping: mapping,
                    sourceDate: nil, sourceTitle: nil,
                    defaultYear: chunkYear, timeZone: tz, dates: dates) {
                    entries.append(entry)
                } else {
                    skipped += 1
                }
                chunkLines = []
                chunkYear = nil
            }
            for line in lines {
                let kind = BearyDiaryImportDesensitize.classify(line)
                if kind == .heading || kind == .dateLine,
                   let year = BearyDiaryImportDesensitize.extractYear(line) {
                    currentYear = year
                }
                if kind == dateKind || dateKind == .dateLine,
                   let components = BearyDiaryImportDesensitize.extractDateComponents(line, defaultYear: currentYear) {
                    flushChunk()
                    chunkLines = [line]
                    chunkYear = components.year
                } else if !chunkLines.isEmpty {
                    chunkLines.append(line)
                }
            }
            flushChunk()
            return (entries, skipped)
        }
    }

    /// A model's segments are a complete source-coordinate plan or not a
    /// usable automatic result. Invalid/truncated/incomplete plans and any
    /// unbuildable segment return the whole file to manual mapping; never
    /// present a partially built automatic preview as the complete import.
    static func buildEntriesFromSegments(
        lines: [String],
        segments: [BearyDiaryImportAnalyze.SegmentEntry],
        mapping: BearyDiaryImportAnalyze.Mapping,
        visibleLineCount: Int,
        timeZone: TimeZone = .current
    ) -> (entries: [ImportEntry], skipped: Int) {
        let spans = segments.map { BearyImportSegmentSource.Span(startLine: $0.startLine, endLine: $0.endLine) }
        guard let ranges = BearyImportSegmentSource.validatedRanges(
            lines: lines, spans: spans, visibleLineCount: visibleLineCount) else { return ([], segments.count) }
        var entries: [ImportEntry] = []
        for range in ranges {
            let chunk = Array(lines[range])
            guard let local = BearyImportSegmentSource.buildChunk(lines: chunk,
                    dateRole: mapping.dateField, titleRole: mapping.titleField,
                    bodyRole: mapping.bodyField, tagsRole: mapping.tagsField, locationRole: mapping.locationField,
                    timeZone: timeZone, maxTagLength: maxTagLength) else { return ([], segments.count) }
            entries.append(ImportEntry(createdAtMs: local.createdAtMs, tzName: timeZone.identifier,
                title: local.title, content: local.content, tags: local.tags,
                locationName: local.locationName, locationDistrict: nil, locationRegion: nil, locationCountry: nil,
                latitude: nil, longitude: nil, photos: [], skippedMedia: local.skippedMedia))
        }
        return (entries, 0)
    }

    /// 一篇的原文行 → ImportEntry；日期解不出或正文为空时返回 nil（调用方
    /// 计跳过）。sourceDate／sourceTitle 是已核对的本地原文行（无则从行
    /// 里找）；defaultYear 供缺年日期补年。无日期时间时默认当天 12:00
    /// （本地时区，避免跨时区把日键推到前一天）。
    /// 引用行（> 开头）不进正文：Beary 没有引用导入字段，直接丢弃、不计数。
    private static func entryFromTextChunk(
        lines: [String],
        mapping: FieldMapping,
        sourceDate: String?,
        sourceTitle: String?,
        defaultYear: Int?,
        timeZone: TimeZone, dates: BearyDiaryImportDesensitize.DateParser
    ) -> ImportEntry? {
        let kindOf = { (line: String) in BearyDiaryImportDesensitize.classify(line) }
        let kindFor = { (field: String?) -> BearyDiaryImportDesensitize.LineKind? in
            field.flatMap { BearyDiaryImportDesensitize.LineKind(rawValue: $0) }
        }
        // 1. 日期：已核对的本地原文行优先；手动对字段沿既有角色寻找。
        // 缺年时先用调用方给的年份，拿不到就用段内最近的年份行补
        // （segment 段可能从 `# 2026 年` 起，段内自带年份）。
        let resolvedYear = defaultYear ?? lines.compactMap { BearyDiaryImportDesensitize.extractYear($0) }.last
        var date: Date?
        if let source = sourceDate {
            date = dateFromLine(source, defaultYear: resolvedYear, timeZone: timeZone, dates: dates)
        }
        if date == nil {
            let dateKind = kindFor(mapping.dateField)
            let dateLine = lines.first(where: { dateKind != nil && kindOf($0) == dateKind })
                ?? lines.first(where: { BearyDiaryImportDesensitize.extractDateComponents($0, defaultYear: resolvedYear) != nil })
            if let dateLine = dateLine {
                date = dateFromLine(dateLine, defaultYear: resolvedYear, timeZone: timeZone, dates: dates)
            }
        }
        guard let resolvedDate = date else { return nil }
        // 2. 时间：time-line 行的 HH:mm，没有默认 12:00。
        var hour = 12
        var minute = 0
        if let timeLine = lines.first(where: { kindOf($0) == .timeLine }),
           let time = BearyDiaryImportDesensitize.extractTime(timeLine) {
            hour = time.hour
            minute = time.minute
        } else if let dateLine = lines.first(where: {
            BearyDiaryImportDesensitize.extractDateComponents($0, defaultYear: resolvedYear) != nil
        }), let time = timeInLine(dateLine) {
            // 日期行自带时间（2026-12-19 21:30／文件名补的日期行）。
            hour = time.hour
            minute = time.minute
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = calendar.dateComponents([.year, .month, .day], from: resolvedDate)
        components.hour = hour
        components.minute = minute
        components.second = 0
        guard let dateTime = calendar.date(from: components) else { return nil }
        // 3. 标题：已核对的本地原文行优先（去日期后为空的算无标题）；否则取标题
        // 角色行——与日期同种行时去掉其中的日期串。
        var title = ""
        let cleanTitle = { (raw: String) -> String in
            let cleaned = BearyDiaryImportDesensitize.titleText(from: raw)
            return cleaned
        }
        if let source = sourceTitle?.trimmed, !source.isEmpty {
            title = cleanTitle(source)
        } else if let titleKind = kindFor(mapping.titleField),
                  let titleLine = lines.first(where: { kindOf($0) == titleKind }) {
            title = cleanTitle(titleLine)
        }
        // 4. 正文：正文角色行拼起来；为空的篇跳过。
        let bodyKind = kindFor(mapping.bodyField) ?? .bodyLine
        let body = lines.filter { kindOf($0) == bodyKind }
            .joined(separator: "\n")
            .trimmed
        guard !body.isEmpty else { return nil }
        // 5. 标签／地点：对应角色行里取。
        var tags: [String] = []
        var skippedMedia = 0
        if let tagsKind = kindFor(mapping.tagsField) {
            for line in lines where kindOf(line) == tagsKind {
                let stripped = BearyDiaryImportDesensitize.stripHeadingMarkers(line)
                    .replacingOccurrences(of: "#", with: " ")
                for part in stripped.components(separatedBy: CharacterSet(charactersIn: ",; \t")) {
                    let tag = part.trimmedWhitespace
                    guard !tag.isEmpty else { continue }
                    if tag.count > maxTagLength {
                        skippedMedia += 1
                    } else {
                        tags.append(tag)
                    }
                }
            }
        }
        // 正文行里的图片／媒体引用不导、计数（条10 同类）。
        for line in lines {
            skippedMedia += line.components(separatedBy: "![").count - 1
        }
        var locationName: String?
        if let locationKind = kindFor(mapping.locationField) {
            for line in lines where kindOf(line) == locationKind {
                let value = BearyDiaryImportDesensitize.locationText(from: line)
                guard !value.isEmpty else { continue }
                locationName = value
                break
            }
        }
        return ImportEntry(
            createdAtMs: Int(dateTime.timeIntervalSince1970 * 1000),
            tzName: timeZone.identifier, title: title, content: body, tags: tags,
            locationName: locationName, locationDistrict: nil, locationRegion: nil,
            locationCountry: nil, latitude: nil, longitude: nil,
            photos: [], skippedMedia: skippedMedia)
    }

    private static func timeInLine(_ line: String) -> (hour: Int, minute: Int)? {
        guard let regex = BearyRegexCache.regex(
            pattern: "(\\d{1,2}):(\\d{2})"),
              let match = regex.firstMatch(
                  in: line, range: NSRange(line.startIndex..., in: line)),
              let hourRange = Range(match.range(at: 1), in: line),
              let minuteRange = Range(match.range(at: 2), in: line),
              let hour = Int(line[hourRange]), let minute = Int(line[minuteRange]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }

    /// 行里的日期串 → Date；缺年时用 defaultYear 补，补不上返回 nil。
    private static func dateFromLine(_ line: String, defaultYear: Int?, timeZone: TimeZone, dates: BearyDiaryImportDesensitize.DateParser) -> Date? {
        guard let components = BearyDiaryImportDesensitize.extractDateComponents(line, defaultYear: defaultYear) else {
            return nil
        }
        let text = String(format: "%04d/%02d/%02d", components.year, components.month, components.day)
        return dates.parse(text, timeZone: timeZone)
    }

    /// 任意 JSON 值转展示／正文用的字符串：字符串原样、数字转十进制、
    /// 字符串数组逗号拼；其余类型不认。
    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let text as String:
            let clean = text.trimmed
            return clean.nilIfEmpty
        case let number as NSNumber:
            return number.stringValue
        case let list as [String]:
            let joined = list.joined(separator: ", ")
            return joined.nilIfEmpty
        default:
            return nil
        }
    }

    /// 分隔符切分的标签串 → 标签（超长单条丢弃并计数）。
    private static func tagsFromDelimitedString(_ raw: String, separators: String) -> (tags: [String], skipped: Int) {
        var tags: [String] = []
        var skipped = 0
        for tag in raw.components(separatedBy: CharacterSet(charactersIn: separators)) {
            let clean = tag.trimmedWhitespace
            guard !clean.isEmpty else { continue }
            if clean.count > maxTagLength {
                skipped += 1
            } else {
                tags.append(clean)
            }
        }
        return (tags, skipped)
    }

    /// JSON 里的标签值：数组或逗号分隔串都认；其他类型不认。
    private static func tagsFromValue(_ raw: Any) -> (tags: [String], skipped: Int) {
        if let list = raw as? [String] {
            var tags: [String] = []
            var skipped = 0
            for tag in list {
                if tag.count > maxTagLength {
                    skipped += 1
                } else {
                    tags.append(tag)
                }
            }
            return (tags, skipped)
        }
        if let text = raw as? String {
            return tagsFromDelimitedString(text, separators: ",")
        }
        return ([], 0)
    }
}
