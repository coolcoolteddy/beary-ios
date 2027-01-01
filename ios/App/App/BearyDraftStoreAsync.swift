import Foundation

// O-2 拆分：后台异步读写（自 BearyDraftFiles.swift 纯搬移，零行为变化）

extension BearyDraftStore {
    /// Only the existing recursive draft write lock encloses the mutation.
    /// Admission is a short generation check; a clear starting during an
    /// already admitted write drains that write before clearing its files.
    /// It never holds the shared clear authority lock over disk I/O.
    static func performAdmittedAsyncMutation(
        ticket: BearyLocalClearDurableState.LocalMutationTicket?,
        mutation: () -> Bool
    ) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return false }
        let success = mutation()
        return success && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
    }



    /// 后台删一篇：整库 loadAll + saveAll 都在 ioQueue 上，完成后回主线程。
    /// 老签名保留作兼容（编辑器两处调用仍用它，见 BearyComposerViewController）；
    /// 需成败回传的新调用方请用 deleteAsyncReporting（与 saveAsync /
    /// saveAsyncReporting 的新旧并行口径一致）。
    // 审计三轮第 2 项：入队时（调用线程，通常为主线程）立即捕获
    // currentAccountId 并带进 ioQueue 闭包；队列内所有路径一律用捕获值计算，
    // 执行中绝不再重读全局 currentAccountId——排队保存期间切号/退出，
    // 旧账号草稿仍写回旧账号目录，不会串到新账号。
    static func deleteAsync(draftId: String, completion: (() -> Void)? = nil) {
        deleteAsync(draftId: draftId, forAccount: currentAccountId, completion: completion)
    }

    /// 捕获账号版后台删一篇（P0-2：发布成功清理提交时的账号桶，
    /// 回包时当前账号可能已变，不能按现值删）。
    static func deleteAsync(draftId: String, forAccount accountId: Int?, completion: (() -> Void)? = nil) {
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        ioQueue.async {
            _ = performAdmittedAsyncMutation(ticket: ticket) {
                delete(draftId: draftId, forAccount: accountId)
            }
            if let completion = completion {
                DispatchQueue.main.async {
                    completion()
                }
            }
        }
    }

    /// 带成败回传的后台删一篇（主线程回调）。false = 写盘/删文件失败或
    /// 草稿库已损坏（此时原文件被保留、未被覆盖），调用方须按失败处理
    /// （草稿箱：卡片原地恢复 + toast，不得按成功出撤销条）。
    static func deleteAsyncReporting(draftId: String, completion: @escaping (Bool) -> Void) {
        deleteAsyncReporting(draftId: draftId, forAccount: currentAccountId, completion: completion)
    }

    /// 捕获账号版带成败回传的后台删一篇（成败语义与 deleteAsyncReporting 一致）。
    static func deleteAsyncReporting(draftId: String, forAccount accountId: Int?, completion: @escaping (Bool) -> Void) {
        deleteAsyncReporting(draftId: draftId, forAccount: accountId,
                             ticket: BearyLocalClearDurableState.captureLocalMutation(), completion: completion)
    }

    static func deleteAsyncReporting(draftId: String, forAccount accountId: Int?,
                                     ticket: BearyLocalClearDurableState.LocalMutationTicket?,
                                     preservingAttachment: BearyDiaryAttachment? = nil,
                                     completion: @escaping (Bool) -> Void) {
        ioQueue.async {
            let ok = performAdmittedAsyncMutation(ticket: ticket) {
                delete(draftId: draftId, forAccount: accountId, preservingAttachment: preservingAttachment)
            }
            DispatchQueue.main.async {
                completion(ok && BearyLocalClearDurableState.acceptsLocalMutation(ticket))
            }
        }
    }

    /// 清除损坏的 v3 草稿库（草稿箱读取失败态专用）：仅当 lastLoadError 为
    /// corruptStore 时删当前账号的 v3 文件；.bak 备份文件一律不动；删后
    /// lastLoadError 清零，后续读取回到空态（无文件 → 无旧源 → 空数组）。
    /// 审计四轮 05：删前复核入队时那次诊断——账号、文件 URL、指纹、代次四项
    /// 须与当前诊断一致，且磁盘上的文件指纹仍与诊断时相同；任一不符都拒绝删
    /// （诊断过期、文件已被重写或账号已切时都不删，失败关闭）。
    /// R23-#3：删前现场重验目标文件确实损坏——当前能解成草稿数组即健康，
    /// 拒绝删；只有确实解不出才删。指纹一致时文件与诊断时同一份，重验必定
    /// 解不出，此处是第二道防线（防指纹粒度/属性读不到等极端情况）。
    /// false = 非损坏态（拒绝删，防误删健康库）或复核不符或删文件失败。
    static func clearCorruptStoreAsync(completion: @escaping (Bool) -> Void) {
        let accountId = currentAccountId
        // 入队时拍下诊断快照；队列内只认这份快照仍是最新诊断，防别路读取改写标志后误删。
        let diagnosisAtEnqueue = lastLoadError
        ioQueue.async {
            writeLock.lock()
            defer { writeLock.unlock() }
            var ok = false
            if let err = diagnosisAtEnqueue,
               case let .corruptStore(_, errAccountId, errFileURL, errFingerprint, errGeneration) = err,
               errAccountId == accountId,
               let url = fileURL(for: accountId), url == errFileURL,
               let currentErr = lastLoadError,
               case let .corruptStore(_, _, _, _, currentGeneration) = currentErr,
               currentGeneration == errGeneration,
               let fingerprint = errFingerprint, fingerprint == fileFingerprint(at: url) {
                if FileManager.default.fileExists(atPath: url.path) {
                    // R23-#3：现场重验目标文件确实损坏才删，能解出即健康、拒绝删。
                    if isCorruptStoreFile(at: url) {
                        ok = (try? FileManager.default.removeItem(at: url)) != nil
                    }
                } else {
                    ok = true
                }
                if ok {
                    invalidateDraftClearStateUnderWriteLock()
                }
            }
            DispatchQueue.main.async {
                completion(ok)
            }
        }
    }

    /// R23-#3：现场验证目标文件是否真的损坏——读得出且能解成草稿数组即
    /// 健康（返回 false），读不出或解不出才算损坏（返回 true）。只读不写；
    /// 个别条目坏、整体仍是合法数组的“部分损坏”由读取侧的部分恢复处理，
    /// 不归清除管——此处只认“整库解不出”。
    private static func isCorruptStoreFile(at url: URL) -> Bool {
        // D23：高版本文件不是损坏，绝不许清库路径删掉。
        guard let data = try? Data(contentsOf: url),
              BearyStoreSchema.mayWrite(defaultsData: data),
              BearyStoreSchema.decodeArrayStrict(
                  BearyDraft.self, from: data, decoder: JSONDecoder()) != nil else {
            return BearyStoreSchema.mayWrite(
                defaultsData: try? Data(contentsOf: url))
        }
        return false
    }

    /// 后台增改一篇：整库 loadAll + saveAll 都在 ioQueue 上，完成后回主线程。
    /// 老签名保留作兼容（成败仍可通过回读验证）；需成败回传的新调用方
    /// 请用 saveAsyncReporting，失败时出红字/toast（见 G5 交接说明）。
    static func saveAsync(_ draft: BearyDraft, completion: (() -> Void)? = nil) {
        let accountId = currentAccountId
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        ioQueue.async {
            _ = performAdmittedAsyncMutation(ticket: ticket) {
                save(draft, forAccount: accountId)
            }
            if let completion = completion {
                DispatchQueue.main.async {
                    completion()
                }
            }
        }
    }

    /// G5：带成败回传的后台增改一篇（主线程回调）。false = 写盘失败或
    /// 草稿库已损坏（此时原文件被保留、未被覆盖），调用方须出红字/toast，
    /// 不得按成功处理。
    static func saveAsyncReporting(_ draft: BearyDraft, completion: @escaping (Bool) -> Void) {
        saveAsyncReporting(draft, ticket: BearyLocalClearDurableState.captureLocalMutation(), completion: completion)
    }

    static func saveAsyncReporting(_ draft: BearyDraft,
                                   ticket: BearyLocalClearDurableState.LocalMutationTicket?,
                                   completion: @escaping (Bool) -> Void) {
        let accountId = currentAccountId
        ioQueue.async {
            let ok = performAdmittedAsyncMutation(ticket: ticket) {
                save(draft, forAccount: accountId)
            }
            DispatchQueue.main.async {
                completion(ok && BearyLocalClearDurableState.acceptsLocalMutation(ticket))
            }
        }
    }

    /// Loading may repair or migrate legacy records, so a read from a
    /// retired row must also acquire the same actual draft writer lock and
    /// validate the original clear ticket before entering loadAllResult.
    static func loadAllResult(forAccount accountId: Int?,
                              admittedTicket: BearyLocalClearDurableState.LocalMutationTicket) -> Result<[BearyDraft], LoadError>? {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard BearyLocalClearDurableState.acceptsLocalMutation(admittedTicket) else { return nil }
        let result = loadAllResult(forAccount: accountId)
        return BearyLocalClearDurableState.acceptsLocalMutation(admittedTicket) ? result : nil
    }

    static func loadAllAsync(forAccount accountId: Int?,
                             admittedTicket: BearyLocalClearDurableState.LocalMutationTicket,
                             completion: @escaping (Result<[BearyDraft], LoadError>?) -> Void) {
        ioQueue.async {
            let result = loadAllResult(forAccount: accountId, admittedTicket: admittedTicket)
            DispatchQueue.main.async {
                completion(BearyLocalClearDurableState.acceptsLocalMutation(admittedTicket) ? result : nil)
            }
        }
    }

    /// B-P0-3：异步读整库——读盘＋解码＋归一化走 ioQueue（与 save/deleteAsync
    /// 同队列，读不到写一半的库），结果回主线程。发布中心主线程路径（每图
    /// 写回 key、失败留档、重试指纹、状态表剪枝）一律走这里，不得再同步调
    /// loadAll/loadAllResult（100+ 草稿时一次全库解码＋逐图读头会卡住主线程）。
    /// 失败时回 .failure，不以空数组冒充无草稿（与 loadAllResult 同款口径）；
    /// 调用方读失败时按“未知”处理（重试走编辑器、状态表不剪枝），不丢数据。
    static func loadAllAsync(completion: @escaping (Result<[BearyDraft], LoadError>) -> Void) {
        loadAllAsync(forAccount: currentAccountId, completion: completion)
    }

    /// 捕获账号版异步读整库（后台读任务与发布中心专用）：入队时捕获账号，
    /// 执行中不再重读 currentAccountId；其余语义与 loadAllAsync 一致。
    static func loadAllAsync(forAccount accountId: Int?, completion: @escaping (Result<[BearyDraft], LoadError>) -> Void) {
        ioQueue.async {
            let result = loadAllResult(forAccount: accountId)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

}
