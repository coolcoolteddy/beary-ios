import UIKit

// O-2 拆分：导出我的数据（自 BearySettingsViewController.swift 纯搬移，零行为变化）

/// 导出服务端附加（/me 资料／会话／服务器篇分页）总预算与单
/// 请求短超时：本地篇是主文件、服务端只是附加，网络慢／断时
/// 不再串行等满每一页——总超时到点即用已读好的本地篇出文件，
/// 未获取的附加标 truncated 走部分导出确认。
enum BearyExportServerBudget {
    static let total: TimeInterval = 20
    static let perRequest: TimeInterval = 8

    /// 距总截止还剩多少（秒，下限 0）。
    static func remaining(until deadline: Date) -> TimeInterval {
        max(0, deadline.timeIntervalSinceNow)
    }

    /// 本次请求的短超时：不超过单请求上限，也不超过总预算剩余。
    static func requestTimeout(until deadline: Date) -> TimeInterval {
        min(perRequest, remaining(until: deadline))
    }
}

/// 本地导出篇预读：导出一开始就后台读盘，与服务端附加并行，
/// 服务端先回／失败／超时时本地篇已在手边，不再等服务端链
/// 跑完才开始读本地。结果经 DispatchGroup 同步，回调回主线程。
final class BearyExportLocalPreload {
    let accountId: Int
    private let group = DispatchGroup()
    private var result: (entries: [Entry], complete: Bool)?

    init(accountId: Int) {
        self.accountId = accountId
        group.enter()
        // 强持有到读完为止（队列持有闭包、闭包持有 self，
        // 无环）：调用方松手也不丢预读结果。
        DispatchQueue.global(qos: .userInitiated).async {
            self.result = BearyDiaryBookStore.localExportEntries(accountId: accountId)
            self.group.leave()
        }
    }

    func whenReady(_ completion: @escaping ((entries: [Entry], complete: Bool)) -> Void) {
        group.notify(queue: .main) {
            completion(self.result ?? (entries: [], complete: false))
        }
    }
}

extension BearySettingsViewController {

    /// 导出账号是否已变（主线程调用）：epoch 变化（切换/退出/新登录/
    /// 401 清态都会推 epoch）即变；currentUser 已存在且与钉住 id 不
    /// 同也算变。currentUser 为 nil 时不以 id 判（导出开始时可能尚未
    /// 刷新，epoch 已覆盖切换/退出情形），避免误杀。
    func exportPinChanged(_ pin: BearyExportPin) -> Bool {
        if !pin.scope.current() || (pin.userId ?? SessionManager.localAccountId) != pin.scope.accountId || BearyAPI.shared.authEpoch != pin.epoch { return true }
        if let pinnedId = pin.userId, let currentId = SessionManager.shared.currentUser?.id, currentId != pinnedId {
            return true
        }
        return false
    }

    /// 账号变化取消整次导出：只 toast、不拼文件、不出分享面板。
    /// 调用时导出链尚未产生文件（文件只在 buildAndShareExport 写盘，
    /// 该处取消另行删已写文件，见该方法）；分享面板尚未 present，
    /// 故无“停止分享”动作可做——已 present 的分享不在导出进行中，
    /// 不属本取消口径（见 PR 残留风险）。
    func cancelExportForAccountChange() {
        isExporting = false
        importExportRowButton?.isEnabled = true
        setExportProgress(nil)
        showToast(message: NSLocalizedString("settings.export.cancelled_account_switched", comment: ""))
    }

