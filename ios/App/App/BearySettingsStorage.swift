import UIKit
import Darwin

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

/// One process-wide maintenance operation, not one flag per settings VC.
enum BearyStorageMaintenance {
    struct Scope: Equatable {
        let owner: Int
        let auth: Int
        let session: Int
        let clear: Int
        let purge: Int

        static func capture() -> Scope? {
            let session = SessionManager.shared
            guard let owner = session.currentUser?.id
                ?? (session.isConfirmedLocalGuest || (session.identityResolved && !session.hasCachedSession)
                    ? SessionManager.localAccountId : nil) else { return nil }
            return Scope(owner: owner, auth: session.currentAuthEpoch,
                         session: session.currentSessionGeneration,
                         clear: BearyCloudKitCheckpointStore.currentClearEpoch,
                         purge: BearyEntrySync.shared.purgeGeneration(forAccountId: owner))
        }

        func isCurrent() -> Bool {
            !BearySettingsViewController.hasUnresolvedLocalClear
                && SessionManager.shared.currentAuthEpoch == auth
                && SessionManager.shared.currentSessionGeneration == session
                && BearyCloudKitCheckpointStore.currentClearEpoch == clear
                && BearyEntrySync.shared.purgeGeneration(forAccountId: owner) == purge
        }
    }

    struct Ticket: Equatable {
        let id = UUID()
        let scope: Scope
    }

    static let changed = Notification.Name("BearyStorageMaintenanceChanged")
    private static let lock = NSLock()
    private static var active: Ticket?
    private static var invalidated = false
    private static var pendingCacheFailure: Scope?
    static var isBusy: Bool { lock.withLock { active != nil } }

    static func begin(_ scope: Scope) -> Ticket? {
        guard Scope.capture() == scope, scope.isCurrent(),
              BearyPeoplePublicationFence.shared.current() != nil else { return nil }
        let ticket = lock.withLock { () -> Ticket? in
            guard active == nil else { return nil }
            let ticket = Ticket(scope: scope)
            active = ticket
            invalidated = false
            pendingCacheFailure = nil
            return ticket
        }
        if ticket != nil { publishChange() }
        return ticket
    }

    static func isCurrent(_ ticket: Ticket) -> Bool {
        validate(ticket, requiresIdleFence: true)
    }

    /// Only the repair writer calls this after its own idle admission. The
    /// durable unresolved-clear gate still applies inside that phase.
    static func isPublicationCurrent(_ ticket: Ticket) -> Bool {
        validate(ticket, requiresIdleFence: false)
    }

    private static func validate(_ ticket: Ticket, requiresIdleFence: Bool) -> Bool {
        guard lock.withLock({ active == ticket && !invalidated }) else { return false }
        // The clear path opens this fence before it increments clearEpoch.
        // Own repair publication checks happen outside withPublication.
        // Once revoked, a transient writer finishing cannot revive the action.
        let current = ticket.scope.isCurrent()
            && (!requiresIdleFence || BearyPeoplePublicationFence.shared.current() != nil)
            && (!Thread.isMainThread || Scope.capture() == ticket.scope)
        return lock.withLock {
            guard active == ticket else { return false }
            if !current { invalidated = true }
            return !invalidated
        }
    }

    static func finish(_ ticket: Ticket, cacheFailed: Bool = false) {
        let released = lock.withLock { () -> Bool in
            guard active == ticket else { return false }
            active = nil
            invalidated = false
            if cacheFailed { pendingCacheFailure = ticket.scope }
            return true
        }
        if released { publishChange() }
    }

    static func consumeCacheFailure() -> Bool {
        let scope = Scope.capture()
        return lock.withLock {
            guard let failure = pendingCacheFailure else { return false }
            pendingCacheFailure = nil
            return failure == scope
        }
    }

