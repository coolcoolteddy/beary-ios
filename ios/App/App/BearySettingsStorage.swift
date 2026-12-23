import UIKit

// ===== 管理存储（2026-11-19 设置页重组）：真实测量＋真清除 =====
// 分类口径（全部实测，不写死、不估算）：
// - 媒体存储：原图原视频持久目录（应用支持目录 icloud-media）＋
//   旧版媒体目录（Caches/icloud-media、Caches/lan-media，迁移前
//   本地唯一字节）＋图片磁盘缓存（Caches/BearyImageCache）＋
//   实况磁盘缓存（Caches/BearyLiveCache），各账号桶合计。
//   2026-12-21 修分类：此前原图只算缩略图缓存，旧媒体目录被
//   误计「其他」、持久目录被误计「数据」，媒体数与实占对不上。
// - 数据：应用支持目录（草稿、同步本地库、私信本地库，扣除
//   icloud-media 持久媒体防双计）＋文稿目录＋偏好设置文件——
//   这是用户数据（草稿与未同步内容），清除时不动它。
// - 其他：Caches 目录其余内容（媒体目录之外的缓存文件）。
// 顶部“已使用 / 总容量”：已使用 = 本 App 三类合计（X 管理存储页同款口径），
// 总容量 = 设备总容量（FileManager 文件系统属性实测）。
// 清除缓存：只清缓存类（缩略图缓存＋其他），原图原视频与数据
// （草稿／日记本地库）不清除——删了会丢内容；确认弹窗里写清这一点。
// 测量与清除都在后台队列跑，不占主线程；调用方回主线程刷 UI。

enum BearyStorageMeter {

    struct Measurement {
        var media: Int64 = 0
        var data: Int64 = 0
        var other: Int64 = 0
        /// 清除缓存真能清掉的字节（Caches 里非保护目录部分，
        /// 与 clearAllCaches 同口径；持久媒体／旧媒体目录受保护
        /// 不计）。存储页清缓存钮标这个数，不拿 appTotal 冒充。
        var clearable: Int64 = 0
        /// 本 App 三类合计。
        var appTotal: Int64 { media + data + other }
        /// 设备总容量（字节），取不到为 0。
        var deviceTotal: Int64 = 0
        /// 设备剩余容量（字节），取不到为 0。
        var deviceFree: Int64 = 0
    }