    /// Authentication does not authorize protected entries.
    @objc func exportButtonTapped() {
        guard !isExporting, let scope = BearyOrdinaryExportScope() else { return }
        isExporting = true
        importExportRowButton?.isEnabled = false
        BearyAppLockSettings.evaluate(
            reason: NSLocalizedString("settings.export.verify_reason", comment: "")) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isExporting = false
                self.importExportRowButton?.isEnabled = true
                guard granted, scope.current() else { return }
                self.beginJSONExport(scope: scope)
            }
        }
    }

    private func beginJSONExport(scope: BearyOrdinaryExportScope) {
        guard !isExporting else { return }
        // 账号隔离改造：导出全程固定导出账号与凭据。旧流程开头用共享
        // cookie 的 /me 拿 user，之后分页全走共享 cookie——中途切号
        // 会让 profile 是 A、entries 是 B。本流程：先读当前会话 token
        // 并钉住 epoch，再用该 token 走隔离 /me 确认账号；之后会话、
        // 我的、信箱、赞过四步全走该 token 的隔离请求，任一步（主线程
        // 边界）发现 epoch/账号变化即取消整单、不出文件。
        // 本地导出永不查登录（专家三轮第10项，Li 已批准）：无 token、
        // 身份未确认、/me 回空都直接导本地主文件，服务端附加未获取
        // 标 truncated；登录态只决定附加拿不拿得到，不挡本地导出。
        if SessionManager.shared.cloudSessionExpired {
            // 会话过期导本地主文件（纯本地批1），附加未获取标 truncated。
            exportGuestLocal(scope: scope, missingScopes: ["profile", "sessions", "server_entries"])
            return
        }
        guard let token = SessionManager.shared.currentSessionToken(), !token.isEmpty else {
            // 无 token 直接导本地：单桶日记不认账号，游客、已退出、
            // 身份未确认（冷启动断网 /me 未回）读的都是同一本地桶，
            // 不弹登录门。仅确认从未登录过的纯游客算完整导出；其余
            // 情形账户资料/会话/服务器篇附加未获取，标 truncated
            // 经部分导出确认后出文件，不冒充完整备份。
            // 完整谓词与确认纯本地游客同口径（身份已确认、无当前
            // 用户、保管库无会话、无有效 cookie），缺一即 truncated，
            // 不拿无 token 反推从未登录。
            let confirmedPureGuest = SessionManager.shared.identityResolved
                && SessionManager.shared.currentUser == nil
                && !SessionManager.shared.hasPriorSession
                && !SessionManager.shared.hasCachedSession
            exportGuestLocal(scope: scope, missingScopes: confirmedPureGuest
                ? [] : ["profile", "sessions", "server_entries"])
            return
        }
        let startEpoch = BearyAPI.shared.authEpoch
        isExporting = true
        importExportRowButton?.isEnabled = false
        showToast(message: NSLocalizedString("settings.export.exporting", comment: ""))
        setExportProgress(NSLocalizedString("settings.export.exporting", comment: ""))
        // 本地主文件与服务端附加并行：点按即后台预读本地篇，
        // /me／会话／分页在总预算内能拿多少拿多少，拿不到标
        // truncated，不让网络拖住本地导出。
        let preload = BearyExportLocalPreload(
            accountId: SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId)
        let deadline = Date().addingTimeInterval(BearyExportServerBudget.total)
        BearyAPI.shared.fetchMeWithToken(token, timeout: BearyExportServerBudget.requestTimeout(until: deadline)) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async {
                // 隔离 /me 在途时切号/退出都会推 epoch：先判变化再认回包。
                if BearyAPI.shared.authEpoch != startEpoch {
                    self.cancelExportForAccountChange()
                    return
                }
                if case .success(let user) = result, let userValue = user, let userId = userValue.id {
                    self.exportWithUser(userValue, pin: (userId: userId, token: token, epoch: startEpoch, scope: scope),
                                        preload: preload, deadline: deadline)
                } else {
                    // 本地主文件（批2 B）：/me 回空（会话已失效）或失败
                    // （断网/过期）都不整单失败、不弹登录门，读本地桶
                    // 组装；profile 只带已知 id 不带邮箱等旧缓存资料，
                    // 附加未获取标 truncated 确认后出文件。
                    let pin: BearyExportPin = (userId: SessionManager.shared.currentUser?.id, token: token, epoch: startEpoch, scope: scope)
                    let user = MeUser(id: pin.userId, email: nil, displayName: nil, handle: nil, avatar: nil, coverVer: nil, createdAt: nil, plus: nil, plusUntil: nil, plusFree: nil, isAdmin: nil, serialId: nil)
                    self.exportLocalFallback(user: user, pin: pin, missingScopes: ["profile", "sessions", "server_entries"],
                                             preload: preload)
                }
            }
        }
    }

    /// 本地 JSON 导出：只读单桶本地篇，不发任何网络请求。完整性
    /// 与登录版同口径——本地存档部分态走部分导出确认、文件标
    /// complete=false；真空才提示没有可导出的日记。
    func exportGuestLocal(scope: BearyOrdinaryExportScope, missingScopes: [String] = []) {
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let startEpoch = BearyAPI.shared.authEpoch
        isExporting = true
        importExportRowButton?.isEnabled = false
        showToast(message: NSLocalizedString("settings.export.exporting", comment: ""))
        setExportProgress(NSLocalizedString("settings.export.exporting", comment: ""))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let source = BearyDiaryBookStore.localExportEntries(accountId: accountId)
            guard let entries = scope.projection(server: [])?.entries else {
                DispatchQueue.main.async { [weak self] in self?.finishExportFailed() }
                return
            }
            let local = (entries: entries, complete: source.complete)
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 读盘期间登录／切号推了 epoch：游客导出作废，不出文件。
                guard BearyAPI.shared.authEpoch == startEpoch,
                      (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == accountId else {
                    self.cancelExportForAccountChange()
                    return
                }
                if local.entries.isEmpty && local.complete {
                    self.isExporting = false
                    self.importExportRowButton?.isEnabled = true
                    self.setExportProgress(nil)
                    self.showToast(message: NSLocalizedString("settings.markdown_export.empty", comment: ""))
                    return
                }
                let guest = SessionManager.shared.currentUser
                    ?? MeUser(id: SessionManager.localAccountId, email: nil, displayName: nil, handle: nil, avatar: nil, coverVer: nil, createdAt: nil, plus: nil, plusUntil: nil, plusFree: nil, isAdmin: nil, serialId: nil)
                let pin: BearyExportPin = (userId: accountId, token: "", epoch: startEpoch, scope: scope)
                var scopes = missingScopes
                if !local.complete { scopes.append("local_entries") }
                if scopes.isEmpty {
                    self.buildAndShareExport(user: guest, pin: pin, sessionsResp: nil, mineEntries: [])
                } else {
                    self.isExporting = false
                    self.importExportRowButton?.isEnabled = true
                    self.setExportProgress(nil)
                    self.presentPartialExportConfirm(totalCount: local.entries.count) { [weak self] in
                        self?.buildAndShareExport(user: guest, pin: pin, sessionsResp: nil, mineEntries: [], sensitiveNoticeShown: true, truncated: true, truncatedScopes: scopes, truncatedReason: local.complete ? "server_attachments_unavailable" : "local_archive_incomplete")
                    }
                }
            }
        }
    }

    /// 本地主文件兜底：服务器附加（资料/会话/分页）任一未获取时
    /// 读本地桶组装，合并已拉到的服务器篇（本地版胜），标
    /// truncated 并经部分导出确认；epoch 变化仍取消整单。
    func exportLocalFallback(user: MeUser, pin: BearyExportPin, missingScopes: [String],
                             sessionsResp: BearyAccountSessionsResponse? = nil,
                             serverEntries: [Entry] = [],
                             preload: BearyExportLocalPreload? = nil) {
        // 本地篇优先用导出开始时并行预读的那份（账号对得上才
        // 用）；没有预读／账号对不上才现读，合并仍走后台。
        let accountId = pin.userId ?? SessionManager.localAccountId
        let effectivePreload: BearyExportLocalPreload
        if let preload = preload, preload.accountId == accountId {
            effectivePreload = preload
        } else {
            effectivePreload = BearyExportLocalPreload(accountId: accountId)
        }
        effectivePreload.whenReady { [weak self] local in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let merged = pin.scope.projection(server: serverEntries)?.entries else {
                    DispatchQueue.main.async { [weak self] in self?.finishExportFailed() }
                    return
                }
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if self.exportPinChanged(pin) {
                        self.cancelExportForAccountChange()
                        return
                    }
                    if merged.isEmpty && local.complete {
                        self.isExporting = false
                        self.importExportRowButton?.isEnabled = true
                        self.setExportProgress(nil)
                        self.showToast(message: NSLocalizedString("settings.markdown_export.empty", comment: ""))
                        return
                    }
                    var scopes = missingScopes
                    if !local.complete { scopes.append("local_entries") }
                    self.isExporting = false
                    self.importExportRowButton?.isEnabled = true
                    self.setExportProgress(nil)
                    self.presentPartialExportConfirm(totalCount: merged.count) { [weak self] in
                        self?.buildAndShareExport(user: user, pin: pin, sessionsResp: sessionsResp, mineEntries: serverEntries, sensitiveNoticeShown: true, truncated: true, truncatedScopes: scopes, truncatedReason: "server_attachments_unavailable")
                    }
                }
            }
        }
    }

    /// 部分导出确认（触顶／本地存档部分态共用）：点继续才拼文件，
    /// 取消不出文件。文案与原触顶确认一致。
    func presentPartialExportConfirm(totalCount: Int, onContinue: @escaping () -> Void) {
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.export.partial_title", comment: ""), message: NSString.localizedStringWithFormat(NSLocalizedString("settings.export.partial_message", comment: "") as NSString, totalCount) as String, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.export.continue_share", comment: ""), style: .default, handler: { onContinue() }),
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    func finishExportFailed() {
        isExporting = false
        importExportRowButton?.isEnabled = true
        setExportProgress(nil)
        showToast(message: NSLocalizedString("settings.export.failed_retry", comment: ""))
    }

    /// 2026-10-29（P2-13）：导出进度提示——串行四阶段在行副文案上轮换，结束（失败/触顶确认前）复原；
    /// 只改副文案文字，不重建行、不播动效；nil = 清空（无静态副文案）。
    /// 审计三轮第 24 项：直出成功路径不再于四阶段结束时复原，buildAndShareExport
    /// 置“正在生成文件…”、文件写完（成功 present 前 / 失败 toast 前）才复原。
    func setExportProgress(_ text: String?) {
        DispatchQueue.main.async { [weak self] in
            self?.importExportDetailLabel.text = text ?? ""
            self?.importExportRowButton?.accessibilityValue = text
        }
    }

    /// Markdown 导出点按：本地日记打包 zip 分享。无登录门——未登录读 -1 号
    /// 游客桶（#3096 落地前该桶为空，即“没有可导出的日记”）；导出态与
    /// 失败 toast 沿用 JSON 导出口径，空库单独提示。
    @objc func exportMarkdownButtonTapped() {
        guard !isMarkdownExporting, let scope = BearyOrdinaryExportScope() else { return }
        isMarkdownExporting = true
        markdownExportButton.isEnabled = false
        presentMarkdownPhotoChoice(accountId: scope.accountId, scope: scope)
    }

    /// Reset the Markdown chooser after cancellation.
    private func finishMarkdownExportGate() {
        isMarkdownExporting = false
        markdownExportButton.isEnabled = true
        importExportDetailLabel.text = ""
        markdownExportButton.accessibilityValue = nil
    }

    /// 照片定位选择（2026-12-19 Li 定）：默认剥定位 EXIF 在前，
    /// 原图导出（保留定位）须显式点选；取消不导出。
    private func presentMarkdownPhotoChoice(accountId: Int, scope: BearyOrdinaryExportScope) {
        guard presentedViewController == nil else {
            finishMarkdownExportGate()
            showToast(message: NSLocalizedString("settings.export.failed_retry", comment: ""))
            return
        }
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("settings.markdown_export.photo_choice_title", comment: ""),
            message: NSLocalizedString("settings.markdown_export.photo_choice_message", comment: ""),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("settings.markdown_export.photo_strip_gps", comment: ""), style: .default, handler: { [weak self] in
                    self?.startMarkdownExport(accountId: accountId, scope: scope, keepOriginalPhotos: false)
                }),
                BearyConfirmSheet.Action(title: NSLocalizedString("settings.markdown_export.photo_keep_original", comment: ""), style: .default, handler: { [weak self] in
                    self?.startMarkdownExport(accountId: accountId, scope: scope, keepOriginalPhotos: true)
                }),
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel, handler: { [weak self] in
                    self?.finishMarkdownExportGate()
                }),
            ],
            onDismissWithoutAction: { [weak self] in
                self?.finishMarkdownExportGate()
            }
        )
    }

    private func startMarkdownExport(accountId: Int, scope: BearyOrdinaryExportScope, keepOriginalPhotos: Bool) {
        importExportDetailLabel.text = NSLocalizedString("settings.export.exporting", comment: "")
        markdownExportButton.accessibilityValue = importExportDetailLabel.text
        BearyMarkdownExport.exportAll(accountId: accountId, scope: scope, keepOriginalPhotos: keepOriginalPhotos) { [weak self] result in
            guard let self = self else {
                if case .success(let report) = result { try? FileManager.default.removeItem(at: report.zipURL) }
                return
            }
            self.isMarkdownExporting = false
            self.markdownExportButton.isEnabled = true
            self.importExportDetailLabel.text = ""
            self.markdownExportButton.accessibilityValue = nil
            switch result {
            case .success(let report):
                BearyDevLastTransfer.record(NSLocalizedString("devmode.diag.export_markdown_done", comment: ""))
                // 完整度在分享前先说清（专家审查 20）：缺图/视频/附件时
                // 先确认再出分享面板，不等分享完才 toast 告知不完整。
                var parts: [String] = []
                if report.missingImages > 0 {
                    parts.append(NSString.localizedStringWithFormat(NSLocalizedString("settings.markdown_export.missing_images", comment: "") as NSString, report.missingImages) as String)
                }
                if report.videosNotIncluded > 0 {
                    parts.append(NSString.localizedStringWithFormat(NSLocalizedString("settings.markdown_export.videos_not_included", comment: "") as NSString, report.videosNotIncluded) as String)
                }
                if report.missingAttachments > 0 {
                    parts.append(NSString.localizedStringWithFormat(NSLocalizedString("settings.markdown_export.missing_attachments", comment: "") as NSString, report.missingAttachments) as String)
                }
                if report.collectionsMissing {
                    parts.append(NSLocalizedString("settings.markdown_export.collections_missing", comment: ""))
                }
                let share: () -> Void = { [weak self] in
                    guard let self = self, scope.current() else {
                        try? FileManager.default.removeItem(at: report.zipURL)
                        return
                    }
                    // 生成期间用户可能已打开别的弹窗：从最上层呈现，
                    // 不从已被遮住的设置页 present 被系统静默丢弃。
                    let presenter = BearyPlusGate.topPresenter(from: self)
                    let activity = UIActivityViewController(activityItems: [report.zipURL], applicationActivities: nil)
                    BearyShareSheet.present(activity, from: presenter, sourceView: presenter.view, sourceRect: CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)) { _, _, _, _ in
                        try? FileManager.default.removeItem(at: report.zipURL)
                    }
                }
                if parts.isEmpty {
                    share()
                } else {
                    BearyConfirmSheet.show(
                        from: self,
                        title: NSLocalizedString("settings.export.partial_title", comment: ""),
                        message: parts.joined(separator: NSLocalizedString("common.list_separator", comment: "")),
                        actions: [
                            BearyConfirmSheet.Action(title: NSLocalizedString("settings.export.continue_share", comment: ""), style: .default, handler: { share() }),
                            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel, handler: {
                                try? FileManager.default.removeItem(at: report.zipURL)
                            })
                        ],
                        onDismissWithoutAction: {
                            try? FileManager.default.removeItem(at: report.zipURL)
                        }
                    )
                }
            case .failure(let error):
                if let exportError = error as? BearyMarkdownExport.ExportError, exportError == .empty {
                    BearyDevLastTransfer.record(NSLocalizedString("settings.markdown_export.empty", comment: ""))
                    self.showToast(message: NSLocalizedString("settings.markdown_export.empty", comment: ""))
                } else {
                    BearyDevLastTransfer.record(NSLocalizedString("settings.export.failed_retry", comment: ""))
                    self.showToast(message: NSLocalizedString("settings.export.failed_retry", comment: ""))
                }
            }
        }
    }

    /// Device authentication is required even for an ordinary unencrypted backup.
    /// 不含暗格。缺媒体数在分享前明说并确认，不静默丢。
    @objc func backupButtonTapped() {
        guard canChooseManualBackupOptions else { return }
        guard let scope = BearyOrdinaryExportScope(includeDrafts: true) else {
            showToast(message: NSLocalizedString("settings.export.failed_retry", comment: ""))
            return
        }
        // One choice belongs to this presentation only. No persistent setting
        // or conflict-store read before the ordinary device authentication.
        var includeConflicts = false
        let toggle = BearyConfirmSheet.Toggle(
            title: NSLocalizedString("settings.backup.conflicts.include", comment: ""),
            subtitle: NSLocalizedString("settings.backup.conflicts.scope", comment: ""),
            isOn: false, onChange: { includeConflicts = $0 })
        BearyConfirmSheet.show(
            from: self, title: NSLocalizedString("settings.backup.title", comment: ""),
            message: NSLocalizedString("settings.backup.conflicts.warning", comment: ""),
            actions: [
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("settings.backup.conflicts.create", comment: ""),
                    style: .default, handler: { [weak self] in
                        guard let self, self.canChooseManualBackupOptions else { return }
                        guard scope.current() else {
                            self.showToast(message: NSLocalizedString("settings.export.failed_retry", comment: ""))
                            return
                        }
                        self.authenticateManualBackup(scope: scope, includeConflicts: includeConflicts)
                    }),
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
            ], toggle: toggle)
    }

    private var canChooseManualBackupOptions: Bool {
        guard !isBackingUp, !isDiaryImporting, !isExporting, !isMarkdownExporting,
              UIApplication.shared.applicationState == .active,
              viewIfLoaded?.window != nil, viewIfLoaded?.isHidden == false else { return false }
        var node: UIViewController? = self
        while let current = node {
            guard current.presentedViewController == nil, !current.isBeingDismissed,
                  !current.isMovingFromParent else { return false }
            node = current.parent
        }
        return true
    }

    private func authenticateManualBackup(scope: BearyOrdinaryExportScope, includeConflicts: Bool) {
        isBackingUp = true
        importExportDetailLabel.text = NSLocalizedString("settings.backup.exporting", comment: "")
        BearyAppLockSettings.evaluate(
            reason: NSLocalizedString("settings.backup.verify_reason", comment: "")) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard granted, scope.current() else {
                    self.finishBackupGate()
                    return
                }
                self.startBackupExport(scope: scope, includeConflicts: includeConflicts)
            }
        }
    }

    private func finishBackupGate() {
        isBackingUp = false
        importExportDetailLabel.text = ""
    }

    private func startBackupExport(scope: BearyOrdinaryExportScope, includeConflicts: Bool) {
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        BearyBackup.exportAll(accountId: accountId, scope: scope, includeConflicts: includeConflicts) { [weak self] result in
            guard let self = self else {
                if case .success(let report) = result {
                    try? FileManager.default.removeItem(at: report.zipURL)
                }
                return
            }
            self.isBackingUp = false
            self.importExportDetailLabel.text = ""
            // 打包期间切号：删包不分享，设置段可能已是新账号的。
            if !scope.current() || (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) != accountId {
                if case .success(let report) = result {
                    try? FileManager.default.removeItem(at: report.zipURL)
                }
                self.showToast(message: NSLocalizedString("settings.export.cancelled_account_switched", comment: ""))
                return
            }
            switch result {
            case .success(let report):
                let share: () -> Void = { [weak self] in
                    guard let self = self, scope.current() else {
                        try? FileManager.default.removeItem(at: report.zipURL)
                        return
                    }
                    let presenter = BearyPlusGate.topPresenter(from: self)
                    let activity = UIActivityViewController(
                        activityItems: [report.zipURL], applicationActivities: nil)
                    BearyShareSheet.present(
                        activity, from: presenter, sourceView: presenter.view,
                        sourceRect: CGRect(
                            x: presenter.view.bounds.midX, y: presenter.view.bounds.midY,
                            width: 1, height: 1)) { _, completed, _, error in
                        try? FileManager.default.removeItem(at: report.zipURL)
                        guard completed, error == nil, report.missingMedia == 0, scope.current(),
                              let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return }
                        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
                            _ = BearyLocalClearDurableState.withLocalMutation(ticket) {
                                scope.current() && BearyDiaryBackupMarkers.rememberExported(report.diaryReceiptHashes, owner: accountId)
                            }
                        }
                    }
                }
                // A copy can be removed while the confirmation is open. The
                // receipt contains file stamps only. Never scan files on main.
                let confirmShare: () -> Void = { [weak self] in
                    guard report.conflictCount > 0 else { share(); return }
                    guard let self, self.canChooseManualBackupOptions, scope.current() else {
                        try? FileManager.default.removeItem(at: report.zipURL)
                        return
                    }
                    self.isBackingUp = true
                    let conflictsCurrent = report.conflictsCurrent
                    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                        let unchanged = conflictsCurrent()
                        DispatchQueue.main.async { [weak self] in
                            self?.finishBackupGate()
                            guard let self, self.canChooseManualBackupOptions, scope.current(), unchanged else {
                                try? FileManager.default.removeItem(at: report.zipURL)
                                if let self, self.canChooseManualBackupOptions {
                                    let message = unchanged
                                        ? NSLocalizedString("settings.export.failed_retry", comment: "")
                                        : NSLocalizedString("settings.backup.conflicts.unavailable", comment: "")
                                    self.showToast(message: message)
                                }
                                return
                            }
                            share()
                        }
                    }
                }
                // 分享确认恒显：先明示备份包未加密，缺媒体再
                // 拼一行缺数，不静默丢也不静默分享。弹窗在途时
                // ConfirmSheet 从最上层呈现（main 口径），不中止。
                var message = NSLocalizedString("settings.backup.unencrypted_notice", comment: "")
                if report.hasDiaryMarkers {
                    message += "\n" + NSLocalizedString("settings.backup.v3_notice", comment: "")
                }
                if includeConflicts {
                    message += "\n" + (NSString.localizedStringWithFormat(
                        NSLocalizedString("settings.backup.conflicts.included", comment: "") as NSString,
                        report.conflictCount) as String)
                }
                if report.missingMedia > 0 {
                    message += "\n" + (NSString.localizedStringWithFormat(
                        NSLocalizedString("settings.backup.missing_media", comment: "") as NSString,
                        report.missingMedia) as String)
                }
                BearyConfirmSheet.show(
                    from: self,
                    title: NSLocalizedString("settings.backup.title", comment: ""),
                    message: message,
                    actions: [
                        BearyConfirmSheet.Action(
                            title: NSLocalizedString("settings.export.continue_share", comment: ""),
                            style: .default, handler: confirmShare),
                        BearyConfirmSheet.Action(
                            title: NSLocalizedString("common.cancel", comment: ""),
                            style: .cancel, handler: {
                                try? FileManager.default.removeItem(at: report.zipURL)
                            }),
                    ],
                    onDismissWithoutAction: {
                        try? FileManager.default.removeItem(at: report.zipURL)
                })
            case .failure(let error):
                if let exportError = error as? BearyBackup.ExportError,
                   exportError == .empty {
                    self.showToast(message: NSLocalizedString("settings.markdown_export.empty", comment: ""))
                } else if let exportError = error as? BearyBackup.ExportError,
                          exportError == .conflictsUnavailable {
                    self.showToast(message: NSLocalizedString("settings.backup.conflicts.unavailable", comment: ""))
                } else if let exportError = error as? BearyBackup.ExportError,
                          exportError == .incomplete {
                    self.showToast(message: NSLocalizedString("settings.repair.done.incomplete", comment: ""))
                } else if let exportError = error as? BearyBackup.ExportError,
                          exportError == .diskFull {
                    self.showToast(message: NSLocalizedString("settings.backup.disk_full", comment: ""))
                } else {
                    self.showToast(message: NSLocalizedString("settings.export.failed_retry", comment: ""))
                }
            }
        }
    }

    func exportWithUser(_ user: MeUser, pin: BearyExportPin,
                        preload: BearyExportLocalPreload? = nil,
                        deadline: Date = Date().addingTimeInterval(BearyExportServerBudget.total)) {
        var sessionsResp: BearyAccountSessionsResponse?
        var mineEntries: [Entry] = []
        // 第 7 项：分页结果不再静默丢弃——任一 scope 失败即整单 fail-closed，
        // 任一 scope 触顶即整单走部分导出标注；失败优先于触顶（先判失败）。
        var exportFailedReason: String?
        var exportTruncated = false
        // 第四轮审计 #41：触顶时原因与 scope 不再只折成布尔——记下触顶的
        // scope 名与原因，随后传进 buildAndShareExport 写进 JSON。
        var exportTruncatedScopes: [String] = []
        var exportTruncatedReason: String?
        var sessionsFailed = false
        // 服务端附加并行（本地化补审 9）：会话与服务器篇分页同时
        // 发、本地篇已在导出开始时并行预读，三路谁慢都不串行堵
        // 后面；共享变量只在主线程写（两路回包都先回主线程）。
        // 总预算到点还没齐的附加直接放弃，未获取标 truncated
        // 用本地篇出文件，迟到回包凭 settled 丢弃。网络失败同
        // 理：会话失败不再串行等分页，分页与它并行、各自短超时。
        var sessionsDone = false
        var entriesDone = false
        var settled = false
        var deadlineWork: DispatchWorkItem?
        let applyScopeResult: (BearyExportPageResult, inout [Entry], String) -> Void = { result, entries, scopeName in
            entries = result.entries
            if !result.complete {
                if result.reason == "已达 20 页上限" || result.reason == "游标不完整" || result.reason == "游标未推进" || result.reason == "export_timeout" {
                    exportTruncated = true
                    exportTruncatedScopes.append(scopeName)
                    if exportTruncatedReason == nil {
                        exportTruncatedReason = result.reason
                    }
                } else {
                    exportFailedReason = result.reason ?? "分页失败"
                }
            }
        }
        // 账号变化取消整单只做一次：并行两路与总超时计时器
        // 谁先发现谁取消，后到的回包凭 settled 直接丢弃。
        let cancelOnce: () -> Void = { [weak self] in
            guard let self = self, !settled else { return }
            settled = true
            deadlineWork?.cancel()
            self.cancelExportForAccountChange()
        }
        let finish: () -> Void = { [weak self] in
            guard let self = self, !settled else { return }
            settled = true
            deadlineWork?.cancel()
            // 账号变化取消优先于失败/触顶：只 toast 取消、不拼 JSON、
            // 不出文件、不出分享面板；无残留文件（文件只在
            // buildAndShareExport 写盘，本处根本没进该方法）。
            if self.exportPinChanged(pin) {
                self.cancelExportForAccountChange()
                return
            }
            // 本地主文件（批2 B）：会话/分页失败不整单失败，本地桶
            // 组装主文件，已拉服务器篇并集，附加未获取标 truncated。
            if sessionsFailed || exportFailedReason != nil {
                var scopes: [String] = []
                if sessionsFailed { scopes.append("sessions") }
                if exportFailedReason != nil { scopes.append("server_entries") }
                self.exportLocalFallback(user: user, pin: pin, missingScopes: scopes,
                                         sessionsResp: sessionsResp, serverEntries: mineEntries,
                                         preload: preload)
                return
            }
            // 合并本地篇（本地化批4支13）：服务端分页只含已同步篇，
            // 只留本机／离线编辑未同步／游客并入的篇只在本地存档里。
            // 本地篇用导出开始时并行预读的那份，后台合并、按 id
            // 去重本地版胜；本地存档部分态与服务端触顶同走部分
            // 导出确认，complete 如实标 false，不让半截本地盘
            // 冒充完整备份。
            let serverEntries = mineEntries
            let accountId = pin.userId ?? SessionManager.localAccountId
            let serverTruncated = exportTruncated
            let serverScopes = exportTruncatedScopes
            let serverReason = exportTruncatedReason
            let effectivePreload: BearyExportLocalPreload
            if let preload = preload, preload.accountId == accountId {
                effectivePreload = preload
            } else {
                effectivePreload = BearyExportLocalPreload(accountId: accountId)
            }
            effectivePreload.whenReady { [weak self] local in
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    guard let snapshot = pin.scope.projection(server: serverEntries) else {
                        DispatchQueue.main.async { [weak self] in self?.finishExportFailed() }
                        return
                    }
                    let merged = snapshot.entries
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        if self.exportPinChanged(pin) {
                            self.cancelExportForAccountChange()
                            return
                        }
                        var truncated = serverTruncated
                        var scopes = serverScopes
                        if snapshot.unverifiedRemote {
                            truncated = true
                            scopes.append("server_entries")
                        }
                        var reason = serverReason
                        if !local.complete {
                            truncated = true
                            scopes.append("local_entries")
                            if reason == nil { reason = "local_archive_incomplete" }
                        }
                        // 触顶／本地部分态：分享前先弹明确标注，用户点
                        // “继续分享”才拼文件、出分享面板；点取消则不出
                        // 文件。N = 合并后文件内总篇数。确认前先复原
                        // （与旧口径一致）；确认后 buildAndShareExport
                        // 会重新置“正在生成文件…”并在文件写完后复原，
                        // 取消则保持复原态。
                        if truncated {
                            self.isExporting = false
                            self.importExportRowButton?.isEnabled = true
                            self.setExportProgress(nil)
                            self.presentPartialExportConfirm(totalCount: merged.count) { [weak self] in
                                self?.buildAndShareExport(user: user, pin: pin, sessionsResp: sessionsResp, mineEntries: serverEntries, sensitiveNoticeShown: true, truncated: true, truncatedScopes: scopes, truncatedReason: reason)
                            }
                            return
                        }
                        self.buildAndShareExport(user: user, pin: pin, sessionsResp: sessionsResp, mineEntries: serverEntries)
                    }
                }
            }
        }
        // 总预算已耗尽（/me 就等满了）：服务端附加整段放弃，
        // 直接用预读好的本地篇出部分导出，不再发新请求。
        guard BearyExportServerBudget.remaining(until: deadline) > 0.5 else {
            settled = true
            if exportPinChanged(pin) {
                cancelExportForAccountChange()
            } else {
                exportLocalFallback(user: user, pin: pin,
                                    missingScopes: ["sessions", "server_entries"],
                                    preload: preload)
            }
            return
        }
        // 总超时计时器：单请求短超时之外的兜底——到点附加还没
        // 齐就用本地篇＋已拿到的附加收尾，不无限等网络。
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !settled else { return }
            settled = true
            if self.exportPinChanged(pin) {
                self.cancelExportForAccountChange()
                return
            }
            var scopes: [String] = []
            if !sessionsDone || sessionsFailed { scopes.append("sessions") }
            if !entriesDone || exportFailedReason != nil { scopes.append("server_entries") }
            scopes.append(contentsOf: exportTruncatedScopes)
            self.exportLocalFallback(user: user, pin: pin, missingScopes: scopes,
                                     sessionsResp: sessionsResp, serverEntries: mineEntries,
                                     preload: preload)
        }
        deadlineWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + BearyExportServerBudget.remaining(until: deadline),
            execute: work)
        setExportProgress(NSLocalizedString("settings.export.step2_mine", comment: ""))
        // 账号隔离改造：会话与分页都走钉住 token 的隔离请求；
        // 回包先回主线程查钉住账号，变了即取消整单。两路并行
        // 发出，各自短超时（不超过总预算剩余）。
        BearyAPI.shared.fetchAccountSessionsWithToken(
            pin.token, timeout: BearyExportServerBudget.requestTimeout(until: deadline)) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async {
                guard !settled else { return }
                if self.exportPinChanged(pin) {
                    cancelOnce()
                    return
                }
                // 会话是可选附加：失败只标记，不挡分页与本地篇，
                // finish 走本地主文件兜底（批2 B）。
                if case .success(let resp) = result {
                    sessionsResp = resp
                } else {
                    sessionsFailed = true
                }
                sessionsDone = true
                if entriesDone { finish() }
            }
        }
        fetchAllEntries(scope: .mine, pin: pin, deadline: deadline) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, !settled else { return }
                if self.exportPinChanged(pin) || result.reason == "账号已切换" {
                    cancelOnce()
                    return
                }
                applyScopeResult(result, &mineEntries, NSLocalizedString("search.my_diaries", comment: ""))
                entriesDone = true
                if sessionsDone { finish() }
            }
        }
    }

    /// 导出文件拼装 + 分享面板（原 exportWithUser 内 group.notify 后半段原样挪出，
    /// JSON/写文件两处“导出失败，请重试”文案与触发条件均不动；仅调用点改为
    /// 成功直出、触顶经用户确认后出，失败路径根本不进本方法）。
    /// 审计三轮第 24 项：字典映射、JSONSerialization、String 转码、fileData.write
    /// 全移后台队列（userInitiated），主线程只做进度文案、复原与 present 分享面板；
    /// 后台失败回主线程走原失败分支（同文案 toast + 复原），成功回主线程复原后 present。
    /// 拼装函数只读传入的模型值（export*Dict 均为纯字典映射，不碰 UI），可安全离主线程。
    func buildAndShareExport(user: MeUser, pin: BearyExportPin, sessionsResp: BearyAccountSessionsResponse?, mineEntries: [Entry], sensitiveNoticeShown: Bool = false, truncated: Bool = false, truncatedScopes: [String] = [], truncatedReason: String? = nil, collectionsTruncationConfirmed: Bool = false) {
        // 主线程：进入生成阶段——直出路径沿用已置的 isExporting/禁用态，触顶确认
        // 路径在此重新置位；两种路径都在文件写完后统一复原。
        // 账号隔离改造：生成前（触顶确认后才进本方法，确认到生成之间
        // 可能已切号）先查钉住账号，变了即取消、不写文件；写盘后、
        // present 分享面板前再查一次，变了即删已写文件、不 present。
        if exportPinChanged(pin) {
            cancelExportForAccountChange()
            return
        }
        // 第十轮审计 #9：分享前提示敏感内容——文件含账户资料、私密日记与
        // 登录设备信息。直出路径在此先弹一次确认再生成；触顶路径已在
        // “部分导出”确认里带过同一句，不再重复弹。取消／直接关闭只复原
        // 导出态、不出文件、不出分享面板（不 toast，用户主动取消）。
        if !sensitiveNoticeShown {
            BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.export.sensitive_title", comment: ""), message: NSLocalizedString("settings.export.sensitive_message", comment: ""), actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("settings.export.continue_share", comment: ""), style: .default, handler: { [weak self] in
                    self?.buildAndShareExport(user: user, pin: pin, sessionsResp: sessionsResp, mineEntries: mineEntries, sensitiveNoticeShown: true, truncated: truncated, truncatedScopes: truncatedScopes, truncatedReason: truncatedReason, collectionsTruncationConfirmed: collectionsTruncationConfirmed)
                }),
            ], onDismissWithoutAction: { [weak self] in
                guard let self = self else { return }
                self.isExporting = false
                self.importExportRowButton?.isEnabled = true
                self.setExportProgress(nil)
            })
            return
        }
        isExporting = true
        importExportRowButton?.isEnabled = false
        setExportProgress(NSLocalizedString("settings.export.generating_file", comment: ""))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            guard let projection = pin.scope.projection(server: mineEntries),
                  truncated || !projection.unverifiedRemote else {
                DispatchQueue.main.async { self.finishExportFailed() }
                return
            }
            let shareEntries = BearyDiaryBookStore.jsonShareEntries(projection.entries)
            let includedIds = Set(shareEntries.compactMap(\.id))
            // 四类集合随包（评论含墓碑与图字节、快照含星标、
            // 日记本含封面字节与指派、收藏含墓碑），暗格篇的
            // 记录随篇一并排除。收集读盘在本后台队列，与真备份
            // ／Markdown 同口径 requireComplete：读不全（损坏／
            // 高版本 schema）或评论图／封面缺字节时不静默变空
            // 冒充 complete，先走既有部分导出确认，文件自带
            // truncated_scopes 含 collections 与缺字节计数。
            // Shared collection projection excludes the same reserved IDs
            // and vault before collecting their comment image bytes.
            guard pin.scope.current(), pin.scope.accountId == (pin.userId ?? SessionManager.localAccountId) else {
                DispatchQueue.main.async { self.cancelExportForAccountChange() }
                return
            }
            let collectionsAccountId = pin.scope.accountId
            let completeCollections = BearyExportCollections.collectExport(
                accountId: collectionsAccountId,
                entryIds: includedIds, includeAllBooks: true, requireComplete: true)
            var collections = completeCollections
                ?? BearyExportCollections.collectExport(
                    accountId: collectionsAccountId,
                    entryIds: includedIds, includeAllBooks: true, requireComplete: false)
                ?? BearyExportCollections.Payload()
            let liveCommentHashes = Set(
                collections.comments.filter { !$0.deleted }.compactMap { $0.imageHash })
            collections.commentImageData = collections.commentImageData
                .filter { liveCommentHashes.contains($0.key) }
            let collectionsDict = BearyExportCollections.dictionary(collections)
            let missingCollectionMedia = BearyExportCollections
                .missingMediaCount(collections)
            let collectionsIncomplete = completeCollections == nil
                || missingCollectionMedia > 0
                || (collectionsDict == nil && !collections.isEmpty)
            if collectionsIncomplete, !collectionsTruncationConfirmed {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    if self.exportPinChanged(pin) {
                        self.cancelExportForAccountChange()
                        return
                    }
                    self.isExporting = false
                    self.importExportRowButton?.isEnabled = true
                    self.setExportProgress(nil)
                    var scopes = truncatedScopes
                    if !scopes.contains("collections") {
                        scopes.append("collections")
                    }
                    self.presentPartialExportConfirm(
                        totalCount: shareEntries.count) { [weak self] in
                        self?.buildAndShareExport(
                            user: user, pin: pin, sessionsResp: sessionsResp,
                            mineEntries: mineEntries, sensitiveNoticeShown: true,
                            truncated: true, truncatedScopes: scopes,
                            truncatedReason: truncatedReason
                                ?? "collections_incomplete",
                            collectionsTruncationConfirmed: true)
                    }
                }
                return
            }
            var data: [String: Any] = [:]
            data["exported_at"] = BearyFormatters.iso8601String(from: Date())
            // 专家审查19：导出包带格式版本，跨大版本/降级导入可识别（旧包无此键按 v0）。
            // v2（Li 2026-12-19 导出所有东西都含）：顶层新增评论／快照／
            // 日记本／收藏四类集合，导入按原 id 映射恢复。
            data["format_version"] = 2
            data["site"] = "teddyhn.com"
            data["profile"] = self.exportProfileDict(user: user)
            if pin.userId == SessionManager.localAccountId {
                data["guest"] = true
            }
            if let resp = sessionsResp, let list = resp.sessions {
                data["sessions"] = list.map { self.exportSessionDict(session: $0) }
            }
            // 第四轮审计 #41：文件自带完整性——complete 区分完整/截断导出；
            // counts 按组计数；截断时另记触顶 scope 与原因。集合段
            // 不完整同样进 truncated_scopes，判定落在拼装层。
            let effectiveTruncated = truncated || collectionsIncomplete
            var effectiveScopes = truncatedScopes
            if collectionsIncomplete, !effectiveScopes.contains("collections") {
                effectiveScopes.append("collections")
            }
            data["complete"] = !effectiveTruncated
            var counts: [String: Any] = [:]
            if let resp = sessionsResp, let list = resp.sessions {
                counts["sessions"] = list.count
            }
            if effectiveTruncated {
                data["truncated_scopes"] = effectiveScopes
                if let reason = truncatedReason
                    ?? (collectionsIncomplete ? "collections_incomplete" : nil) {
                    data["truncation_reason"] = reason
                }
            }
            data["share_format"] = true
            data["excludes"] = ["vault", "locked", "device_only", "media_bytes", "drafts", "trash", "templates", "settings"]
            counts["diaries"] = shareEntries.count
            guard pin.scope.current() else {
                DispatchQueue.main.async { self.cancelExportForAccountChange() }
                return
            }
            data["diaries"] = shareEntries.map { self.exportEntryDict(entry: $0, isPrivate: false, accountId: pin.userId) }
            if let collectionsDict {
                for (key, value) in collectionsDict where key != "entry_files" {
                    data[key] = value
                }
                counts["comments"] = collections.comments.filter { !$0.deleted }.count
                counts["snapshots"] = collections.snapshots.reduce(0) { $0 + $1.snapshots.count }
                counts["books"] = collections.books.count
                counts["bookmarks"] = collections.bookmarks.filter { $0.deleted == 0 }.count
            }
            if missingCollectionMedia > 0 {
                counts["missing_collection_media"] = missingCollectionMedia
            }
            data["counts"] = counts
            guard let jsonData = try? JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys]) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.isExporting = false
                    self.importExportRowButton?.isEnabled = true
                    self.setExportProgress(nil)
                    self.showToast(message: NSLocalizedString("settings.export.failed_retry", comment: ""))
                }
                return
            }
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyy-MM-dd-HHmmss"
            // 审计 P2：文件名加时间戳 + UUID 后缀，分享面板未收起时再导出不互相覆盖/删除。
            let fileName = "teddyhn-data-" + fmt.string(from: Date()) + "-" + String(UUID().uuidString.prefix(8)) + ".json"
            let fileURL = BearyPaths.temporary.appendingPathComponent(fileName)
            // 第 18 轮㉓：流式写 BOM＋JSON 字节，不再经 String 中转整份复制；
            // 任何一步失败都走导出失败，不产出只含 BOM 的空文件。
            let exportWriteSucceeded: Bool = {
                guard FileManager.default.createFile(atPath: fileURL.path, contents: nil) else { return false }
                do {
                    let handle = try FileHandle(forWritingTo: fileURL)
                    defer { try? handle.close() }
                    try handle.write(contentsOf: Data([0xEF, 0xBB, 0xBF]))
                    try handle.write(contentsOf: jsonData)
                    return true
                } catch {
                    return false
                }
            }()
            guard exportWriteSucceeded else {
                try? FileManager.default.removeItem(at: fileURL)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.isExporting = false
                    self.importExportRowButton?.isEnabled = true
                    self.setExportProgress(nil)
                    self.showToast(message: NSLocalizedString("settings.export.failed_retry", comment: ""))
                }
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { try? FileManager.default.removeItem(at: fileURL); return }
                // 生成期间切号：删刚写的文件、不出分享面板（分享面板
                // 一旦 present 即不在导出进行中，见 cancel 说明）。
                if self.exportPinChanged(pin) {
                    try? FileManager.default.removeItem(at: fileURL)
                    self.cancelExportForAccountChange()
                    return
                }
                self.isExporting = false
                self.importExportRowButton?.isEnabled = true
                self.setExportProgress(nil)
                BearyDevLastTransfer.record(NSString.localizedStringWithFormat(NSLocalizedString("devmode.diag.export_json_done_format", comment: "") as NSString, shareEntries.count) as String)
                let activity = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
                // S3：分享结束即删本次临时文件——完成、取消、失败路径都清，
                // 不留导出 JSON 在 tmp 里；完成回调在分享面板收起后才跑，活动方已读完文件。
                BearyShareSheet.present(activity, from: self, sourceView: self.importExportRowButton ?? self.view, sourceRect: self.importExportRowButton?.bounds ?? self.view.bounds) { [weak self] _, _, _, _ in
                    try? FileManager.default.removeItem(at: fileURL)
                }
            }
        }
    }

    /// 分页拉全一个 scope：limit=50、guard 20 页（网页 fetchAll 同口径），
    /// 游标 before + before_id（App fetchEntries 既有口径，服务端 created_at DESC, id DESC）。
    /// 账号隔离改造：分页全程走钉住 token 的隔离请求；每页发出前与回包
    /// 后各查一次 epoch——切换/退出/401 都会推 epoch，故 epoch 变化即
    /// 账号变化，以 reason="账号已切换" 回包，调用方（主线程边界）据
    /// 此取消整单。epoch 读取走 BearyAPI 的串行队列，分页后台线程读
    /// 安全；id 比对留给主线程边界（exportPinChanged），不在此做。
    /// complete=false 另有情形——账号已切换（reason 如上），
    /// 调用方不得把它当失败/触顶处理（见 exportWithUser 链）。
    /// 审计 18 轮⑲：游标校验——空 before_id 由 fetchEntriesWithToken
    /// 滤掉不再发出；下一页游标与本页游标相同即按截断处理
    /// （reason="游标未推进"，见 fetchScopePage 四轮审计 #42 守卫）。
    func fetchAllEntries(scope: BearyAPI.Scope, pin: BearyExportPin, deadline: Date, completion: @escaping (BearyExportPageResult) -> Void) {
        fetchScopePage(scope: scope, pin: pin, before: nil, beforeId: nil, accumulated: [], depth: 0, deadline: deadline, completion: completion)
    }

    func fetchScopePage(scope: BearyAPI.Scope, pin: BearyExportPin, before: Int?, beforeId: String?, accumulated: [Entry], depth: Int, deadline: Date, completion: @escaping (BearyExportPageResult) -> Void) {
        // 总预算到点停分页：已拉到的篇保留、按截断回包，本地
        // 主文件照常出，不为服务器附加无限翻页等网络。
        if BearyExportServerBudget.remaining(until: deadline) <= 0 {
            completion((entries: accumulated, complete: false, reason: "export_timeout"))
            return
        }
        if depth >= 20 {
            completion((entries: accumulated, complete: false, reason: "已达 20 页上限"))
            return
        }
        if BearyAPI.shared.authEpoch != pin.epoch {
            completion((entries: accumulated, complete: false, reason: "账号已切换"))
            return
        }
        // 第四轮审计 #42：半个游标不发请求——before 与 before_id 须同时
        // 为空（首屏）或同时齐全（续屏）；缺一即按截断回包，不发请求。
        if (before == nil) != (beforeId == nil || beforeId?.isEmpty == true) {
            completion((entries: accumulated, complete: false, reason: "游标不完整"))
            return
        }
        BearyAPI.shared.fetchEntriesWithToken(pin.token, scope: scope, limit: 50, before: before, beforeId: beforeId,
                                             timeout: BearyExportServerBudget.requestTimeout(until: deadline)) { [weak self] result in
            guard let self = self else {
                completion((entries: accumulated, complete: false, reason: "第 \(depth + 1) 页失败"))
                return
            }
            if BearyAPI.shared.authEpoch != pin.epoch {
                completion((entries: accumulated, complete: false, reason: "账号已切换"))
                return
            }
            switch result {
            case .success(let list):
                // 第 7 项（审计三轮）：entries 键缺失 ≠ 空页——服务端回包结构异常，
                // 视同本页失败（reason="第 X 页失败"），调用方 fail-closed 整单
                // 不出文件；不得以 `?? []` 视为空页出“完整”备份。
                guard let entries = list.entries else {
                    completion((entries: accumulated, complete: false, reason: "第 \(depth + 1) 页失败"))
                    return
                }
                let all = accumulated + entries
                // 第四轮审计 #42：短页判完整的前提是本次请求游标完整
                // （首屏无游标、续屏双游标齐全，见入口守卫）。
                if entries.count < 50 {
                    completion((entries: all, complete: true, reason: nil))
                    return
                }
                // 第 7 项（审计三轮）：满 50 条且末条缺 createdAt 时无游标可续翻，
                // 视同本页失败、整单 fail-closed；与日记腿／回收站腿
                // （BearyEntrySync.fetchDiaryPage／fetchTrashPage）“游标缺失中止且不写盘”同口径，
                // 不得当完整页收尾出文件。
                guard let last = entries.last, let lastCreated = last.createdAt else {
                    completion((entries: all, complete: false, reason: "第 \(depth + 1) 页失败"))
                    return
                }
                // 第四轮审计 #42：续翻游标须双字段齐全——末条缺 id 即不续翻，
                // 按截断处理，不发半个游标（缺 before_id 的请求会丢同毫秒余项）。
                guard let lastId = last.id, !lastId.isEmpty else {
                    completion((entries: all, complete: false, reason: "游标不完整"))
                    return
                }
                // 第四轮审计 #42：游标须向前推进——末条与本次请求游标相同
                // （或比游标更新）即未推进，停链按截断处理，不拿同一页反复请求。
                if let before = before, let beforeId = beforeId, lastCreated > before || (lastCreated == before && lastId == beforeId) {
                    completion((entries: all, complete: false, reason: "游标未推进"))
                    return
                }
                self.fetchScopePage(scope: scope, pin: pin, before: lastCreated, beforeId: lastId, accumulated: all, depth: depth + 1, deadline: deadline, completion: completion)
            case .failure:
                completion((entries: accumulated, complete: false, reason: "第 \(depth + 1) 页失败"))
            }
        }
    }

    func exportProfileDict(user: MeUser) -> [String: Any] {
        var dict: [String: Any] = [:]
        if let value = user.id { dict["id"] = value }
        if let value = user.email { dict["email"] = value }
        if let value = user.displayName { dict["display_name"] = value }
        if let value = user.handle { dict["handle"] = value }
        if let avatar = user.avatar {
            // 网页口径：data: 头像只留 [avatar] 标记，不把 base64 体积带进导出文件。
            dict["avatar"] = avatar.hasPrefix("data:") ? "[avatar]" : avatar
        }
        if let value = user.coverVer { dict["cover_ver"] = value }
        if let value = user.createdAt { dict["created_at"] = value }
        if let value = user.plus { dict["plus"] = value }
        if let value = user.plusUntil { dict["plus_until"] = value }
        if let value = user.plusFree { dict["plus_free"] = value }
        return dict
    }

    func exportSessionDict(session: BearyAccountSession) -> [String: Any] {
        var dict: [String: Any] = [:]
        if let value = session.sessionIdValue { dict["id"] = value }
        if let value = session.isCurrent { dict["is_current"] = value }
        if let value = session.createdAt { dict["created_at"] = value }
        if let value = session.expiresAt { dict["expires_at"] = value }
        if let value = session.expired { dict["expired"] = value }
        if let value = session.ua { dict["ua"] = value }
        if let value = session.device { dict["device"] = value }
        if let value = session.ip { dict["ip"] = value }
        if let value = session.region { dict["region"] = value }
        if let value = session.lastActive { dict["last_active"] = value }
        return dict
    }

    func exportEntryDict(entry: Entry, isPrivate: Bool, accountId: Int?) -> [String: Any] {
        Self.ordinaryEntryFields(entry: entry, isPrivate: isPrivate, accountId: accountId, readStores: true)
    }

    static func ordinaryEntryFields(entry: Entry, isPrivate: Bool, accountId: Int?, readStores: Bool) -> [String: Any] {
        var dict: [String: Any] = [:]
        if let value = entry.id { dict["id"] = value }
        if let value = entry.authorId { dict["author_id"] = value }
        if let value = entry.authorName { dict["author_name"] = value }
        if let avatar = entry.authorAvatar {
            dict["author_avatar"] = avatar.hasPrefix("data:") ? "[avatar]" : avatar
        }
        if let value = entry.content { dict["content"] = value }
        if let value = entry.title { dict["title"] = value }
        if let images = entry.images {
            // 明文 key 与 URL 并存（条1）：导回按 key 恢复引用，
            // 旧文件只有 URL 时导入从末段取 key 兼容。
            dict["image_keys"] = images
            dict["images"] = images.map { key in
                BearyImageURLs.imageURL(key: key, thumb: false)?.absoluteString
                    ?? (BearyImageURLs.base + "/beary/api/images/" + (key.urlPathEscaped))
            }
        }
        if let imgDims = entry.imgDims, !imgDims.isEmpty {
            dict["img_dims"] = imgDims
        }
        if let liveVideos = entry.liveVideos, !liveVideos.isEmpty {
            // 实况：静图 key → 视频 key 的配对须原样保留，两边都按 images 同款拼完整 URL。
            dict["live_videos"] = liveVideos.map { stillKey, videoKey in
                return [
                    "image": BearyImageURLs.imageURL(key: stillKey, thumb: false)?.absoluteString
                        ?? (BearyImageURLs.base + "/beary/api/images/" + (stillKey.urlPathEscaped)),
                    "video": BearyImageURLs.imageURL(key: videoKey, thumb: false)?.absoluteString
                        ?? (BearyImageURLs.base + "/beary/api/images/" + (videoKey.urlPathEscaped)),
                ] as [String: Any]
            }
        }
        if let videoKey = entry.videoKey, !videoKey.isEmpty {
            // 视频日记：key 与可下载链接、封面、时长一并导出（原样字节
            // 在 Markdown 导出 zip 里，JSON 只带定位信息不带字节）。
            var video: [String: Any] = ["key": videoKey]
            if let value = entry.videoUrl { video["url"] = value }
            if let posterKey = entry.videoPosterKey, !posterKey.isEmpty {
                video["poster_key"] = posterKey
                if let posterURL = BearyImageURLs.imageURL(key: posterKey, thumb: false) {
                    video["poster_url"] = posterURL.absoluteString
                }
            }
            if let value = entry.videoPosterUrl { video["poster_url"] = value }
            if let value = entry.videoDuration { video["duration"] = value }
            dict["video"] = video
        }
        if let tags = entry.tags, !tags.isEmpty { dict["tags"] = tags }
        if readStores, let entryId = entry.id, !entryId.isEmpty {
            // 文件附件只存本地：JSON 带文件名／大小／类型元数据，
            // 原样字节在 Markdown 导出 zip 的 attachments/ 里。
            let attachments = BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: accountId)
            if !attachments.isEmpty {
                dict["attachments"] = attachments.map { item -> [String: Any] in
                    var attachment: [String: Any] = ["file_name": item.fileName, "size": item.size]
                    if let mime = item.mimeType { attachment["mime_type"] = mime }
                    return attachment
                }
            }
        }
        if let value = entry.weather { dict["weather"] = value }
        if let value = entry.temperatureC { dict["temperature_c"] = value }
        if let value = entry.locationName { dict["location_name"] = value }
        if let value = entry.locationDistrict { dict["location_district"] = value }
        if let value = entry.locationLatitude { dict["location_latitude"] = value }
        if let value = entry.locationLongitude { dict["location_longitude"] = value }
        if let value = entry.locationCountry { dict["location_country"] = value }
        if let value = entry.locationRegion { dict["location_region"] = value }
        if let value = entry.locationCity { dict["location_city"] = value }
        if let value = entry.locationStreet { dict["location_street"] = value }
        if let value = entry.visibility { dict["visibility"] = value }
        if let value = entry.tzName { dict["tz_name"] = value }
        if let value = entry.archived { dict["archived"] = value == 1 }
        if let value = BearyAccountText.isoString(ms: entry.archivedAt) { dict["archived_at"] = value }
        if let value = entry.faceLocked { dict["face_locked"] = value == 1 }
        if let value = BearyAccountText.isoString(ms: entry.faceLockedAt) { dict["face_locked_at"] = value }
        if let value = entry.deviceOnly { dict["device_only"] = value }
        if let value = entry.localOrigin { dict["local_origin"] = value }
        if let value = entry.transcriptText, !value.isEmpty { dict["transcript_text"] = value }
        // 专家审查19：语音元数据进 JSON 导出（音频字节在 Markdown zip），往返不丢关联信息。
        if let value = entry.voiceKey, !value.isEmpty { dict["voice_key"] = value }
        if let value = entry.voiceDuration { dict["voice_duration"] = value }
        if let value = entry.voiceFileExtension, !value.isEmpty { dict["voice_file_extension"] = value }
        if let value = entry.pinned { dict["pinned"] = value == 1 }
        if let value = BearyAccountText.isoString(ms: entry.pinnedAt) { dict["pinned_at"] = value }
        if let value = entry.quoteId { dict["quote_id"] = value }
        if let quote = entry.quote {
            var quoteDict: [String: Any] = [:]
            if let value = quote.id { quoteDict["id"] = value }
            if let value = quote.content { quoteDict["content"] = value }
            if let images = quote.images {
                quoteDict["image_keys"] = images
                quoteDict["images"] = images.map { key in
                    BearyImageURLs.imageURL(key: key, thumb: false)?.absoluteString
                        ?? (BearyImageURLs.base + "/beary/api/images/" + (key.urlPathEscaped))
                }
            }
            if let value = BearyAccountText.isoString(ms: quote.createdAt) { quoteDict["created_at"] = value }
            if let value = quote.isPublic { quoteDict["is_public"] = value }
            if let value = quote.gone { quoteDict["gone"] = value }
            if let value = quote.locked { quoteDict["locked"] = value }
            if let value = quote.authorId { quoteDict["author_id"] = value }
            if let value = quote.authorName { quoteDict["author_name"] = value }
            if let value = quote.authorHandle { quoteDict["author_handle"] = value }
            if let value = quote.visibility { quoteDict["visibility"] = value }
            if let value = quote.tzName { quoteDict["tz_name"] = value }
            dict["quote"] = quoteDict
        }
        if let value = BearyAccountText.isoString(ms: entry.updatedAt) { dict["updated_at"] = value }
        if let value = BearyAccountText.isoString(ms: entry.publishedAt) { dict["published_at"] = value }
        if let value = BearyAccountText.isoString(ms: entry.createdAt) { dict["created_at"] = value }
        if let value = BearyAccountText.isoString(ms: entry.publishAt) { dict["publish_at"] = value }
        if let value = BearyAccountText.isoString(ms: entry.editDeadline) { dict["edit_deadline"] = value }
        if let value = entry.isPublic { dict["is_public"] = value }
        if let emotes = entry.emotes {
            dict["emotes"] = emotes.map { item -> [String: Any] in
                var emoteDict: [String: Any] = [:]
                if let value = item.emote { emoteDict["emote"] = value }
                if let value = item.count { emoteDict["count"] = value }
                if let value = item.mine { emoteDict["mine"] = value }
                return emoteDict
            }
        }
        // 这一天的歌随篇走（暗格篇不进分享包，防线再查一次）：
        // 元数据进 JSON，导入认回补缺，不盖已有、不复活已删。
        if readStores, !entry.isArchived, let entryId = entry.id,
           let song = BearyPublishedSongStore.read(entryID: entryId)?.song {
            var songDict: [String: Any] = [
                "id": song.id, "title": song.title, "artist": song.artist,
            ]
            if let value = song.artworkURL { songDict["artwork_url"] = value }
            if let value = song.previewURL { songDict["preview_url"] = value }
            if let value = song.appleMusicURL {
                songDict["apple_music_url"] = value
            }
            dict["song"] = songDict
        }
        dict["is_private"] = isPrivate
        return dict
    }
}

