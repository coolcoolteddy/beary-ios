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
        save(draft, files: .live(accountId))
    }

    static func save(_ draft: BearyDraft, files: CommitFiles) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let all = files.load() else { return false }
        var draft = draft
        if let prior = all.first(where: { $0.draftId == draft.draftId && $0.clientReq == draft.clientReq }) {
            draft.committedReceipt = draft.committedReceipt ?? prior.committedReceipt
        }
        var kept: [BearyDraft] = []
        for existing in all where existing.draftId != draft.draftId {
            kept.append(existing)
        }
        kept.append(draft)
        let affected = all.filter { $0.draftId == draft.draftId } + [draft]
        let ok = saveAll(kept, files: files, affected: affected)
        if ok { files.localSave(draft.draftId) }
        return ok
    }

    /// The phone's undo proof is never an identifier-only permission. It
    /// is derived from a strict, current disk read under the same draft lock.
    struct WatchDraftProof: Equatable {
        let fingerprint: String
        let updatedAt: TimeInterval
    }

    enum WatchDraftSaveResult {
        case confirmed(WatchDraftProof)
        case notStarted
        case uncertain
    }

    static func saveWatchDraft(_ draft: BearyDraft, forAccount accountId: Int,
                               expected: WatchDraftProof, mayCreate: Bool,
                               isCurrent: () -> Bool) -> WatchDraftSaveResult {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard isCurrent(), let before = completeExportDrafts(forAccount: accountId),
              draft.publicationFingerprint == expected.fingerprint,
              draft.updatedAt == expected.updatedAt else { return .notStarted }
        let matching = before.filter { $0.draftId == draft.draftId }
        if !matching.isEmpty {
            // A retry may repair the receipt only from the exact frozen
            // version, never from a same-ID phone-edited draft.
            guard !mayCreate, matching.count == 1, let current = matching.first,
                  current.publicationFingerprint == expected.fingerprint,
                  current.updatedAt == expected.updatedAt, current.committedReceipt == nil,
                  !current.sourcePublished, isCurrent() else { return .uncertain }
            return .confirmed(expected)
        }
        // Once a write was attempted, absence may mean a user deleted or
        // published it. An uncertain retry must never recreate the draft.
        guard mayCreate else { return .uncertain }
        guard isCurrent() else { return .notStarted }
        guard save(draft, forAccount: accountId),
              let after = completeExportDrafts(forAccount: accountId),
              after.filter({ $0.draftId == draft.draftId }).count == 1,
              let saved = after.first(where: { $0.draftId == draft.draftId }),
              saved.publicationFingerprint == expected.fingerprint, saved.updatedAt == expected.updatedAt,
              saved.committedReceipt == nil, !saved.sourcePublished, isCurrent() else { return .uncertain }
        return .confirmed(expected)
    }

    static func deleteWatchDraft(id: String, forAccount accountId: Int,
                                 matching proof: WatchDraftProof, isCurrent: () -> Bool) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard isCurrent(), let before = completeExportDrafts(forAccount: accountId),
              before.filter({ $0.draftId == id }).count == 1,
              let saved = before.first(where: { $0.draftId == id }),
              saved.publicationFingerprint == proof.fingerprint, saved.updatedAt == proof.updatedAt,
              saved.committedReceipt == nil, !saved.sourcePublished, isCurrent(),
              delete(draftId: id, forAccount: accountId, matchingFingerprint: proof.fingerprint),
              let after = completeExportDrafts(forAccount: accountId),
              !after.contains(where: { $0.draftId == id }), isCurrent() else { return false }
        return true
    }

    static func recordCommittedEntry(draftId: String, receipt: BearyPublishReceipt, forAccount accountId: Int?) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard case .success(var all) = loadAllResult(forAccount: accountId),
              let index = all.firstIndex(where: { $0.draftId == draftId && $0.clientReq == receipt.clientReq }) else { return false }
        if let existing = all[index].committedReceipt, existing != receipt { return false }
        guard BearyRecordingRecovery.Marker.claimPublication(all[index], receipt: receipt, accountId: accountId)
        else { return false }
        if all[index].committedReceipt != nil { return true }
        all[index].committedReceipt = receipt
        return saveAll(all, forAccount: accountId)
    }

    /// Reserve the exact local primary before its first write. Existing receipt
    /// (including a crash before primary) is never a license to execute writePrimary.
    /// Caller owns the diary disk serialization boundary; hold the draft lock until
    /// the primary callback returns so its fingerprint cannot be replaced meanwhile.
    static func commitLocalPublicationIntent(draftId: String, receipt: BearyPublishReceipt,
        forAccount accountId: Int, writePrimary: () -> Bool) -> Bool {
        commitLocalPublicationIntent(draftId: draftId, receipt: receipt, forAccount: accountId,
            directory: BearyVoiceFileNaming.directory, load: {
                guard case .success(let rows) = loadAllResult(forAccount: accountId) else { return nil }
                return rows
            }, save: { saveAll($0, forAccount: accountId) }, writePrimary: writePrimary)
    }

    // Keep the receipt, its original draft and the first primary under one lock.
    // Tests redirect only the file operations to a temporary synthetic store.
    static func commitLocalPublicationIntent(draftId: String, receipt: BearyPublishReceipt,
        forAccount accountId: Int, directory: URL?, load: () -> [BearyDraft]?,
        save: ([BearyDraft]) -> Bool, writePrimary: () -> Bool) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard receipt.accountId == accountId,
              receipt.entryId == receipt.clientReq,
              receipt.primaryFingerprint != nil,
              receipt.createdAt != nil, receipt.updatedAt != nil,
              let fingerprint = receipt.draftFingerprint,
              var all = load(),
              let index = all.firstIndex(where: { $0.draftId == draftId && $0.clientReq == receipt.clientReq }),
              all[index].committedReceipt == nil,
              all[index].publicationFingerprint == fingerprint,
              BearyRecordingRecovery.Marker.claimPublication(all[index], receipt: receipt, accountId: accountId, in: directory)
        else { return false }
        all[index].committedReceipt = receipt
        guard save(all) else { return false }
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
    static func delete(draftId: String, forAccount accountId: Int?, matchingFingerprint: String? = nil,
                       preservingAttachment: BearyDiaryAttachment? = nil) -> Bool {
        delete(draftId: draftId, matchingFingerprint: matchingFingerprint,
               preservingAttachment: preservingAttachment, files: .live(accountId),
               onDelete: { BearyDraftSync.shared.noteLocalDelete(draftId: draftId, accountId: accountId) },
               removeAttachments: { BearyDiaryAttachmentStore.deleteDraftFiles($0, accountId: accountId) })
    }

    static func delete(draftId: String, matchingFingerprint: String?,
                       preservingAttachment: BearyDiaryAttachment? = nil, files: CommitFiles,
                       onDelete: () -> Void, removeAttachments: ([BearyDiaryAttachment]) -> Void) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let all = files.load() else {
            return false
        }
        if let matchingFingerprint {
            guard all.first(where: { $0.draftId == draftId })?.publicationFingerprint == matchingFingerprint else { return false }
        }
        // 草稿同步：只对库里真有的一篇记删除（库里没有=没删到东西，不推墓碑，
        // 否则会误删其他设备上的同名草稿）。
        let existed = all.contains(where: { $0.draftId == draftId })
        // A failed migration can leave the only copy in the legacy source.
        // A cached row is not evidence that we can remove it from this store.
        guard let url = files.destination() else { return false }
        if !FileManager.default.fileExists(atPath: url.path) {
            guard all.isEmpty else { return false }
            files.committed()
            return true
        }
        guard files.retire(all.filter { $0.draftId == draftId }) else { return false }
        // Empty-editor autosave may retire the row while its last attachment
        // is in the undo slot. Retain only the exact file identity; explicit
        // deletion and clear use the default nil.
        let doomedAttachments = (all.first(where: { $0.draftId == draftId })?.attachments ?? []).filter { item in
            guard let preservingAttachment else { return true }
            return item.id != preservingAttachment.id || item.storedName != preservingAttachment.storedName
        }
        var kept: [BearyDraft] = []
        for draftValue in all where draftValue.draftId != draftId {
            kept.append(draftValue)
        }
        if kept.isEmpty {
            // D23：高版本草稿文件不删。
            guard BearyStoreSchema.mayWrite(to: url) else { return false }
            do {
                try FileManager.default.removeItem(at: url)
                // B5：删空清文件即一次提交，旧快照失效。
                files.committed()
                if existed {
                    onDelete()
                }
                // 草稿附件文件随草稿一起清掉（已发布搬走的已不在草稿目录，无操作）。
                removeAttachments(doomedAttachments)
                return true
            } catch {
                return false
            }
        }
        // The outgoing recording was already fenced above, including the last-row path.
        let ok = saveAll(kept, files: files, affected: [])
        if ok {
            // 写盘成功才清附件文件；写盘失败时草稿还在，文件留着。
            removeAttachments(doomedAttachments)
        }
        if ok, existed {
            onDelete()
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
        applySyncedDrafts(upserts: upserts, deletedIds: deletedIds, files: .live(accountId), expectedVersion: expectedVersion)
    }

    static func applySyncedDrafts(upserts: [BearyDraft], deletedIds: [String], files: CommitFiles, expectedVersion: UInt64) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        // 不以新读出的库承载基于旧快照计算的合并结果：本地编辑/删除
        // 已提交则整批拒绝，调用方不确认墓碑、不推进水位，下轮重算。
        guard files.version() == expectedVersion,
              let all = files.load(),
              files.version() == expectedVersion else { return false }
        let deletedSet = Set(deletedIds)
        var kept: [BearyDraft] = []
        for existing in all where !deletedSet.contains(existing.draftId) {
            kept.append(existing)
        }
        for draft in upserts {
            kept.removeAll(where: { $0.draftId == draft.draftId })
            kept.append(draft)
        }
        let changed = deletedSet.union(upserts.map(\.draftId))
        let affected = all.filter { changed.contains($0.draftId) } + upserts
        if kept.isEmpty {
            // 与 delete 的删空口径一致：直接删文件，不留空数组文件。
            guard let url = files.destination(), files.retire(affected) else { return false }
            if !FileManager.default.fileExists(atPath: url.path) {
                files.committed()
                return true
            }
            guard BearyStoreSchema.mayWrite(to: url) else { return false }
            do {
                try FileManager.default.removeItem(at: url)
                files.committed()
                return true
            } catch {
                return false
            }
        }
        return saveAll(kept, files: files, affected: affected)
    }

    /// 整库清空（删全部草稿文件）：日常丢弃与发布成功只用 delete(draftId:)，
    /// 不要用它清单篇，否则会误删其他篇。
    static func clear() {
        writeLock.lock()
        defer { writeLock.unlock() }
        let files = CommitFiles.live(currentAccountId)
        guard let url = files.destination(), BearyStoreSchema.mayWrite(to: url),
              let all = files.existingRows(), files.retire(all) else { return }
        // 重新判断磁盘真值；即使清除失败也不能用旧缓存掩盖。
        invalidateDraftClearStateUnderWriteLock()
        defer { invalidateDraftClearStateUnderWriteLock() }
        try? FileManager.default.removeItem(at: url)
    }

    /// The physical media directory and checkpoint files are always shared
    /// local (-1) storage. Cleanup must use strict durable inventory, not
    /// a logical account filter or a possibly recovered display snapshot.
    static func withStrictReferencedLocalFiles(forAccount accountId: Int?,
                                               _ body: (Set<String>) -> Void) {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let base = BearyPaths.restoredStoreRoot,
              let drafts = completeExportDrafts(forAccount: SessionManager.localAccountId),
              let referenced = strictPhysicalReferences(in: base, drafts: drafts, forLogicalAccountId: accountId) else { return }
        body(referenced)
    }

    // Export uses the same strict parser as cleanup. Retain only collision keys
    // and file revisions, never historical rows or checkpoint bodies.
    struct PhysicalExportInventory {
        let base: URL
        let revisions: [String: BearyEditorPreparedFile.Stamp]
        let excludedFiles: Set<String>
        let reserved: Set<String>

        static func stem(_ id: String) -> String {
            BearyVoiceFileNaming.sanitizedId(id).precomposedStringWithCanonicalMapping.lowercased()
        }

        static func family(_ name: String) -> String {
            let base = (name.lowercased() as NSString).deletingPathExtension
            return base.hasSuffix("_poster") ? String(base.dropLast(7)) : base
        }

        static func revisions(in base: URL) -> [String: BearyEditorPreparedFile.Stamp]? {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return nil }
            guard let retired = BearyDraftStore.legacyRetired(in: base) else { return nil }
            var result: [String: BearyEditorPreparedFile.Stamp] = [:]
            for name in names {
                let lowered = name.lowercased()
                let marker = BearyDraftStore.retirementNames.contains(name)
                guard marker || lowered.hasPrefix("beary_edit_checkpoint_") || lowered.hasPrefix("beary_draft_v") else { continue }
                let legacy = retired && (name == "beary_draft_v2.json" || name == "beary_draft_v3.json")
                let known = name.hasPrefix("beary_edit_checkpoint_") || name.hasPrefix("beary_draft_v3_")
                guard marker || legacy || (known && name.hasSuffix(".json")),
                      let stamp = BearyEditorPreparedFile.stamp(base.appendingPathComponent(name)),
                      case .present = stamp else { return nil }
                result[name] = stamp
            }
            return result
        }

        func isCurrent() -> Bool { Self.revisions(in: base) == revisions }
    }

    static func physicalExportInventory(in base: URL, accountId: Int) -> PhysicalExportInventory? {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let before = PhysicalExportInventory.revisions(in: base) else { return nil }
        var excluded = Set<String>()
        var reserved = Set<String>()
        let stem = PhysicalExportInventory.stem
        func capture(_ ids: [String], _ images: [BearyDraftImageItem], _ voice: BearyDraftVoiceItem?,
                     _ attachments: [BearyDiaryAttachment]) {
            reserved.formUnion(ids.map(stem))
            if let voice { reserved.insert(stem(voice.voiceId)) }
            for image in images {
                for name in [image.originalFile, image.liveVideoFile].compactMap({ $0 }) {
                    excluded.insert(PhysicalExportInventory.family(name))
                }
            }
            for item in attachments { excluded.insert("attachment/" + item.storedName.lowercased()) }
        }
        // Only the admitted current bucket is handled by the caller's per-row
        // projection. Every other physical claimant denies that reference.
        guard let names = strictPhysicalReferences(in: base, drafts: [], forLogicalAccountId: accountId,
            retiredSlot: { request, images in
                capture([request], images, nil, [])
            }, historical: { draft in
                capture([draft.draftId, draft.clientReq], draft.images, draft.voice, draft.attachments ?? [])
            }, editing: { checkpoint in
                capture([checkpoint.entryId], checkpoint.images, checkpoint.voice,
                        (checkpoint.attachments ?? []) + (checkpoint.attachmentOriginals ?? []))
            }), PhysicalExportInventory.revisions(in: base) == before else { return nil }
        excluded.formUnion(names.map(PhysicalExportInventory.family))
        return PhysicalExportInventory(base: base, revisions: before, excludedFiles: excluded, reserved: reserved)
    }

    /// Pure directory-scoped inventory; no migration, cache, or quarantine
    /// writes. Any unreadable/future/recovery evidence keeps bytes untouched.
    static func strictPhysicalReferences(in base: URL, drafts: [BearyDraft], forLogicalAccountId: Int?,
                                         retiredSlot: ((String, [BearyDraftImageItem]) -> Void)? = nil,
                                         historical: ((BearyDraft) -> Void)? = nil,
                                         editing: ((BearyEditCheckpoint) -> Void)? = nil) -> Set<String>? {
        _ = forLogicalAccountId // Physical inventory intentionally ignores the logical account.
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return nil }
        var referenced = Set<String>()
        func include(_ draft: BearyDraft) {
            referenced.formUnion(draft.images.compactMap(\.localFile))
            if let video = draft.video {
                referenced.formUnion([video.localFile, video.posterFile].compactMap { $0 })
            }
        }
        for draft in drafts { include(draft) }
        for name in names {
            let checkpoint = name.hasPrefix("beary_edit_checkpoint_")
            let draftFile = name.hasPrefix("beary_draft_v")
            guard checkpoint || draftFile else { continue }
            if name.contains(".corrupt-") || name.contains(".bad-") || name.hasSuffix(".tmp") {
                return nil
            }
            guard name.hasSuffix(".json") else { continue }
            let url = base.appendingPathComponent(name)
            if checkpoint {
                guard let data = try? Data(contentsOf: url),
                      !BearyStoreSchema.isNewerThanSupported(data),
                      let checkpoint = try? JSONDecoder().decode(BearyEditCheckpoint.self, from: data),
                      !checkpoint.entryId.isEmpty else { return nil }
                let stem = checkpoint.entryId.sanitizedFileStem(replacingWith: "-")
                let localName = "beary_edit_checkpoint_-1_\(stem).json"
                let legacyName = "beary_edit_checkpoint_\(checkpoint.accountId)_\(stem).json"
                guard name == localName || name == legacyName else { return nil }
                editing?(checkpoint)
                referenced.formUnion(checkpoint.images.compactMap(\.localFile))
                referenced.formUnion(checkpoint.referencedVideoFiles)
            } else if name == "beary_draft_v2.json", let retiredSlot {
                // Backup alone can inventory a retired source as a denial set.
                // Cleanup never supplies this callback and must still refuse it.
                guard legacyRetired(in: base) == true,
                      let bytes = try? Data(contentsOf: url), // local-first: allow local legacy draft inventory
                      let (request, images) = retiredV2References(bytes) else { return nil }
                retiredSlot(request, images)
                referenced.formUnion(images.compactMap(\.localFile))
            } else if (name.hasPrefix("beary_draft_v3_") && name != "beary_draft_v3_-1.json")
                        || (name == "beary_draft_v3.json" && retiredSlot != nil) {
                // A historical per-account source may still own shared bytes.
                // Preserve all its readable references; unknown source blocks cleanup.
                guard let data = try? Data(contentsOf: url),
                      !BearyStoreSchema.isNewerThanSupported(data),
                      let legacy = BearyStoreSchema.decodeArrayStrict(BearyDraft.self,
                        from: data, decoder: JSONDecoder()) else { return nil }
                for draft in legacy { historical?(draft); include(draft) }
            } else if draftFile, name != "beary_draft_v3_-1.json", name != "beary_draft_v3.json" {
                // v1/v2 and unknown/future layouts require migration or a
                // parser; never silently interpret them as an empty inventory.
                return nil
            }
        }
        return referenced
    }

}
