import Foundation

// O-2 拆分：编辑检查点（自 BearyDraftFiles.swift 纯搬移，零行为变化）

extension BearyDraftStore {

    /// 检查点文件名：entryId 只留字母/数字/-/_，其余字符换成 "-"，防路径穿越；
    /// 按账号分桶，与草稿 v3 文件同目录（Application Support）。
    private static func editCheckpointFileURL(entryId: String, forAccount accountId: Int?) -> URL? {
        guard !entryId.isEmpty else { return nil } // 单桶：检查点恒 -1
        guard let base = BearyPaths.appSupport else { return nil }
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.ensureDirectory(at: base)
        }
        let safeEntryId = entryId.sanitizedFileStem(replacingWith: "-")
        let fileName = "beary_edit_checkpoint_-1_\(safeEntryId).json"
        let url = base.appendingPathComponent(fileName)
        let dirPath = base.standardized.path
        let filePath = url.standardized.path
        guard filePath.hasPrefix(dirPath + "/") else { return nil }
        return url
    }

    /// 同步写检查点（原子替换，调用方在 ioQueue 上调；false = 编码/写盘失败）。
    static func saveEditCheckpoint(_ checkpoint: BearyEditCheckpoint, forAccount accountId: Int?) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let url = editCheckpointFileURL(entryId: checkpoint.entryId, forAccount: accountId),
              writeEditCheckpoint(checkpoint, to: url) else { return false }
        if lastEditCheckpointError?.entryId == checkpoint.entryId { lastEditCheckpointError = nil }
        return true
    }

    /// The exact atomic write used by production and isolated disk fixtures.
    static func writeEditCheckpoint(_ checkpoint: BearyEditCheckpoint, to url: URL) -> Bool {
        guard BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeObject(checkpoint, encoder: JSONEncoder()) else { return false }
        return writeEditCheckpointBytes(data, to: url)
    }

    private static func writeEditCheckpointBytes(_ data: Data, to url: URL) -> Bool {
        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.writeAtomically(to: tmp)
            try FileManager.replaceItemOrMove(at: tmp, to: url)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    /// A publish attempt owns the exact bytes it just persisted, not a later
    /// re-read of whatever another editor may have installed under the same ID.
    /// Caller holds the existing local-mutation admission.
    static func saveEditCheckpointWithReceipt(_ checkpoint: BearyEditCheckpoint,
                                              forAccount accountId: Int?) -> EditCheckpointReadReceipt? {
        writeLock.lock()
        defer { writeLock.unlock() }
        let admission = currentCheckpointClearAdmission()
        guard checkpoint.accountId == (accountId ?? -1),
              let url = editCheckpointFileURL(entryId: checkpoint.entryId, forAccount: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeObject(checkpoint, encoder: JSONEncoder()) else { return nil }
        _ = writeEditCheckpointBytes(data, to: url)
        // Even a writer reporting failure can have installed its target.
        // Do not return a receipt for any other file version.
        guard isCheckpointClearAdmissionCurrent(admission),
              FileManager.default.contents(atPath: url.path) == data else { return nil }
        if lastEditCheckpointError?.entryId == checkpoint.entryId { lastEditCheckpointError = nil }
        return EditCheckpointReadReceipt(entryId: checkpoint.entryId, accountId: accountId,
            clearAdmission: admission, fingerprint: BearyCrypto.sha256Hex(data),
            path: url.standardizedFileURL.path)
    }

    /// Replace only this editor's exact checkpoint bytes or a proven absent file.
    static func saveOwnedEditCheckpointWithReceipt(_ checkpoint: BearyEditCheckpoint,
                                                    forAccount accountId: Int?,
                                                    owned receipt: EditCheckpointReadReceipt?) -> EditCheckpointReadReceipt? {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let url = editCheckpointFileURL(entryId: checkpoint.entryId, forAccount: accountId) else { return nil }
        var checkpoint = checkpoint
        checkpoint.pendingMoveNonce = nil
        do {
            guard try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular,
                  let receipt, matchesCheckpointReceipt(receipt, at: url, id: checkpoint.entryId, accountId: accountId) else { return nil }
            // Only an owned rewrite can inherit the move. A discarded file breaks this chain.
            if checkpoint.pendingPrimaryStamp != nil {
                guard let previous = ownedMoveCheckpoint(receipt) else { return nil }
                if previous.originalEntryStamp == checkpoint.originalEntryStamp,
                   previous.pendingPrimaryStamp == checkpoint.pendingPrimaryStamp {
                    checkpoint.pendingMoveNonce = previous.pendingMoveNonce
                }
            }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            // Proven absent: there is no different checkpoint to overwrite.
        } catch { return nil }
        return saveEditCheckpointWithReceipt(checkpoint, forAccount: accountId)
    }

    private static func matchesCheckpointReceipt(_ receipt: EditCheckpointReadReceipt, at url: URL,
                                                 id: String, accountId: Int?) -> Bool {
        guard receipt.entryId == id, receipt.accountId == accountId,
              isCheckpointClearAdmissionCurrent(receipt.clearAdmission),
              url.isFileURL, receipt.path == url.standardizedFileURL.path,
              let bytes = FileManager.default.contents(atPath: url.path) else { return false }
        return BearyCrypto.sha256Hex(bytes) == receipt.fingerprint
    }

    static func editCheckpointReceiptIsCurrent(_ receipt: EditCheckpointReadReceipt) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let url = editCheckpointFileURL(entryId: receipt.entryId, forAccount: receipt.accountId) else { return false }
        return matchesCheckpointReceipt(receipt, at: url, id: receipt.entryId, accountId: receipt.accountId)
    }

    /// Persist the primary plan before publication under the original checkpoint CAS.
    static func recordPendingEditPrimary(_ stamp: String, receipt: EditCheckpointReadReceipt,
                                         move: BearyEntrySyncStore.EditDayMove? = nil) -> EditCheckpointReadReceipt? {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let url = editCheckpointFileURL(entryId: receipt.entryId, forAccount: receipt.accountId),
              matchesCheckpointReceipt(receipt, at: url, id: receipt.entryId, accountId: receipt.accountId),
              let data = FileManager.default.contents(atPath: url.path),
              var checkpoint = try? JSONDecoder().decode(BearyEditCheckpoint.self, from: data),
              checkpoint.entryId == receipt.entryId, checkpoint.accountId == (receipt.accountId ?? -1),
              checkpoint.originalEntryStamp != nil else { return nil }
        checkpoint.pendingPrimaryStamp = stamp
        checkpoint.pendingMoveNonce = move?.nonce
        if let move {
            guard move.id == receipt.entryId, move.account == receipt.accountId,
                  move.newStamp == stamp, let proof = moveURL(receipt),
                  let encoded = try? JSONEncoder().encode(move),
                  writeEditCheckpointBytes(encoded, to: proof),
                  FileManager.default.contents(atPath: proof.path) == encoded else { return nil }
        }
        return saveEditCheckpointWithReceipt(checkpoint, forAccount: receipt.accountId)
    }

    // Separate from the disposable editor draft. The existing explicit local
    // clear covers this prefix. No text, media, paths or user-facing draft.
    private static func moveURL(_ receipt: EditCheckpointReadReceipt) -> URL? {
        guard let account = receipt.accountId, let root = BearyPaths.appSupport, root.isFileURL else { return nil }
        let key = BearyCrypto.sha256Hex(Data(receipt.entryId.utf8))
        return root.appendingPathComponent("beary_edit_checkpoint_-1_move_\(account)_\(key).receipt")
    }

    static func ownedMoveCheckpoint(_ receipt: EditCheckpointReadReceipt) -> BearyEditCheckpoint? {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let url = editCheckpointFileURL(entryId: receipt.entryId, forAccount: receipt.accountId),
              url.isFileURL, editCheckpointReceiptIsCurrent(receipt),
              let bytes = FileManager.default.contents(atPath: url.path),
              BearyCrypto.sha256Hex(bytes) == receipt.fingerprint,
              let draft = try? JSONDecoder().decode(BearyEditCheckpoint.self, from: bytes),
              draft.entryId == receipt.entryId, draft.accountId == (receipt.accountId ?? -1)
        else { return nil }
        return draft
    }

    static func pendingMove(_ receipt: EditCheckpointReadReceipt) -> BearyEntrySyncStore.EditDayMove? {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let url = moveURL(receipt), url.isFileURL,
              let data = FileManager.default.contents(atPath: url.path),
              let move = try? JSONDecoder().decode(BearyEntrySyncStore.EditDayMove.self, from: data),
              move.id == receipt.entryId, move.account == receipt.accountId,
              editCheckpointReceiptIsCurrent(receipt) else { return nil }
        return move
    }

    static func withCurrentMoveReceipt(_ receipt: EditCheckpointReadReceipt, move: BearyEntrySyncStore.EditDayMove,
                                       install: () -> Bool) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        return pendingMove(receipt) == move && install()
    }

    static func retireMove(_ receipt: EditCheckpointReadReceipt, move: BearyEntrySyncStore.EditDayMove) {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard pendingMove(receipt) == move, let url = moveURL(receipt) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Called on checkpoint ioQueue; do not replace another in-memory receipt.
    static func advanceEditCheckpointOwnership(_ ownership: EditCheckpointOwnership,
                                                from old: EditCheckpointReadReceipt,
                                                to new: EditCheckpointReadReceipt) {
        guard let held = ownership.receipt, held.entryId == old.entryId,
              held.accountId == old.accountId, held.clearAdmission == old.clearAdmission,
              held.path == old.path, held.fingerprint == old.fingerprint else { return }
        ownership.receipt = new
    }

    /// 读取回执绑定清除代次和当时确切文件字节；不是共享 writer 的写权限。
    struct EditCheckpointReadReceipt {
        let entryId: String
        let accountId: Int?
        let clearAdmission: UInt64
        fileprivate let fingerprint: String
        fileprivate let path: String
    }

    /// One editor owns only a checkpoint it actually wrote or explicitly
    /// recovered. Accessed exclusively on the existing serial ioQueue.
    final class EditCheckpointOwnership: @unchecked Sendable {
        var receipt: EditCheckpointReadReceipt?
    }

    /// Reverting or leaving this editor must not discard another instance's
    /// checkpoint. A confirmed different version is not a deletion error;
    /// an unreadable file retains both its bytes and the retry evidence.
    static func discardOwnedEditCheckpoint(_ ownership: EditCheckpointOwnership,
                                            entryId: String, accountId: Int?) -> Bool {
        guard let receipt = ownership.receipt,
              receipt.entryId == entryId, receipt.accountId == accountId else { return true }
        writeLock.lock()
        defer { writeLock.unlock() }
        guard isCheckpointClearAdmissionCurrent(receipt.clearAdmission),
              let url = editCheckpointFileURL(entryId: entryId, forAccount: accountId),
              url.standardizedFileURL.path == receipt.path else { return false }
        do {
            guard try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else { return false }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            ownership.receipt = nil
            return true
        } catch { return false }
        guard url.isFileURL, let data = FileManager.default.contents(atPath: url.path) else { return false }
        if BearyCrypto.sha256Hex(data) != receipt.fingerprint {
            ownership.receipt = nil
            return true
        }
        guard discardReadCheckpoint(receipt) else { return false }
        ownership.receipt = nil
        return true
    }

    struct EditCheckpointReadSnapshot {
        let checkpoint: BearyEditCheckpoint
        let receipt: EditCheckpointReadReceipt
    }

    enum EditCheckpointReadOutcome {
        case superseded
        case unavailable
        case loaded(EditCheckpointReadSnapshot)
        case damaged(EditCheckpointLoadError, EditCheckpointReadReceipt)
    }

    /// 入口先捕获清除代次，再入真正的草稿写锁；旧请求不得创建目录或损坏备份。
    static func readEditCheckpointResult(entryId: String, forAccount accountId: Int?,
                                         admission: UInt64) -> EditCheckpointReadOutcome {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard isCheckpointClearAdmissionCurrent(admission) else { return .superseded }
        guard let url = editCheckpointFileURL(entryId: entryId, forAccount: accountId) else { return .unavailable }
        return readEditCheckpointAtURL(url, entryId: entryId, accountId: accountId, admission: admission)
    }

    /// 生产入口和隔离测试的同一读取核。递归锁由 DraftStore 已有 NSRecursiveLock
    /// 支持；读、复制备份、记录诊断与本机清除处在同一临界区。
    static func readEditCheckpointAtURL(_ url: URL, entryId: String, accountId: Int?,
                                        admission: UInt64) -> EditCheckpointReadOutcome {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard isCheckpointClearAdmissionCurrent(admission) else { return .superseded }
        guard url.isFileURL, let data = FileManager.default.contents(atPath: url.path) else { return .unavailable }
        let receipt = EditCheckpointReadReceipt(entryId: entryId, accountId: accountId,
                                                clearAdmission: admission, fingerprint: BearyCrypto.sha256Hex(data),
                                                path: url.standardizedFileURL.path)
        let checkpoint = try? JSONDecoder().decode(BearyEditCheckpoint.self, from: data)
        if let checkpoint = checkpoint, checkpoint.entryId == entryId,
           (checkpoint.accountId == -1 || checkpoint.accountId == (accountId ?? -1)) {
            if lastEditCheckpointError?.entryId == entryId { lastEditCheckpointError = nil }
            return .loaded(EditCheckpointReadSnapshot(checkpoint: checkpoint, receipt: receipt))
        }
        let backup = backupCorruptFile(at: url)
        let error: EditCheckpointLoadError
        if checkpoint == nil {
            error = .corrupt(backupURL: backup, accountId: accountId, fileURL: url, entryId: entryId)
        } else {
            error = .identityMismatch(backupURL: backup, accountId: accountId, fileURL: url, entryId: entryId)
        }
        lastEditCheckpointError = error
        return .damaged(error, receipt)
    }

    /// 其他同步只读调用保留原返回形态；编辑器使用有明确读取结果的入口，
    /// 不再从共享诊断反查这次错误。旧 sync 载荷的全域准入仍属独立问题。
    static func loadEditCheckpoint(entryId: String, forAccount accountId: Int?) -> BearyEditCheckpoint? {
        let admission = currentCheckpointClearAdmission()
        if case .loaded(let snapshot) = readEditCheckpointResult(entryId: entryId, forAccount: accountId,
                                                                  admission: admission) {
            return snapshot.checkpoint
        }
        return nil
    }

    /// 当前文件必须仍为读取的版本，且未跨清除。此核只读，允许隔离夹具验证。
    static func isReadCheckpointReceiptCurrent(_ receipt: EditCheckpointReadReceipt, at url: URL) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard isCheckpointClearAdmissionCurrent(receipt.clearAdmission),
              url.isFileURL, receipt.path == url.standardizedFileURL.path,
              let data = FileManager.default.contents(atPath: url.path) else { return false }
        return BearyCrypto.sha256Hex(data) == receipt.fingerprint
    }

    static func validateReadCheckpointAsync(_ receipt: EditCheckpointReadReceipt,
                                             completion: @escaping (Bool) -> Void) {
        ioQueue.async {
            writeLock.lock()
            let valid: Bool
            if isCheckpointClearAdmissionCurrent(receipt.clearAdmission),
               let url = editCheckpointFileURL(entryId: receipt.entryId, forAccount: receipt.accountId) {
                valid = isReadCheckpointReceiptCurrent(receipt, at: url)
            } else {
                valid = false
            }
            writeLock.unlock()
            DispatchQueue.main.async { completion(valid) }
        }
    }

    /// 已明确放弃的一次读取只能清其确切版本。验证与删除同锁，
    /// 旧提示在清除/同 ID 重新写入后不可能清掉新的检查点。
    static func discardReadCheckpointAsync(_ receipt: EditCheckpointReadReceipt) {
        ioQueue.async { _ = discardReadCheckpoint(receipt) }
    }

    @discardableResult
    static func discardReadCheckpoint(_ receipt: EditCheckpointReadReceipt) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard isCheckpointClearAdmissionCurrent(receipt.clearAdmission),
              let url = editCheckpointFileURL(entryId: receipt.entryId, forAccount: receipt.accountId),
              isReadCheckpointReceiptCurrent(receipt, at: url) else { return false }
        return clearEditCheckpoint(entryId: receipt.entryId, forAccount: receipt.accountId)
    }

    /// 同步清检查点（文件不存在也算成功）。清掉的同时清掉该篇的损坏诊断。
    @discardableResult
    static func clearEditCheckpoint(entryId: String, forAccount accountId: Int?) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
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