/// Authentication permits starting an export. It never widens the content scope.
struct BearyOrdinaryExportScope {
    let accountId: Int
    let current: () -> Bool
    private let publication: Int
    private let sequence: Int

    init?(includeDrafts: Bool = false) {
        let session = SessionManager.shared
        guard let owner = session.handoffLocalOwner() else { return nil }
        let generation = session.currentSessionGeneration
        let auth = session.currentAuthEpoch
        let purge = BearyEntrySync.shared.purgeGeneration(forAccountId: owner)
        let epoch = BearyCloudKitCheckpointStore.currentClearEpoch
        guard let ticket = BearyLocalClearDurableState.captureLocalMutation(),
              let fence = BearyPeoplePublicationFence.shared.current() else { return nil }
        let writes = BearyTrashSyncStore.currentWriteSequence()
        let draftURL = includeDrafts ? BearyDraftStore.fileURL(for: owner, createDirectory: false) : nil
        let stamp = draftURL.flatMap { BearyEditorPreparedFile.stamp($0) }
        guard !includeDrafts || stamp != nil else { return nil }
        accountId = owner
        publication = fence
        sequence = writes
        current = {
            (!Thread.isMainThread || session.handoffLocalOwner() == owner)
                && session.currentSessionGeneration == generation && session.currentAuthEpoch == auth
                && BearyEntrySync.shared.purgeGeneration(forAccountId: owner) == purge
                && BearyCloudKitCheckpointStore.currentClearEpoch == epoch
                && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                && BearyTrashSyncStore.currentWriteSequence() == writes
                && BearyPeoplePublicationFence.shared.current() == fence
                && draftURL.flatMap { BearyEditorPreparedFile.stamp($0) } == stamp
        }
        guard current() else { return nil }
    }