    /// 递归统计目录大小（符号链接不跟随，读不到的文件跳过不报错）。
    /// 口径用实际占用（totalFileAllocatedSize，取不到退逻辑大小）：
    /// APFS 克隆／硬链接的逻辑大小会把同一份块重复计（2026-12-21
    /// 「其他 8.7GB」：CloudKit 暂存与持久副本克隆双计放大数字），
    /// 实际占用与 iOS 设置里的 App 占用对得上。
    static func directorySize(_ url: URL) -> Int64 {
        var total: Int64 = 0
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey,
        ]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return 0 }
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    static func measure() -> Measurement {
        var result = Measurement()
        let fileManager = FileManager.default
        guard let caches = BearyPaths.caches else { return result }
        // Caches 一次枚举分类（10 轻微 14）：媒体目录（缩略图缓存＋
        // 旧版媒体两目录）计 media，其余计 other，不再整棵树枚举三遍。
        let mediaPrefixes = [
            "BearyImageCache", "BearyLiveCache",
            BearyCloudKitSync.mediaCacheFolder, "lan-media",
        ].map {
            caches.appendingPathComponent($0).path + "/"
        }
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey,
        ]
        var otherByTopLevel: [String: Int64] = [:]
        if let enumerator = fileManager.enumerator(
            at: caches, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]) {
            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true else { continue }
                let size = Int64(
                    values.totalFileAllocatedSize ?? values.fileSize ?? 0)
                let topLevel = fileURL.pathComponents.dropFirst(
                    caches.pathComponents.count).first ?? ""
                if topLevel != BearyCloudKitSync.mediaCacheFolder
                    && topLevel != "lan-media" {
                    result.clearable += size
                }
                if mediaPrefixes.contains(where: { fileURL.path.hasPrefix($0) }) {
                    result.media += size
                } else {
                    result.other += size
                    // 其他按 Caches 顶层目录分桶记账（只进日志）：
                    // 8.7GB 那次只看得到总数、看不出长在哪个目录。
                    let relative = String(
                        fileURL.path.dropFirst(caches.path.count + 1))
                    let top = relative.split(separator: "/").first
                        .map(String.init) ?? relative
                    otherByTopLevel[top, default: 0] += size
                }
            }
        }
        if result.other > 100 * 1024 * 1024 {
            let breakdown = otherByTopLevel
                .sorted { $0.value > $1.value }
                .map { "\($0.key)=\(formatted(bytes: $0.value))" }
                .joined(separator: ", ")
            BearyLog.debug(tag: "BearyStorageMeter", message: "other \(formatted(bytes: result.other)): \(breakdown)")
        }
        // 数据：应用支持目录＋文稿目录＋偏好设置（用户数据，只量不清除）。
        // 持久媒体目录在应用支持目录内：单列计 media，数据里扣除防双计。
        if let support = BearyPaths.appSupport {
            let persistentMedia = directorySize(
                support.appendingPathComponent(BearyCloudKitSync.mediaCacheFolder))
            result.media += persistentMedia
            result.data += max(directorySize(support) - persistentMedia, 0)
        }
        if let documents = BearyPaths.documents {
            result.data += directorySize(documents)
        }
        if let library = BearyPaths.library {
            result.data += directorySize(library.appendingPathComponent("Preferences"))
        }
        // 设备总容量与剩余（home 目录文件系统属性）。
        if let attributes = try? fileManager.attributesOfFileSystem(forPath: NSHomeDirectory()) {
            result.deviceTotal = (attributes[.systemSize] as? NSNumber)?.int64Value ?? 0
            result.deviceFree = (attributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        }
        return result
    }

    /// 清除全部缓存（媒体缓存＋其他），不碰用户数据：持久媒体与
    /// 旧版媒体目录是原图原视频，不在本清除范围内（见下保护名单）。
    /// 完成后回主线程调 completion（带清除后的新测量值）。
    static func clearAllCaches(completion: @escaping (Measurement) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let fileManager = FileManager.default
            // 本地优先 P0-1：旧媒体目录里可能是本地唯一字节（发布
            // 后草稿原文件已删），清缓存绝不能删。先校验迁入持久
            // 目录，再清其余缓存；迁移失败的旧文件留原地双读，
            // 两目录一律排除在本清除之外。
            _ = BearyCloudKitSync.migrateLegacyMedia()
            if let caches = BearyPaths.caches {
                try? fileManager.removeItem(at: caches.appendingPathComponent("BearyImageCache"))
                try? fileManager.removeItem(at: caches.appendingPathComponent("BearyLiveCache"))
                // 其他：Caches 里剩下的顶层内容一并清掉（媒体旧目录除外）。
                let protectedNames: Set<String> = [
                    BearyCloudKitSync.mediaCacheFolder, "lan-media",
                ]
                if let contents = try? fileManager.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil) {
                    for item in contents where !protectedNames.contains(item.lastPathComponent) {
                        // 删除失败落日志不静默：清完数字不降时能查
                        // 是哪一项删不掉（系统暂存目录等）。
                        do {
                            try fileManager.removeItem(at: item)
                        } catch {
                            BearyLog.debug(tag: "BearyStorageMeter", message: "clear failed \(item.lastPathComponent): \(error.localizedDescription)")
                        }
                    }
                }
            }
            URLCache.shared.removeAllCachedResponses()
            let measurement = measure()
            DispatchQueue.main.async { completion(measurement) }
        }
    }

    /// 字节数 → X 管理存储页同款文案（0 KB／64.1 MB／307.3 MB／511.3 GB；全档一位小数）。
    static func formatted(bytes: Int64) -> String {
        let value = Double(max(bytes, 0))
        switch value {
        case 0:
            return "0 KB"
        case 0..<1024:
            return "\(Int(value)) B"
        case 0..<(1024 * 1024):
            return String(format: "%.1f KB", value / 1024)
        case 0..<(1024 * 1024 * 1024):
            return String(format: "%.1f MB", value / (1024 * 1024))
        default:
            return String(format: "%.1f GB", value / (1024 * 1024 * 1024))
        }
    }
}

// ===== 修复数据（2026-12-12 Li 定，预览 settings-repair-data-preview-1212.png）=====
// 设置页存储与数据组最后一行点按直接开始、不弹确认，进本页即跑三步：
// 检查日记文件完整性（BearyEntrySyncStore.repairLocalArchive：活盘坏日
// 从 .bak 恢复、完整性标记对齐）→ 重建索引（BearyMineSearchIndex
// 强制重建）→ 清理缓存（BearyStorageMeter.clearAllCaches，与管理存储页
// 「清除缓存」同口径，只清缓存不动用户数据）。修复中显示当前步骤、
// 已完成步打勾；设置页行在修完前不可重复点（onFinished 回调解锁，
// 本页中途返回也不解锁）。完成后汇报修了几篇 / 数据无异常；
// 有无法修复的天数或本地数据不完整时在结果里如实写明，不报假成功。
final class BearyRepairDataViewController: BearySettingsSubpageViewController {

    /// 修完回调（设置页解锁修复行）；在修复完成时调，不等用户点「完成」。
    var onFinished: (() -> Void)?

