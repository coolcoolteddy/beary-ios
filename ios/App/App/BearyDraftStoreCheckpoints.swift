import Foundation

// O-2 拆分：编辑检查点（自 BearyDraftFiles.swift 纯搬移，零行为变化）

extension BearyDraftStore {

    /// 检查点文件名：entryId 只留字母/数字/-/_，其余字符换成 "-"，防路径穿越；
    /// 按账号分桶，与草稿 v3 文件同目录（Application Support）。
    private static func editCheckpointFileURL(entryId: String, forAccount accountId: Int?) -> URL? {
        guard !entryId.isEmpty else { return nil } // 单桶：检查点恒 -1
        guard let base = FileManager.appSupportDirectory else { return nil }
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        var safeEntryId = ""
        for scalar in entryId.unicodeScalars {
            safeEntryId.append(allowed.contains(scalar) ? Character(scalar) : "-")
        }
        let fileName = "beary_edit_checkpoint_-1_\(safeEntryId).json"
        let url = base.appendingPathComponent(fileName)
        let dirPath = base.standardized.path
        let filePath = url.standardized.path
        guard filePath.hasPrefix(dirPath + "/") else { return nil }
        return url
    }

    /// 同步写检查点（原子替换，调用方在 ioQueue 上调；false = 编码/写盘失败）。
    static func saveEditCheckpoint(_ checkpoint: BearyEditCheckpoint, forAccount accountId: Int?) -> Bool {
        guard let url = editCheckpointFileURL(entryId: checkpoint.entryId, forAccount: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeObject(checkpoint, encoder: JSONEncoder()) else { return false }
        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
            // 健康检查点已落盘，旧的损坏诊断不再有效。
            if lastEditCheckpointError?.entryId == checkpoint.entryId { lastEditCheckpointError = nil }
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    /// 同步读检查点（调用方在 ioQueue 上调）。无文件时返 nil；解码失败或身份
    /// 不符时也不再删文件——检查点是未提交修改的唯一持久化副本，服务端只有
    /// 提交前的旧原文。原始文件保留，复制一份损坏备份并登记损坏状态；清理
    /// 只走用户明确放弃或提交成功（见 clearEditCheckpoint）。
    static func loadEditCheckpoint(entryId: String, forAccount accountId: Int?) -> BearyEditCheckpoint? {
        guard let url = editCheckpointFileURL(entryId: entryId, forAccount: accountId),
              let data = try? Data(contentsOf: url) else { return nil }
        let checkpoint = try? JSONDecoder().decode(BearyEditCheckpoint.self, from: data)
        if let checkpoint = checkpoint, checkpoint.entryId == entryId, (checkpoint.accountId == -1 || checkpoint.accountId == (accountId ?? -1)) {
            lastEditCheckpointError = nil
            return checkpoint
        }
        let backup = backupCorruptFile(at: url)
        BearyLog.debug(tag: "BearyDraft", message: "corrupt edit checkpoint, original kept, backup=\(backup?.path ?? "nil")")
        if checkpoint == nil {
            lastEditCheckpointError = .corrupt(backupURL: backup, accountId: accountId, fileURL: url, entryId: entryId)
        } else {
            lastEditCheckpointError = .identityMismatch(backupURL: backup, accountId: accountId, fileURL: url, entryId: entryId)
        }
        return nil
    }

    /// 同步清检查点（文件不存在也算成功）。清掉的同时清掉该篇的损坏诊断。
    @discardableResult
    static func clearEditCheckpoint(entryId: String, forAccount accountId: Int?) -> Bool {
        guard let url = editCheckpointFileURL(entryId: entryId, forAccount: accountId) else { return false }
        // D23：高版本检查点不删（本版读不懂其未知字段，保留等升级）。
        guard BearyStoreSchema.mayWrite(to: url) else { return false }
        if !FileManager.default.fileExists(atPath: url.path) {
            if lastEditCheckpointError?.entryId == entryId { lastEditCheckpointError = nil }
            return true
        }
        do {
            try FileManager.default.removeItem(at: url)
            if lastEditCheckpointError?.entryId == entryId { lastEditCheckpointError = nil }
            return true
        } catch {
            return false
        }
    }

    /// 后台清检查点（主线程调用，入队时捕获账号，防排队期间切号串桶）。
    static func clearEditCheckpointAsync(entryId: String) {
        let accountId = currentAccountId
        ioQueue.async {
            clearEditCheckpoint(entryId: entryId, forAccount: accountId)
        }
    }

    /// 按指定账号清检查点（第三轮审计第 5 项）：调用方传打开编辑器时绑定的
    /// 原账号，切号后清原号文件、不误删新号文件；无账号参数的老入口仍按
    /// 全局当前账号，调用方未绑定时兜底。
    static func clearEditCheckpointAsync(entryId: String, forAccount accountId: Int?) {
        ioQueue.async {
            clearEditCheckpoint(entryId: entryId, forAccount: accountId)
        }
    }

}