    private static func publishChange() {
        DispatchQueue.main.async { BearyBroadcast.post(name: changed) }
    }
}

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

    struct ClearReceipt {
        let measurement: Measurement
        let failedItems: Int
        let interrupted: Bool
        var succeeded: Bool { failedItems == 0 && !interrupted }
    }

    // A name is reusable. Only a successful removal (or verified absence)
    // of the confirmed original identity is a receipt for this operation.
    // Unknown metadata is never treated as absence or a removal target.
    private struct CacheTargetIdentity: Equatable {
        let device: Int64
        let inode: UInt64
        let fileType: mode_t
    }

    private enum CacheTargetEvidence: Equatable {
        case present(CacheTargetIdentity)
        case missing
        case unknown

        static func read(_ url: URL) -> Self {
            var info = stat()
            guard url.isFileURL else { return .unknown }
            if url.path.withCString({ Darwin.lstat($0, &info) }) != 0 {
                return errno == ENOENT ? .missing : .unknown
            }
            return .present(CacheTargetIdentity(device: Int64(info.st_dev),
                                                inode: UInt64(info.st_ino),
                                                fileType: info.st_mode & mode_t(S_IFMT)))
        }
    }

    /// Clear only the original, confirmed cache scope. Byte counts are
    /// measurements, not evidence that removals succeeded.
    static func clearAllCaches(ticket: BearyStorageMaintenance.Ticket,
                               completion: @escaping (ClearReceipt) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            func current() -> Bool { BearyStorageMaintenance.isCurrent(ticket) }
            let fileManager = FileManager.default
            var failed = 0
            if current() {
                // The protected original-media migration retains failed old
                // bytes. Those protected paths are never clearing targets.
                _ = BearyCloudKitSync.migrateLegacyMedia(shouldContinue: current)
            }
            if current() {
                if let caches = BearyPaths.caches {
                    let protectedNames: Set<String> = [
                        BearyCloudKitSync.mediaCacheFolder, "lan-media",
                    ]
                    do {
                        let contents = try fileManager.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil)
                        let targets = contents.filter { !protectedNames.contains($0.lastPathComponent) }
                        let snapshot = targets.map { ($0, CacheTargetEvidence.read($0)) }
                        var retired: [String: CacheTargetIdentity] = [:]
                        for (item, original) in snapshot {
                            guard current() else { break }
                            guard case .present(let identity) = original else {
                                if original != .missing { failed += 1 }
                                continue
                            }
                            let before = CacheTargetEvidence.read(item)
                            if before == .missing {
                                retired[item.lastPathComponent] = identity
                                continue
                            }
                            // If this name was replaced before our removal,
                            // do not delete the new target on an old snapshot.
                            guard before == original, current() else { failed += 1; continue }
                            var removed = false
                            do {
                                try fileManager.removeItem(at: item)
                                removed = true
                            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                                removed = CacheTargetEvidence.read(item) == .missing
                            } catch {
                                BearyLog.debug(tag: "BearyStorageMeter", message: "clear failed \(item.lastPathComponent): \(error.localizedDescription)")
                            }
                            if !removed { failed += 1 }
                            else { retired[item.lastPathComponent] = identity }
                        }
                        if current() {
                            let remaining = try fileManager.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil)
                            // New caches may legitimately be created after a
                            // successful receipt. Never reap them a second time.
                            // A same-identity survivor or unreadable evidence
                            // remains a real failure, not a successful clear.
                            for item in remaining {
                                guard let old = retired[item.lastPathComponent] else { continue }
                                switch CacheTargetEvidence.read(item) {
                                case .present(let replacement) where replacement != old:
                                    continue
                                case .missing:
                                    continue
                                default:
                                    failed += 1
                                }
                            }
                        }
                    } catch {
                        failed += 1
                    }
                } else {
                    failed += 1
                }
            }
            if current() {
                URLCache.shared.removeAllCachedResponses()
                if URLCache.shared.currentDiskUsage != 0 || URLCache.shared.currentMemoryUsage != 0 {
                    failed += 1
                }
            }
            let measurement = measure()
            DispatchQueue.main.async {
                completion(ClearReceipt(measurement: measurement, failedItems: failed,
                                        interrupted: !current()))
            }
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
// 已完成步打勾；进程内统一维护票据在真实完成前不释放。
// 完成后汇报修了几篇 / 数据无异常；
// 有无法修复的天数或本地数据不完整时在结果里如实写明，不报假成功。
final class BearyRepairDataViewController: BearySettingsSubpageViewController {

    private let stateView = BearyStateView()
    private var started = false
    private var repairResult = BearyEntrySyncStore.LocalArchiveRepairResult()
    private var archiveChecked = false
    private var indexRebuilt = false
    private var cacheCleared = false
    private let ticket: BearyStorageMaintenance.Ticket

