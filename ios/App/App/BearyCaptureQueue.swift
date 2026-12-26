import Foundation

// ===== 统一捕捉队列（2026-12-22 第一批 1/3）=====
// 分享扩展与文字意图共用一条落点：先把捕捉件写进 App Group
// 队列，主 App 打开／回前台／解锁后排空并预填进编辑器
// （BearyCaptureDraft，Li 2026-12-22 22:19 定直达编辑器、
// 分享也进 App）。小组件／控制中心／语音照片意图不经队列，
// 点按直接进编辑器对应态。扩展进程不碰
// 日记存储、不联网、不读账号；队列里只有用户刚捕捉的这一件内容，
// 建草稿成功即删文件。暗格／上锁篇从不进队列，分享预览只显本次
// 分享进来的内容本身。
// 本文件同时编进 App、BearyWidget、BearyShareExtension 三个
// target（同 BearyQuickWriteIntent 先例），只认 Foundation。

/// 一件待落草稿的捕捉（文字／链接／照片三类；语音在 App 内录，
/// 不经队列——扩展里拿不到麦克风，意图只负责把人带进 App）。
struct BearyCaptureItem: Codable, Equatable {
    enum Kind: String, Codable {
        case text
        case url
        case image
    }

    var id: String
    var kind: Kind
    /// 文字正文（kind=.text；.image 时可带分享附言，可空）。
    var text: String?
    /// 链接（kind=.url；正文拼装在排空侧做，队列不改写原文）。
    var urlString: String?
    /// 照片文件名（队列目录内 basename；字节单独落文件，不塞 JSON）。
    var imageFileName: String?
    /// 捕捉时刻（毫秒）：草稿 diaryDate／updatedAt 用它，不用排空时刻，
    /// 晚上补完日期仍是当时。
    var createdAtMs: Int
    /// 来源标记（widget／share／intent／app），只进日志与排障。
    var source: String
}

enum BearyCaptureQueue {
    static let appGroupIdentifier = "group.com.teddyhn.beary"
    private static let directoryName = "capture-queue"
    /// 单件文字上限：超限整件拒绝，调用方走现有失败反馈，
    /// 不排入被截断的正文、不误报成功。
    static let maxTextCount = 100_000
    /// 单张照片上限：与编辑器原图口径一致不压缩，但分享扩展
    /// 内存有限，超限在扩展侧直接报失败让用户回 App 选图。
    static let maxImageBytes = 48 * 1024 * 1024
    /// 队列件数上限：防失控的快捷指令循环把容器写满；满了入队
    /// 失败，调用方显错误态，不覆盖旧件。
    static let maxPendingCount = 200

    /// 测试注入目录（单测 target 无 App Group 容器）。
    static var directoryOverride: URL?

    static func directoryURL() -> URL? {
        if let override = directoryOverride { return override }
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
        else { return nil }
        return container.appendingPathComponent(directoryName, isDirectory: true)
    }

    private static func ensureDirectory() -> URL? {
        guard let dir = directoryURL() else { return nil }
        do {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return dir
    }

    /// 待排空件（按捕捉时刻升序）；坏文件跳过不挡后面的件，
    /// 坏件留盘等下轮（不静默删用户内容）。
    static func pendingItems() -> [BearyCaptureItem] {
        guard let dir = directoryURL(),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
        else { return [] }
        var items: [BearyCaptureItem] = []
        for name in names where name.hasSuffix(".json") {
            let url = dir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  let item = try? JSONDecoder().decode(BearyCaptureItem.self, from: data),
                  item.id + ".json" == name else { continue }
            items.append(item)
        }
        return items.sorted { $0.createdAtMs < $1.createdAtMs }
    }

    static func pendingCount() -> Int {
        pendingItems().count
    }

    @discardableResult
    static func enqueueText(_ rawText: String, source: String,
                            createdAtMs: Int? = nil) -> BearyCaptureItem? {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maxTextCount else { return nil }
        let item = BearyCaptureItem(
            id: "capture-" + UUID().uuidString.lowercased(),
            kind: .text, text: text, urlString: nil, imageFileName: nil,
            createdAtMs: createdAtMs ?? Int(Date().timeIntervalSince1970 * 1000),
            source: source)
        return write(item) ? item : nil
    }

    @discardableResult
    static func enqueueURL(_ url: URL, title: String?, source: String) -> BearyCaptureItem? {
        guard url.scheme == "http" || url.scheme == "https" else { return nil }
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = BearyCaptureItem(
            id: "capture-" + UUID().uuidString.lowercased(),
            kind: .url,
            text: (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil,
            urlString: url.absoluteString, imageFileName: nil,
            createdAtMs: Int(Date().timeIntervalSince1970 * 1000),
            source: source)
        return write(item) ? item : nil
    }

    /// 照片入队：字节原样落队列文件（不压缩、不剥 EXIF——剥 GPS
    /// 在排空建草稿时走 BearyImagePrep 同编辑器口径；队列文件在
    /// App Group 容器内、不进备份，见 excludeFromBackup）。
    @discardableResult
    static func enqueueImage(data: Data, fileExtension: String,
                             caption: String?, source: String) -> BearyCaptureItem? {
        guard !data.isEmpty, data.count <= maxImageBytes,
              let dir = ensureDirectory() else { return nil }
        let id = "capture-" + UUID().uuidString.lowercased()
        let ext = fileExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        let imageName = id + "." + (ext.isEmpty ? "jpg" : ext)
        let imageURL = dir.appendingPathComponent(imageName)
        do {
            try data.write(to: imageURL, options: [.atomic])
        } catch {
            return nil
        }
        excludeFromBackup(imageURL)
        let trimmedCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = BearyCaptureItem(
            id: id, kind: .image,
            text: (trimmedCaption?.isEmpty == false) ? trimmedCaption : nil,
            urlString: nil, imageFileName: imageName,
            createdAtMs: Int(Date().timeIntervalSince1970 * 1000),
            source: source)
        guard write(item) else {
            try? FileManager.default.removeItem(at: imageURL)
            return nil
        }
        return item
    }

    private static func write(_ item: BearyCaptureItem) -> Bool {
        guard pendingCount() < maxPendingCount,
              let dir = ensureDirectory(),
              let data = try? JSONEncoder().encode(item) else { return false }
        let url = dir.appendingPathComponent(item.id + ".json")
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            return false
        }
        excludeFromBackup(url)
        return true
    }

    static func imageData(for item: BearyCaptureItem) -> Data? {
        guard let name = item.imageFileName,
              !name.contains("/"), !name.contains(".."),
              let dir = directoryURL() else { return nil }
        return try? Data(contentsOf: dir.appendingPathComponent(name))
    }

    /// 建草稿成功后删件（JSON＋照片文件一起）；失败不调，留待重试。
    static func remove(_ item: BearyCaptureItem) {
        guard let dir = directoryURL() else { return }
        try? FileManager.default.removeItem(
            at: dir.appendingPathComponent(item.id + ".json"))
        if let name = item.imageFileName, !name.contains("/"), !name.contains("..") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    private static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
        // 队列含未落篇正文／照片：首次解锁后才可读，锁屏意图
        // 写失败即明确报错，不为直写降低保护等级。
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path)
    }
}