    // Restore already holds its original account / clear / session admission.
    // Capture a fresh complete local projection AFTER the diary is installed;
    // do not use display-normalized rows or the pre-restore allowlist.
    static func forConflictRestore(accountId: Int, admitted: @escaping () -> Bool) -> Self? {
        guard admitted(), let publication = BearyPeoplePublicationFence.shared.current() else { return nil }
        let sequence = BearyTrashSyncStore.currentWriteSequence()
        let current = {
            admitted() && BearyPeoplePublicationFence.shared.current() == publication
                && BearyTrashSyncStore.currentWriteSequence() == sequence
        }
        guard current() else { return nil }
        return Self(accountId: accountId, publication: publication, sequence: sequence, current: current)
    }

    private init(accountId: Int, publication: Int, sequence: Int, current: @escaping () -> Bool) {
        self.accountId = accountId; self.publication = publication
        self.sequence = sequence; self.current = current
    }

    static func canonical(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func verifiedCopy(_ source: URL, hash: String, directory: URL) -> URL? {
        guard canonical(hash),
              let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false else { return nil }
        let dest = directory.appendingPathComponent(UUID().uuidString)
        return BearyBackupPackage.stageExportMedia(
            source: source, destination: dest, expectedHash: hash) ? dest : nil
    }

    static func stem(_ id: String) -> String {
        BearyDraftStore.PhysicalExportInventory.stem(id)
    }

    struct Projection {
        let entries: [Entry]
        let trash: [TrashItem]
        let reserved: Set<String>
        let unverifiedRemote: Bool
        let presentIDs: Set<String>
    }

    func projection(server: [Entry]? = nil, includeTrash: Bool = false) -> Projection? {
        guard current(),
              let rows = BearyEntrySyncStore.strictPeopleProjectionEntries(
                accountId: accountId, expectedPublication: publication),
              let deleted = BearyTrashSyncStore.strictVoiceTrashItems(
                accountId: accountId, expectedSequence: sequence, expectedPublication: publication),
              let marks = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId),
              current() else { return nil }
        // The raw primary is not by itself a complete local-bucket proof.
        guard BearyDiaryBookStore.ordinaryExportLocalProofAllows(
            primary: rows, complete: BearyEntrySyncStore.strictOrdinaryExportOwners(accountId: accountId, isCurrent: current),
            isCurrent: current), current() else { return nil }
        let result = Self.project(verifiedLocalRows: rows, verifiedLocalTrash: deleted,
                                  marks: marks, accountId: accountId, server: server, includeTrash: includeTrash)
        let checked = Set(result.entries.compactMap(\.id) + result.trash.map(\.id))
        guard current(), BearyEntrySyncStore.strictBackupVoiceOwners(
            accountId: accountId, matching: checked) != nil, current() else { return nil }
        return result
    }