    init(ticket: BearyStorageMaintenance.Ticket) {
        self.ticket = ticket
        super.init(title: NSLocalizedString("settings.repair.title", comment: ""))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        // A reserved presentation that never loaded must not lock settings.
        if !started { BearyStorageMaintenance.finish(ticket) }
    }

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
        guard BearyStorageMaintenance.isCurrent(ticket) else { finishRepair(); return }
        showRunning(completedSteps: 0)
        // Strong ownership until the real chain finishes, even if the user
        // navigates away. The existing diary writer queue serializes repair
        // with other admitted diary writes; scope is rechecked at execution.
        BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: ticket.scope.owner, work: {
            BearyEntrySyncStore.repairLocalArchive(accountId: self.ticket.scope.owner, shouldContinue: {
                BearyStorageMaintenance.isCurrent(self.ticket)
            }, mayPublish: {
                BearyStorageMaintenance.isPublicationCurrent(self.ticket)
            })
        }, completion: { result in
            DispatchQueue.main.async {
                guard let result, BearyStorageMaintenance.isCurrent(self.ticket) else {
                    self.finishRepair()
                    return
                }
                self.repairResult = result
                self.archiveChecked = true
                self.showRunning(completedSteps: 1)
                if result.archiveIncomplete || result.unrecoverableDayCount > 0 {
                    // Do not feed the tolerant index loader an unproven
                    // archive; it could quarantine or bless partial data.
                    self.clearCacheStep()
                } else if result.noVerifiableIndexSource {
                    // No verified source: don't open or erase the previous
                    // search index simply to manufacture a successful rebuild.
                    self.clearCacheStep()
                } else {
                    self.rebuildIndexStep()
                }
            }
        })
    }

    private func rebuildIndexStep() {
        DispatchQueue.global(qos: .userInitiated).async {
            let scope = self.ticket.scope
            let rebuilt = BearyMineSearchIndex.shared.rebuildIndexForRepair(
                accountId: scope.owner, sessionGeneration: scope.session, authEpoch: scope.auth,
                shouldContinue: { BearyStorageMaintenance.isCurrent(self.ticket) })
            DispatchQueue.main.async {
                guard BearyStorageMaintenance.isCurrent(self.ticket) else {
                    self.finishRepair()
                    return
                }
                self.indexRebuilt = rebuilt
                self.showRunning(completedSteps: 2)
                self.clearCacheStep()
            }
        }
    }

    private func clearCacheStep() {
        BearyStorageMeter.clearAllCaches(ticket: ticket) { receipt in
            self.cacheCleared = receipt.succeeded
            self.finishRepair()
        }
    }

    private func finishRepair() {
        let current = BearyStorageMaintenance.isCurrent(ticket)
        BearyStorageMaintenance.finish(ticket)
        if current && archiveChecked {
            showResult()
        } else {
            // Do not show counts or a success result from an obsolete owner.
            stateView.configure(kind: .empty,
                title: NSLocalizedString("common.operation_failed_retry", comment: ""),
                subtitle: nil, iconName: "icon_file_check",
                actionTitle: NSLocalizedString("common.done", comment: ""),
                onAction: { [weak self] in self?.dismiss(animated: BearyMotion.animated(true)) })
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
            // A deliberately skipped index is not an attempted failed write.
            let detail: String
            if result.archiveIncomplete || result.unrecoverableDayCount > 0 {
                detail = NSLocalizedString("settings.repair.step.index_incomplete", comment: "")
            } else if result.noVerifiableIndexSource {
                detail = NSLocalizedString("settings.repair.step.index_no_source", comment: "")
            } else {
                detail = NSLocalizedString("common.operation_failed_retry", comment: "")
            }
            lines.append(NSLocalizedString("settings.repair.step.index", comment: "") + " · " + detail)
        }
        if !cacheCleared {
            lines.append(NSLocalizedString("settings.repair.step.cache", comment: "")
                + " · " + NSLocalizedString("common.operation_failed_retry", comment: ""))
        }
        if lines.isEmpty {
            lines.append(NSLocalizedString("settings.repair.done.ok", comment: ""))
        }
        let fullyOK = result.unrecoverableDayCount == 0 && !result.archiveIncomplete && indexRebuilt && cacheCleared
        stateView.configure(
            kind: .empty,
            title: fullyOK ? NSLocalizedString("settings.repair.done.title", comment: "") : NSLocalizedString("settings.repair.done.incomplete_title", comment: ""),
            subtitle: lines.joined(separator: "\n"),
            iconName: fullyOK ? "icon_check" : "icon_alert_circle",
            actionTitle: NSLocalizedString("common.done", comment: ""),
            onAction: { [weak self] in
                self?.dismiss(animated: BearyMotion.animated(true), completion: nil)
            }
        )
    }
}
