import UIKit

// O-2 拆分：过去的自己对话 —— 服务端同步（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {

    // MARK: 过去的自己对话 —— 服务端同步（最佳努力；后端未上线时静默走本地）

    /// 路线门（功能本地化补核）：留话先落本地行、本地是事实源；
    /// 补推/拉取/撤回只在 Beary 云路线才直连服务器。非云路线
    /// （iCloud/WebDAV/Dropbox/LAN/仅本机，含路线未解析默认
    /// .local——现行选路永不返回 .cloud）一律不发请求，本地行
    /// 原样保留（localOnly 等待态照常显「仅保存在本设备」），
    /// 将来云路线恢复时下轮同步照常补推，不丢行。
    func pastSelfAllowsServerSync() -> Bool {
        guard let userId = viewerUserIdValue ?? SessionManager.shared.currentUser?.id,
              userId > 0 else { return false }
        return BearyEntrySync.shared.roadKind(for: userId) == .cloud
    }

    func pastSelfSyncFromServer(generation: Int) {
        guard isOwnProfile, pastSelfStore() != nil, pastSelfAllowsServerSync() else { return }
        BearyAPI.shared.fetchPastSelfMessages { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self,
                      generation == strongSelf.modulesGeneration,
                      strongSelf.isOwnProfile,
                      let store = strongSelf.pastSelfStore() else { return }
                switch result {
                case .success(let response):
                    store.mergeServerRows(response.messages ?? [])
                    // 补推：未同步行创建、已撤回行撤回；失败静默，本地仍是事实来源。
                    // 已撤回的本地未同步行也创建——创建回包一到即按服务端 id
                    // 补发撤回（见 pastSelfPushCreate），不复活、不丢撤回；
                    // 在途守卫保证手动创建在途时同步不对同一行再发一次创建。
                    let all = store.loadAll()
                    for row in all where row.localOnly {
                        strongSelf.pastSelfPushCreate(row)
                    }
                    for row in all where row.revokedAtMs != nil && !row.localOnly && !row.revokeSynced {
                        strongSelf.pastSelfPushRevoke(row.id)
                    }
                    strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
                    strongSelf.pastSelfRefreshLayout()
                case .failure:
                    // 后端未上线（404）或断网：本地存储即事实来源，不弹 toast。
                    // r25-48：未同步态由等待区状态行标明（localOnly 后缀），此处不补 toast。
                    break
                }
            }
        }
    }

    /// 留话创建失败是否可重试：只认网络失败与 5xx。业务码拒绝（4xx 带码，
    /// 如重复提交）不重试——重发无用（见 createPastSelfMessage 契约）。
    /// 注意 5xx 也可能带 error 体（mapStatus 会升成 .server(码, 500)），
    /// 故按第二值的 HTTP 状态判，不按有无业务码判。
    func pastSelfCreateErrorIsRetryable(_ error: APIError) -> Bool {
        switch error {
        case .network: return true
        case .http(let status, _): return status >= 500
        case .server(_, let status): return (status ?? 0) >= 500
        default: return false
        }
    }

    func pastSelfPushCreate(_ message: PastSelfMessage) {
        // 路线门：非云路线不补推，本地行保留等待态（见
        // pastSelfAllowsServerSync）。手动提交/重试/同步扫描
        // 三入口都经本函数，一并覆盖。
        guard pastSelfAllowsServerSync() else { return }
        let localId = message.id
        // 在途守卫：同一本地行只发一次创建（同步扫描与手动提交共用一条任务）。
        guard !pastSelfCreateInFlight.contains(localId) else { return }
        pastSelfCreateInFlight.insert(localId)
        // #37 完整修复：创建与重试都带同一个稳定 client_req（创建本地行时
        // 生成、随行持久化；老行没有时现生成并落盘，之后不再变），服务端
        // 按它幂等重放，回包丢了也不造重复。
        let clientRequestId = pastSelfStore()?.ensureClientRequestId(forLocalId: localId)
        BearyAPI.shared.createPastSelfMessage(originEntryId: message.originEntryId, body: message.body, deliverOn: message.deliverOn, clientRequestId: clientRequestId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self, let store = strongSelf.pastSelfStore() else { return }
                strongSelf.pastSelfCreateInFlight.remove(localId)
                switch result {
                case .success(let response):
                    strongSelf.pastSelfCreateFailedLocalIds.remove(localId)
                    if let serverRow = response.message {
                        store.replaceLocalRow(localId: localId, with: serverRow)
                        // 创建回包到了：本地已撤回过的行（replaceLocalRow 保留了
                        // revokedAtMs）即按服务端 id 补发撤回，不复活；撤回
                        // POST 失败也无妨——该行现已是服务端已知 + 已撤回态，
                        // 下次同步的撤回补推会再发一次。
                        let revoked = store.loadAll().first(where: { $0.id == serverRow.id })?.revokedAtMs != nil
                        if revoked {
                            // 撤回确认提示只给本会话正在等的这次撤回（pending 集里有
                            // 该本地 id）：几天前离线撤回的行由同步默默补推，不弹旧 toast。
                            let awaitingConfirmation = strongSelf.pastSelfPendingRevokeLocalIds.contains(localId)
                            strongSelf.pastSelfPendingRevokeLocalIds.remove(localId)
                            // r25-49：同上，补发撤回也须等服务端确认才报“已撤回”。
                            strongSelf.pastSelfPushRevoke(serverRow.id) { [weak self] in
                                guard let strongSelf = self, strongSelf.isOwnProfile else { return }
                            }
                            if awaitingConfirmation, strongSelf.isOwnProfile {
                                BearyToast.show(in: strongSelf.view, message: NSLocalizedString("pastself.withdrawn_local_waiting_sync", comment: ""))
                            }
                        }
                        if strongSelf.isOwnProfile {
                            strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
                        }
                    } else if strongSelf.isOwnProfile {
                        // 成功回包无行：本地仍 localOnly，下一轮同步拉回；
                        // 先把重试态清掉，等下一轮同步（行仍显等待同步）。
                        strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
                    }
                case .failure(let error):
                    // 创建失败不再静默：网络/5xx 记失败、等待态行给点按重试；
                    // 业务码拒绝不重试（行仍仅保存在本设备，见等待态文案）。
                    if strongSelf.pastSelfCreateErrorIsRetryable(error) {
                        strongSelf.pastSelfCreateFailedLocalIds.insert(localId)
                    } else {
                        strongSelf.pastSelfCreateFailedLocalIds.remove(localId)
                    }
                    if strongSelf.isOwnProfile {
                        strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
                    }
                    // #37 回包丢失兜底：创建失败可能是服务端已保存、回包
                    // 丢了。再拉一次列表；若服务端已有内容全等的行，
                    // mergeServerRows 会让本地行认领服务端 id，不再重推。
                    // 拉取也失败则静默，下次同步再对齐。
                    BearyAPI.shared.fetchPastSelfMessages { [weak self] refetch in
                        DispatchQueue.main.async {
                            guard let strongSelf = self, let store = strongSelf.pastSelfStore() else { return }
                            guard case .success(let response) = refetch else { return }
                            store.mergeServerRows(response.messages ?? [])
                            if strongSelf.isOwnProfile {
                                strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
                            }
                        }
                    }
                }
            }
        }
    }

    /// r25-49：撤回确认回包到了才称“已撤回”。onConfirmed 只在服务端确认后调一次
    /// （调用方据此把“已在本机撤回，等待同步”换成“已撤回”）；本会话正在等的
    /// 撤回（待确认集里有 id）由这里直接提示「已撤回」，失败明示「撤回还没同步」；
    /// 同步默默补推的不弹旧 toast。
    func pastSelfPushRevoke(_ id: String, onConfirmed: (() -> Void)? = nil) {
        // 路线门：非云路线不补推撤回。本地撤回态已落盘即本地
        // 确认：清待确认集、调 onConfirmed，不让界面卡在等
        // 服务端确认；revokeSynced 不标，将来云路线恢复时
        // 同步扫描照常补发撤回。
        guard pastSelfAllowsServerSync() else {
            pastSelfPendingRevokeLocalIds.remove(id)
            onConfirmed?()
            return
        }
        BearyAPI.shared.revokePastSelfMessage(id: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self, let store = strongSelf.pastSelfStore() else { return }
                switch result {
                case .success:
                    // 撤回已获服务端确认：记确认，下次同步不再重发（服务端撤回
                    // 已幂等，重发无副作用、只浪费请求）；本会话正在等的这次
                    // 撤回才提示「已撤回」，同步默默补推的不弹旧 toast。
                    store.markRevokeSynced(id: id)
                    onConfirmed?()
                    if strongSelf.pastSelfPendingRevokeLocalIds.remove(id) != nil, strongSelf.isOwnProfile {
                    }
                case .failure:
                    // 撤回未获确认：本地撤回仍保留，下次同步再补推；本会话
                    // 正在等的这次撤回才明示，不静默。
                    if strongSelf.pastSelfPendingRevokeLocalIds.remove(id) != nil, strongSelf.isOwnProfile {
                        BearyToast.show(in: strongSelf.view, message: NSLocalizedString("pastself.withdraw_sync_retry", comment: ""))
                    }
                }
            }
        }
    }
}