    private let stateView = BearyStateView()
    private var started = false
    private var repairResult = BearyEntrySyncStore.LocalArchiveRepairResult()
    private var indexRebuilt = false

    init() {
        super.init(title: NSLocalizedString("settings.repair.title", comment: ""))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 状态视图居中偏上（预览 B/C 版式）：顶部留白把图标+标题推到
        // 屏幕上三分之一，步骤/结果走副文案多行居中。
        let topSpacer = UIView()
        topSpacer.translatesAutoresizingMaskIntoConstraints = false
        topSpacer.heightAnchor.constraint(equalToConstant: 72).isActive = true
        stateView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(topSpacer)
        contentStack.addArrangedSubview(stateView)
        startRepairIfNeeded()
    }

    /// 步骤副文案：已完成步 ✓、当前与未开始步 …（预览 B 版式）。
    private func stepsText(completedSteps: Int) -> String {
        let steps = [
            NSLocalizedString("settings.repair.step.check", comment: ""),
            NSLocalizedString("settings.repair.step.index", comment: ""),
            NSLocalizedString("settings.repair.step.cache", comment: ""),
        ]
        return steps.enumerated()
            .map { index, step in (index < completedSteps ? "✓ " : "… ") + step }
            .joined(separator: "\n")
    }

    private func showRunning(completedSteps: Int) {
        stateView.configure(
            kind: .loading,
            title: NSLocalizedString("settings.repair.running", comment: ""),
            subtitle: stepsText(completedSteps: completedSteps),
            iconName: nil,
            actionTitle: nil
        )
    }

    private func startRepairIfNeeded() {
        guard !started else { return }
        started = true
        showRunning(completedSteps: 0)
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        // 强引用 self 直到修完：用户中途返回设置页，修复链也不断、
        // onFinished 照常解锁修复行（弱引用会让链在返回时断掉、行永久锁死）。
        DispatchQueue.global(qos: .userInitiated).async {
            let result = BearyEntrySyncStore.repairLocalArchive(accountId: accountId)
            DispatchQueue.main.async {
                self.repairResult = result
                self.showRunning(completedSteps: 1)
                self.rebuildIndexStep()
            }
        }
    }

    private func rebuildIndexStep() {
        DispatchQueue.global(qos: .userInitiated).async {
            let rebuilt = BearyMineSearchIndex.shared.rebuildIndexForRepair()
            DispatchQueue.main.async {
                self.indexRebuilt = rebuilt
                self.showRunning(completedSteps: 2)
                self.clearCacheStep()
            }
        }
    }

    private func clearCacheStep() {
        // clearAllCaches 内部后台清、回主线程回调（与管理存储页同入口）。
        BearyStorageMeter.clearAllCaches { _ in
            self.showResult()
            self.onFinished?()
            self.onFinished = nil
        }
    }

    private func showResult() {
        let result = repairResult
        var lines: [String] = []
        let indexSuffix = indexRebuilt
            ? NSLocalizedString("settings.repair.done.index_suffix", comment: "")
            : ""
        if result.repairedEntryCount > 0 {
            lines.append((NSString.localizedStringWithFormat(
                NSLocalizedString("settings.repair.done.repaired", comment: "") as NSString,
                result.repairedEntryCount
            ) as String) + indexSuffix)
        } else if result.markerHealed {
            lines.append(NSLocalizedString("settings.repair.done.marker", comment: "") + indexSuffix)
        }
        if result.unrecoverableDayCount > 0 {
            lines.append(NSString.localizedStringWithFormat(
                NSLocalizedString("settings.repair.done.unrecoverable", comment: "") as NSString,
                result.unrecoverableDayCount
            ) as String)
        }
        if result.archiveIncomplete {
            lines.append(NSLocalizedString("settings.repair.done.incomplete", comment: ""))
        }
        if !indexRebuilt {
            // 索引重建失败必须明说，不只少一个成功后缀静默带过。
            lines.append(NSLocalizedString("settings.repair.step.index", comment: "")
                + " · " + NSLocalizedString("common.operation_failed_retry", comment: ""))
        }
        if lines.isEmpty {
            lines.append(NSLocalizedString("settings.repair.done.ok", comment: ""))
        }
        let fullyOK = result.unrecoverableDayCount == 0 && !result.archiveIncomplete && indexRebuilt
        stateView.configure(
            kind: .empty,
            title: NSLocalizedString("settings.repair.done.title", comment: ""),
            subtitle: lines.joined(separator: "\n"),
            iconName: fullyOK ? "icon_check" : "icon_file_check",
            actionTitle: NSLocalizedString("common.done", comment: ""),
            onAction: { [weak self] in
                self?.dismiss(animated: BearyMotion.animated(true), completion: nil)
            }
        )
    }
}