    // Production callers can supply local rows only through the strict scope
    // above. A server page never inherits that local ownership proof.
    private static func project(verifiedLocalRows rows: [Entry], verifiedLocalTrash deleted: [TrashItem],
                                marks: [String: BearyTombstoneStore.Kind],
                        accountId: Int, server: [Entry]?, includeTrash: Bool) -> Projection {
        let local = Set(rows.compactMap(\.id) + deleted.map(\.id))
        // Local wins ties. Never substitute old local text for a newer or
        // unverifiable remote revision. Surface omitted overlaps as partial.
        let localRows = Dictionary(grouping: rows, by: { $0.id ?? "" })
        let incoming = Dictionary(grouping: server ?? [], by: { $0.id ?? "" })
        var blocked = Set<String>()
        for (id, group) in incoming where local.contains(id) {
            guard let candidates = localRows[id], candidates.count == 1,
                  let here = candidates.first, group.count == 1, let there = group.first,
                  BearyDiaryBookStore.ordinaryExportServerAllows(there, accountId: accountId),
                  let remoteRevision = there.updatedAt, let localRevision = here.updatedAt,
                  remoteRevision > 0, remoteRevision <= localRevision
            else { blocked.insert(id); continue }
        }
        let unresolvedOverlap = !blocked.isEmpty
        let remote = (server ?? []).filter { !local.contains($0.id ?? "") }
        let names = rows.compactMap(\.id) + deleted.map(\.id) + remote.compactMap(\.id)
        let counts = Dictionary(grouping: names, by: Self.stem)
        func unique(_ id: String) -> Bool { counts[Self.stem(id)]?.count == 1 }
        let confirmed = remote.filter {
            BearyDiaryBookStore.ordinaryExportServerAllows($0, accountId: accountId)
                && marks[$0.id ?? ""] == nil
        }
        let live = (rows + confirmed).filter {
            guard BearyDiaryBookStore.ordinaryExportAllows($0),
                  let id = $0.id, unique(id), !blocked.contains(id) else { return false }
            return marks[id] != .delete && marks[id] != .purge
        }
        let allowed = Set(live.compactMap(\.id))
        func clean(_ entry: Entry) -> Entry {
            var result = entry
            result.quote = nil
            if !allowed.contains(entry.quoteId ?? "") { result.quoteId = nil }
            return result
        }
        let trash: [TrashItem] = includeTrash ? deleted.compactMap { item in
            guard item.isContentVisible, !item.isDeviceOnly, !item.isSample, unique(item.id),
                  marks[item.id] != .purge, marks[item.id] != .restore,
                  let row = item.entrySnapshot, row.id == item.id, BearyDiaryBookStore.ordinaryExportAllows(row) else { return nil }
            var result = item
            result.entrySnapshot = clean(row)
            result.content = row.content
            result.title = row.title
            result.imageKeys = row.images
            return result
        } : []
        return Projection(entries: live.map(clean).sorted {
            ($0.createdAt ?? 0, $0.id ?? "") > ($1.createdAt ?? 0, $1.id ?? "")
        }, trash: trash, reserved: Set(counts.keys).union(marks.keys.map(Self.stem)),
           unverifiedRemote: unresolvedOverlap || remote.contains { !allowed.contains($0.id ?? "") }, presentIDs: local)
    }
}

