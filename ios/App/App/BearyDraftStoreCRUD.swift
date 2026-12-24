import Foundation

// O-2 拆分：增删改查与同步合入（自 BearyDraftFiles.swift 纯搬移，零行为变化）

extension BearyDraftStore {

    /// A1：清除前确认——当前账号 v3 库是否已有 .bak 备份（只查磁盘，不写盘）。
    /// 备份复制失败时磁盘上无 .bak，清除弹窗不得谎称“备份会保留在手机里”。
    static func hasCorruptBackup() -> Bool {
        guard let url = fileURL() else { return false }
        let dir = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + ".corrupt-"
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return false }
        return items.contains { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "bak" }
    }

    /// 启动自动恢复口径：最新一篇（updatedAt 最大者）；草稿箱用 loadAll 列全部。
    static func load() -> BearyDraft? {
        return loadAll().first
    }

    /// 按 draftId 增改一篇：同 draftId 覆盖，不同 draftId 新增；写盘后仍按倒序。
    /// G5：返回写盘成败（false = 库已损坏或写盘失败；库已损坏时绝不以新库
    /// 覆盖原文件）。调用方失败时出红字/toast。@discardableResult 保证
    /// 老调用方（忽略返回值、靠回读验证）无需改动即可编译。
    @discardableResult
    static func save(_ draft: BearyDraft) -> Bool {
        return save(draft, forAccount: currentAccountId)
    }

    /// 捕获账号版增改（saveAsync 系专用）：读库、归一化、写盘全程用捕获账号。
    @discardableResult
    static func save(_ draft: BearyDraft, forAccount accountId: Int?) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard case .success(let all) = loadAllResult(forAccount: accountId) else {
            return false
        }
        var draft = draft
        if let prior = all.first(where: { $0.draftId == draft.draftId && $0.clientReq == draft.clientReq }) {
            draft.committedReceipt = draft.committedReceipt ?? prior.committedReceipt
        }
        var kept: [BearyDraft] = []
        for existing in all where existing.draftId != draft.draftId {
            kept.append(existing)
        }
        kept.append(draft)
        let ok = saveAll(kept, forAccount: accountId)
        // 草稿同步：本地改动成功落盘即记一笔，防抖后推上服务端。
        if ok {
            BearyDraftSync.shared.noteLocalSave(draftId: draft.draftId, accountId: accountId)
        }
        return ok
    }

    static func recordCommittedEntry(draftId: String, receipt: BearyPublishReceipt, forAccount accountId: Int?) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard case .success(var all) = loadAllResult(forAccount: accountId),
              let index = all.firstIndex(where: { $0.draftId == draftId && $0.clientReq == receipt.clientReq }) else { return false }
        if let existing = all[index].committedReceipt { return existing == receipt }
        all[index].committedReceipt = receipt
        return saveAll(all, forAccount: accountId)
    }

    /// Reserve the exact local primary before its first write. Existing receipt
    /// (including a crash before primary) is never a license to execute writePrimary.
    /// Caller owns the diary disk serialization boundary; hold the draft lock until
    /// the primary callback returns so its fingerprint cannot be replaced meanwhile.
    static func commitLocalPublicationIntent(draftId: String, receipt: BearyPublishReceipt,
        forAccount accountId: Int, writePrimary: () -> Bool) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard receipt.accountId == accountId,
              receipt.entryId == receipt.clientReq,
              receipt.primaryFingerprint != nil,
              receipt.createdAt != nil, receipt.updatedAt != nil,
              let fingerprint = receipt.draftFingerprint,
              case .success(var all) = loadAllResult(forAccount: accountId),
              let index = all.firstIndex(where: { $0.draftId == draftId && $0.clientReq == receipt.clientReq }),
              all[index].committedReceipt == nil,
              all[index].publicationFingerprint == fingerprint else { return false }
        all[index].committedReceipt = receipt
        guard saveAll(all, forAccount: accountId) else { return false }
        // Missing primary after this point can mean a crash, deletion or lost data.
        // Keep the intent and original draft on failure, never clear and replay it.
        return writePrimary()
    }

    /// 只删一篇：其余篇不受影响；删到空时直接删 v3 文件，不留空数组文件。
    /// 库已损坏时不删不写（保原文件），返回 false；写盘/删文件失败同样
    /// 返回 false，调用方不得按成功处理。
    /// @discardableResult：老调用方（忽略返回值，如 deleteAsync）无需改动
    /// 即可编译，与 save(_:) 的 Bool 返回口径一致。
    @discardableResult
    static func delete(draftId: String) -> Bool {
        return delete(draftId: draftId, forAccount: currentAccountId)
    }

    /// 捕获账号版删除（deleteAsync 系专用）：读库、删文件、写盘全程用捕获账号。
    /// 失败语义不变：库损坏/写盘失败返回 false，reporting 变体原样回传，调用方
    /// 按失败处理（卡片恢复 + toast），不静默丢数据。
    @discardableResult
    static func delete(draftId: String, forAccount accountId: Int?, matchingFingerprint: String? = nil) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard case .success(let all) = loadAllResult(forAccount: accountId) else {
            return false
        }
        if let matchingFingerprint {
            guard all.first(where: { $0.draftId == draftId })?.publicationFingerprint == matchingFingerprint else { return false }
        }
        // 草稿同步：只对库里真有的一篇记删除（库里没有=没删到东西，不推墓碑，
        // 否则会误删其他设备上的同名草稿）。
        let existed = all.contains(where: { $0.draftId == draftId })
        let doomedAttachments = all.first(where: { $0.draftId == draftId })?.attachments ?? []
        var kept: [BearyDraft] = []
        for draftValue in all where draftValue.draftId != draftId {
            kept.append(draftValue)
        }
        if kept.isEmpty {
            guard let url = fileURL(for: accountId) else { return false }
            if !FileManager.default.fileExists(atPath: url.path) {
                // B5：库文件本就不存在也 bump——迁移写盘失败后缓存里可能仍有
                // 该篇，删篇成功必须让旧快照失效，不凭空残留已删篇。
                noteCommittedWrite()
                if existed {
                    BearyDraftSync.shared.noteLocalDelete(draftId: draftId, accountId: accountId)
                }
                return true
            }
            // D23：高版本草稿文件不删。
            guard BearyStoreSchema.mayWrite(to: url) else { return false }
            do {
                try FileManager.default.removeItem(at: url)
                // B5：删空清文件即一次提交，旧快照失效。
                noteCommittedWrite()
                if existed {
                    BearyDraftSync.shared.noteLocalDelete(draftId: draftId, accountId: accountId)
                }
                // 草稿附件文件随草稿一起清掉（已发布搬走的已不在草稿目录，无操作）。
                BearyDiaryAttachmentStore.deleteDraftFiles(doomedAttachments, accountId: accountId)
                return true
            } catch {
                return false
            }
        }
        let ok = saveAll(kept, forAccount: accountId)
        if ok {
            // 写盘成功才清附件文件；写盘失败时草稿还在，文件留着。
            BearyDiaryAttachmentStore.deleteDraftFiles(doomedAttachments, accountId: accountId)
        }
        if ok, existed {
            BearyDraftSync.shared.noteLocalDelete(draftId: draftId, accountId: accountId)
        }
        return ok
    }

    /// 同步使用的完整快照与提交代次，在同一把库锁内取得。
    /// 草稿暂存/删除可能发生于合并计算期间，提交必须核对代次。
    static func syncSnapshot(forAccount accountId: Int?) -> (drafts: [BearyDraft], version: UInt64)? {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard case .success(let drafts) = loadAllResult(forAccount: accountId) else { return nil }
        return (drafts, currentCommittedVersion())
    }

    /// 草稿同步专用：一次读改写应用远端合并且（新增/覆盖 + 墓碑删除），不经过
    /// save/delete 的同步通知（避免远端合并且回推成“本地改动”造成往返）。
    /// 成功返回 true；库损坏/写盘失败返回 false（调用方下次 kick 重试）。
    static func applySyncedDrafts(upserts: [BearyDraft], deletedIds: [String], forAccount accountId: Int?, expectedVersion: UInt64) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        // 不以新读出的库承载基于旧快照计算的合并结果：本地编辑/删除
        // 已提交则整批拒绝，调用方不确认墓碑、不推进水位，下轮重算。
        guard currentCommittedVersion() == expectedVersion,
              case .success(let all) = loadAllResult(forAccount: accountId),
              currentCommittedVersion() == expectedVersion else { return false }
        let deletedSet = Set(deletedIds)
        var kept: [BearyDraft] = []
        for existing in all where !deletedSet.contains(existing.draftId) {
            kept.append(existing)
        }
        for draft in upserts {
            kept.removeAll(where: { $0.draftId == draft.draftId })
            kept.append(draft)
        }
        if kept.isEmpty {
            // 与 delete 的删空口径一致：直接删文件，不留空数组文件。
            guard let url = fileURL(for: accountId) else { return false }
            if !FileManager.default.fileExists(atPath: url.path) {
                noteCommittedWrite()
                return true
            }
            guard BearyStoreSchema.mayWrite(to: url) else { return false }
            do {
                try FileManager.default.removeItem(at: url)
                noteCommittedWrite()
                return true
            } catch {
                return false
            }
        }
        return saveAll(kept, forAccount: accountId)
    }

    /// 整库清空（删全部草稿文件）：日常丢弃与发布成功只用 delete(draftId:)，
    /// 不要用它清单篇，否则会误删其他篇。
    static func clear() {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let url = fileURL(), BearyStoreSchema.mayWrite(to: url) else { return }
        try? FileManager.default.removeItem(at: url)
        // B5：整库文件已删即一次提交，旧快照失效。
        noteCommittedWrite()
    }

    /// 第 11 轮审计 02：无主文件清理用的本地图片引用并集——全部普通草稿 +
    /// 全部编辑检查点（同账号）。检查点文件按 `beary_edit_checkpoint_<账号>_<篇>.json`
    /// 枚举（损坏备份是同名 + `.corrupt-<时间>-<UUID>.bak`，不在枚举内；
    /// 写盘中的 `.tmp` 也不在枚举内）。
    /// 任一检查点枚举 / 读盘 / 解码失败、或账号为空时返回 nil，调用方本轮
    /// 跳过删除（宁留孤文件、不误删检查点图片）；清理路径只读引用，不做
    /// 损坏备份等写盘副作用。drafts 由调用方一次 loadAllResult 读出并传入——
    /// 恢复与清理共用同一份数据（P2-10），不在本函数内再读一次；
    /// excludingDraftId 只排除普通草稿（其记录正在同批删除／重写），检查点不受影响。
    static func referencedLocalFiles(drafts: [BearyDraft], forAccount accountId: Int?, excludingDraftId: String? = nil) -> Set<String>? {
        let accountId = accountId ?? SessionManager.localAccountId
        var referenced = Set<String>()
        for draft in drafts {
            if let excluded = excludingDraftId, draft.draftId == excluded { continue }
            for img in draft.images {
                if let name = img.localFile {
                    referenced.insert(name)
                }
            }
            // 视频日记：待传 mp4 与封面 JPEG 同款保留，否则 sweep 会把
            // 有主的视频文件当无主删掉（只留图片引用不够）。
            if let video = draft.video {
                if let name = video.localFile {
                    referenced.insert(name)
                }
                if let name = video.posterFile {
                    referenced.insert(name)
                }
            }
        }
        guard let base = BearyPaths.appSupport,
              let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return nil }
        let prefix = "beary_edit_checkpoint_\(accountId)_"
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".json") {
            let url = base.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  let checkpoint = try? JSONDecoder().decode(BearyEditCheckpoint.self, from: data),
                  checkpoint.accountId == accountId else { return nil }
            for img in checkpoint.images {
                if let local = img.localFile {
                    referenced.insert(local)
                }
            }
        }
        return referenced
    }

}
