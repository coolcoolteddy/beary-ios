import Foundation

/// 冷启动文件系统清扫与启动同步的延后触发。
/// 门闩与首屏图解码在 `BearyColdStartGates.swift`，测试 target 可直接调用。

enum BearyColdStartLaunch {
    private static let filesystemQueue = DispatchQueue(label: "beary.coldstart.filesystem", qos: .utility)

    /// 启动扫残留离线副本并补设备份排除。与旧主线程路径同一顺序：先列出
    /// `beary_offline_save_` 再后台删除，随后跑原来的备份排除 sweep。
    static func prepareFilesystemInBackground() {
        filesystemQueue.async {
            if let base = BearyPaths.appSupport,
               let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) {
                let stale = names.filter { $0.hasPrefix("beary_offline_save_") }
                    .map { base.appendingPathComponent($0) }
                for url in stale {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            FileManager.excludeRebuildableCachesFromBackup()
        }
    }
}

/// 冷启动同步只延后触发时机。首屏显示前先记下账号与 epoch；显示后若仍是同一账号才 kickAll。
enum BearyColdStartSync {
    private static var firstScreenShown = false
    private static var pendingUserId: Int?
    private static var pendingEpoch: Int?

    static func scheduleLaunchKick(userId: Int, authEpoch: Int, currentUserId: Int?, currentEpoch: Int) {
        pendingUserId = userId
        pendingEpoch = authEpoch
        flushIfReady(currentUserId: currentUserId, currentEpoch: currentEpoch)
    }

    static func cancelPendingLaunchKick() {
        pendingUserId = nil
        pendingEpoch = nil
    }

    static func noteFirstScreenShown(currentUserId: Int?, currentEpoch: Int) {
        if !firstScreenShown, currentUserId == nil, BearyWebDAV.trial,
           SessionManager.shared.isConfirmedLocalGuest {
            BearyWebDAV.scheduleAutomatic(SessionManager.localAccountId)
        }
        firstScreenShown = true
        flushIfReady(currentUserId: currentUserId, currentEpoch: currentEpoch)
    }

    private static func flushIfReady(currentUserId: Int?, currentEpoch: Int) {
        guard let userId = pendingUserId, let epoch = pendingEpoch else { return }
        guard BearyColdStartSyncGate.shouldRun(
            firstScreenShown: firstScreenShown,
            pendingUserId: userId,
            pendingEpoch: epoch,
            currentUserId: currentUserId,
            currentEpoch: currentEpoch) else {
            if firstScreenShown, currentUserId != userId || currentEpoch != epoch {
                pendingUserId = nil
                pendingEpoch = nil
            }
            return
        }
        pendingUserId = nil
        pendingEpoch = nil
        BearyEntrySync.shared.kickAll(userId: userId)
        if BearyWebDAV.trial { BearyWebDAV.scheduleAutomatic(userId) }
    }
}