/// Process-lifetime Darwin registration shared by both capture wake paths.
/// A CF observer pointer is not retained by CF; its stable static instance
/// must survive every scene reconnect. All mutable handler state is main-only.
final class BearyDarwinWakeObserver {
    private let name: CFString
    private var registered = false
    private var handler: (token: UUID, onMark: () -> Void)?

    init(name: CFString) { self.name = name }

    func connect(onMark: @escaping () -> Void) -> UUID {
        dispatchPrecondition(condition: .onQueue(.main))
        let token = UUID()
        handler = (token, onMark)
        guard !registered else { return token }
        registered = true
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, pointer, _, _, _ in
                guard let pointer else { return }
                // Static process storage owns this observer for its entire
                // registration. Never read or replace the handler on the
                // Darwin delivery thread; resolve the latest handler on main.
                let observer = Unmanaged<BearyDarwinWakeObserver>.fromOpaque(pointer).takeUnretainedValue()
                DispatchQueue.main.async { observer.handler?.onMark() }
            },
            name, nil, .deliverImmediately)
        return token
    }

    func disconnect(token: UUID) {
        dispatchPrecondition(condition: .onQueue(.main))
        // An older scene disconnect/deinit must not clear a newer handler.
        guard handler?.token == token else { return }
        handler = nil
    }
}

/// 捕捉落点请求标记（小组件点按／语音与照片意图写、App 消费；
/// 同 BearyQuickWriteRequest 口径：App Group 落盘＋同进程广播＋
/// Darwin 唤醒，锁未解时由深链排队等解锁，两分钟过期即弃）。
enum BearyCaptureRequest {
    enum Mode: String {
        case text
        case voice
        case photo
        /// 分享／文字意图队列件：App 打开／回前台时预填进编辑器。
        case prefill
    }

    static let didMarkNotification = Notification.Name("beary.capture.didMark")
    private static let defaultsKey = "beary_capture_request"
    private static let darwinName = "com.teddyhn.beary.capture.didMark" as CFString
    private static let freshnessWindowMs = 120_000

    static func mark(_ mode: Mode) {
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        UserDefaults(suiteName: BearyCaptureQueue.appGroupIdentifier)?
            .set("\(mode.rawValue)|\(nowMs)", forKey: defaultsKey)
        NotificationCenter.default.post(name: didMarkNotification, object: nil) // beary-lint: allow share extension target has no BearyBroadcast
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(darwinName), nil, nil, true)
    }

    // Static storage retains the single CF observer until process exit.
    private static let darwinObserver = BearyDarwinWakeObserver(name: darwinName)

    static func startObservingDarwin(onMark: @escaping () -> Void) -> UUID {
        darwinObserver.connect(onMark: onMark)
    }

    static func stopObservingDarwin(token: UUID) {
        darwinObserver.disconnect(token: token)
    }

    /// 消费一枚未过期标记（读到即清，过期也清）。
    static func consumeIfFresh() -> Mode? {
        guard let defaults = UserDefaults(
                suiteName: BearyCaptureQueue.appGroupIdentifier),
              let raw = defaults.string(forKey: defaultsKey) else { return nil }
        defaults.removeObject(forKey: defaultsKey)
        let parts = raw.split(separator: "|")
        guard parts.count == 2,
              let mode = Mode(rawValue: String(parts[0])),
              let markedMs = Int(parts[1]) else { return nil }
        let ageMs = Int(Date().timeIntervalSince1970 * 1000) - markedMs
        return (ageMs >= 0 && ageMs <= freshnessWindowMs) ? mode : nil
    }
}