#if DEBUG
// Run from an app-hosted test. No session, account store, downloader or share UI.
extension BearyOrdinaryExportScope {
    private init(syntheticOwner: Int, isCurrent: @escaping () -> Bool = { true }) {
        accountId = syntheticOwner
        publication = -1
        sequence = -1
        current = isCurrent
    }

    static func syntheticLease(_ current: @escaping () -> Bool) -> Self {
        Self(syntheticOwner: 42, isCurrent: current)
    }

    @MainActor static func runSyntheticExportCanary() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let shared = Data("shared-photo-bytes".utf8)
        let hash = BearyCrypto.sha256Hex(shared)
        let secret = Data("hidden-photo-bytes".utf8)
        let hiddenHash = BearyCrypto.sha256Hex(secret)
        let source = dir.appendingPathComponent("source")
        try secret.write(to: source)
        precondition(verifiedCopy(source, hash: hash, directory: dir) == nil)
        try shared.write(to: source)
        var row = try JSONDecoder().decode(Entry.self, from: Data("{}".utf8))
        row.id = "visible"
        row.authorId = 42
        row.content = "ordinary-body"
        row.images = [hash]
        row.faceLocked = 0
        row.archived = 0
        row.updatedAt = 1735689600000
        row.createdAt = row.updatedAt
        row.localOrigin = true
        var locked = row
        locked.id = "hidden-lock"
        locked.faceLocked = 1
        locked.images = [hash, hiddenHash]
        locked.content = "hidden-body"
        let excludedTitle = "hidden-title"
        locked.title = excludedTitle
        locked.tags = ["hidden-tag"]
        var vault = locked
        vault.id = "hidden-vault"
        vault.faceLocked = 0
        vault.archived = 1
        var unknown = row
        unknown.id = "hidden-owner"
        unknown.authorId = nil
        var device = row
        device.id = "hidden-local"
        device.deviceOnly = true
        func selection(_ server: [Entry]) -> Projection {
            project(verifiedLocalRows: [row, locked, vault, device], verifiedLocalTrash: [], marks: [:],
                    accountId: 42, server: server + [unknown], includeTrash: false)
        }
        var newer = row
        newer.updatedAt = 1735689600001
        precondition(selection([newer]).unverifiedRemote && selection([newer]).entries.isEmpty)
        newer.updatedAt = row.updatedAt
        newer.faceLocked = 1
        precondition(selection([newer]).entries.isEmpty)
        let entries = selection([row]).entries
        precondition(entries.compactMap(\.id) == ["visible"])
        var cloud = row
        cloud.authorId = nil
        var former = cloud
        former.id = "former"
        former.authorId = 77
        var guest = cloud
        guest.id = "guest"
        guest.authorId = -1
        var trashRow = cloud
        trashRow.id = "trashed"
        let trash = TrashItem(id: "trashed", content: trashRow.content, createdAt: trashRow.createdAt,
                              publishAt: nil, deletedAt: 1735689600001, daysLeft: nil, entrySnapshot: trashRow)
        var foreign = former
        foreign.id = "foreign"
        let ownership = project(verifiedLocalRows: [cloud, former, guest, locked, vault, device],
                                verifiedLocalTrash: [trash], marks: ["trashed": .delete],
                                accountId: 42, server: [unknown, foreign], includeTrash: true)
        precondition(Set(ownership.entries.compactMap(\.id)) == Set(["visible", "former", "guest"]))
        precondition(ownership.trash.map(\.id) == ["trashed"] && ownership.unverifiedRemote)
        let localEntries = project(verifiedLocalRows: [cloud], verifiedLocalTrash: [], marks: [:],
                                   accountId: 42, server: [], includeTrash: false).entries
        precondition(localEntries.count == 1 && localEntries.first?.authorId == nil)
        let json = try JSONSerialization.data(withJSONObject: localEntries.map {
            BearySettingsViewController.ordinaryEntryFields(entry: $0, isPrivate: false, accountId: 42, readStores: false)
        })
        let md = Data(localEntries.map {
            BearyMarkdownExport.syntheticDocument($0, photos: [hash: "shared.jpg"])
        }.joined().utf8)
        precondition(md.range(of: Data("shared.jpg".utf8)) != nil)
        let archive = try BearyBackup.syntheticArchive(
            scope: Self(syntheticOwner: 42), entries: localEntries, directory: dir, photo: source)
        precondition(archive.range(of: shared) != nil)
        for data in [json, md, archive] {
            precondition(data.range(of: Data("ordinary-body".utf8)) != nil)
            precondition(data.range(of: Data("hidden-".utf8)) == nil)
            precondition(data.range(of: Data(hiddenHash.utf8)) == nil)
        }
    }
}
#endif
