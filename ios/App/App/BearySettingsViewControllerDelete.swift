import UIKit

// O-2 拆分：注销账户（自 BearySettingsViewController.swift 纯搬移，零行为变化）
// 2026-12-15 单桶定版：注销只删服务器账号、本地日记不动，清本机
// 日记走「数据与同步 → 清除本机数据」（本文件下半段）。

/// 清除本机数据的防重入标记（extension 不能加存储属性，文件级静态）。
private enum BearyClearLocalDataState {
    static var isRunning = false
}

extension BearySettingsViewController {

    // MARK: - 注销账户（2026-12-20 Li 定：首 sheet 带导出入口，继续后
    // 先再验证、再二次确认，取代 2026-12-09 一次确认；单桶后只删服务器）

    /// 流程照同文件清除本机数据同款：确认（可先导出）→ 再验证
    /// （生物识别或设备密码；都没设时回落邮箱验证码，2026-12-20 D19）
    /// → 二次确认 → 注销。老会话服务端仍会要求邮箱验证码（生物识别
    /// 只在本地、服务端无从核验），被拦下时自动转验证码步。
    /// 导出行复用账号折叠组同一入口 exportButtonTapped（自带验证与
    /// 防重入），折叠组内原行保留不动。
    @objc func deleteButtonTapped() {
        guard !isDeleting else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("account.delete_confirm_title", comment: ""), message: NSLocalizedString("account.delete_confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.export_account_data.title", comment: ""), style: .default, handler: { [weak self] in
                self?.exportButtonTapped()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("account.delete.continue_action", comment: ""), style: .destructive, handler: { [weak self] in
                self?.verifyThenConfirmDeleteAccount()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    private func verifyThenConfirmDeleteAccount() {
        guard !isDeleting else { return }
        // 无生物识别也无设备密码：evaluate 必失败，跳过本地验证直接二次
        // 确认；服务端拦下老会话时转邮箱验证码（见 confirmDeleteAccount）。
        // 不能在此先发码：无真实邮箱的账号重新登录后靠新鲜会话放行，
        // 先发码会把这类账号永远拦在发码步（Ember 复核指出）。
        guard BearyAppLockSettings.canEvaluateDeviceOwnerAuth else {
            confirmAgainDeleteAccount(code: nil)
            return
        }
        let reason = String(format: NSLocalizedString("account.delete.verify_reason", comment: ""), BearyAppLockSettings.biometryName)
        BearyAppLockSettings.evaluate(reason: reason) { [weak self] success in
            guard let self = self else { return }
            guard success else {
                self.showToast(message: NSLocalizedString("account.delete.verify_failed", comment: ""))
                return
            }
            self.confirmAgainDeleteAccount(code: nil)
        }
    }

    private func confirmAgainDeleteAccount(code: String?) {
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("account.delete.confirm_again_title", comment: ""), message: NSLocalizedString("account.delete_confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("account.delete.confirm_delete", comment: ""), style: .destructive, handler: { [weak self] in
                self?.confirmDeleteAccount(code: code)
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    /// 邮箱验证码再验证：给本人邮箱发注销验证码（purpose=delete，服务端
    /// 核登录态与邮箱一致才用注销文案），输入型 sheet 收 6 位码后回调。
    /// 无真实邮箱的账号（如 Apple 未给邮箱）发不了码，提示重新登录后注销
    /// （新会话 10 分钟内服务端直接放行）。发码失败只提示、不回调。
    private func sendDeleteCodeThenPrompt(onCode: @escaping (String) -> Void) {
        guard let email = SessionManager.shared.currentUser?.email, !email.isEmpty, !email.lowercased().hasSuffix(".local") else {
            showToast(message: NSLocalizedString("account.delete.relogin_required", comment: ""))
            return
        }
        BearyAPI.shared.sendCode(email: email, purpose: "delete") { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success:
                    self.promptDeleteCode(email: email, onCode: onCode)
                case .failure(.cancelled):
                    return
                case .failure(.server(let message, _)):
                    self.showToast(message: message)
                case .failure:
                    self.showToast(message: NSLocalizedString("login.email.send_code_failed", comment: ""))
                }
            }
        }
    }

    private func promptDeleteCode(email: String, onCode: @escaping (String) -> Void) {
        BearyInputSheet.show(from: self,
                             title: NSLocalizedString("account.delete.code_title", comment: ""),
                             message: String(format: NSLocalizedString("account.delete.code_message", comment: ""), email),
                             placeholder: NSLocalizedString("login.email.code_placeholder", comment: ""),
                             initialText: nil,
                             keyboardType: .numberPad,
                             emptyTextMessage: NSLocalizedString("login.email.empty_code", comment: "")) { [weak self] text in
            let code = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard code.count == 6, code.allSatisfy({ $0.isNumber }) else {
                self?.showToast(message: NSLocalizedString("login.email.code_placeholder", comment: ""))
                self?.promptDeleteCode(email: email, onCode: onCode)
                return
            }
            onCode(code)
        }
    }

    func confirmDeleteAccount(code: String? = nil) {
        isDeleting = true
        setDeleteBusy(true)
        // 第八轮审计 01：注销成功回调验证发起时身份——只拦切换入口不够，
        // 1.2 秒提示窗口内仍可能切号；onAccountDeleted 清的是当时当前账号，
        // 失配时放弃清理、只复位。代次只在登录/切号/退出/401 清态时推进，
        // 同一登录态内日常 /me 成功不推进，不会误判。
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestEpoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.requestAccountDelete(code: code) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success:
                    // 回包前已切号：A 的注销服务端已生效，但本地不再是 A 的
                    // 会话——不排清理定时器，只复位。
                    guard SessionManager.shared.currentUser?.id == requestAccountId,
                          BearyAPI.shared.authEpoch == requestEpoch else {
                        self.isDeleting = false
                        self.setDeleteBusy(false)
                        return
                    }
                    // 单桶定版（2026-12-15）：注销只删服务器账号，本地
                    // 日记不动——不再落待清理标记、不再清本机数据。
                    // onAccountDeleted 仍在 1.2 秒后走（清 cookie/退出/
                    // 关页）；容器侧若仍调清本地，须同步改掉（本文件外）。
                    // 网页口径：提示后 1.2 秒回首页；原生等价为提示后走 onAccountDeleted（容器清态并关闭本页）。
                    // 审计 P2：1.2 秒窗口内 isDeleting 保持 true，直至 onAccountDeleted 执行后才复位，
                    // 防止窗口内重复点注销。
                    self.showToast(message: NSLocalizedString("settings.account_delete.submitted", comment: ""))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                        guard let self = self else { return }
                        // 1.2 秒窗口内又切了号：同上，放弃清理，只复位。
                        guard SessionManager.shared.currentUser?.id == requestAccountId,
                              BearyAPI.shared.authEpoch == requestEpoch else {
                            self.isDeleting = false
                            self.setDeleteBusy(false)
                            return
                        }
                        self.onAccountDeleted?()
                        self.isDeleting = false
                        // 忙碌态与 isDeleting 同窗口复位（1.2 秒内仍防重入）。
                        self.setDeleteBusy(false)
                    }
                case .failure(let error):
                    self.isDeleting = false
                    self.setDeleteBusy(false)
                    if case .unauthorized = error {
                        self.onRequireLogin?()
                        return
                    }
                    if case .cancelled = error { return }
                    if case .server(let serverCode, _) = error, serverCode == "admin_cannot_delete" {
                        self.showToast(message: NSLocalizedString("account.delete.admin_cannot_delete", comment: ""))
                        return
                    }
                    // 再验证（2026-12-20 D19）：老会话被服务端拦下，转邮箱
                    // 验证码步（已二次确认过，输码后直接注销、不再确认）；
                    // 码错重输（不重发）、过期重发、锁定只提示。
                    if case .server(let serverCode, _) = error, serverCode == "reauth_required" {
                        self.sendDeleteCodeThenPrompt { [weak self] code in
                            self?.confirmDeleteAccount(code: code)
                        }
                        return
                    }
                    if case .server(let serverCode, _) = error, serverCode == "wrong" {
                        self.showToast(message: NSLocalizedString("account.delete.code_wrong", comment: ""))
                        if let email = SessionManager.shared.currentUser?.email {
                            self.promptDeleteCode(email: email) { [weak self] code in
                                self?.confirmDeleteAccount(code: code)
                            }
                        }
                        return
                    }
                    if case .server(let serverCode, _) = error, serverCode == "expired" {
                        self.showToast(message: NSLocalizedString("account.delete.code_expired", comment: ""))
                        self.sendDeleteCodeThenPrompt { [weak self] code in
                            self?.confirmDeleteAccount(code: code)
                        }
                        return
                    }
                    if case .server(let serverCode, _) = error, serverCode == "locked" {
                        self.showToast(message: NSLocalizedString("account.delete.code_locked", comment: ""))
                        return
                    }
                    self.showToast(message: NSLocalizedString("settings.account_delete.failed", comment: ""))
                }
            }
        }
    }

    // MARK: - 清除本机数据（2026-12-15 单桶定版）

    /// 入口在「数据与同步」卡末行，游客也可见。流程：确认清单 →
    /// Face ID（App 锁同款 evaluate，生物识别或设备密码）→ 二次
    /// 确认 → 后台按文件名前缀扫 Application Support 删除。
    /// 账号、会员与设置不在清除范围；同步云端那份也不在这次清除里。
    @objc func clearLocalDataButtonTapped() {
        guard !BearyClearLocalDataState.isRunning else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.clear_local_data.confirm_title", comment: ""), message: NSLocalizedString("settings.clear_local_data.message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.clear_local_data.continue_action", comment: ""), style: .destructive, handler: { [weak self] in
                self?.verifyThenConfirmClearLocalData()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    private func verifyThenConfirmClearLocalData() {
        let reason = String(format: NSLocalizedString("settings.clear_local_data.verify_reason", comment: ""), BearyAppLockSettings.biometryName)
        BearyAppLockSettings.evaluate(reason: reason) { [weak self] success in
            guard let self = self else { return }
            guard success else {
                self.showToast(message: NSLocalizedString("settings.clear_local_data.verify_failed", comment: ""))
                return
            }
            BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.clear_local_data.confirm_again_title", comment: ""), message: NSLocalizedString("settings.clear_local_data.confirm_message", comment: ""), actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("common.clear", comment: ""), style: .destructive, handler: { [weak self] in
                    self?.performClearLocalData()
                }),
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
            ])
        }
    }

    private func performClearLocalData() {
        guard !BearyClearLocalDataState.isRunning else { return }
        BearyClearLocalDataState.isRunning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let failures = Self.clearSingleBucketLocalData()
            DispatchQueue.main.async { [weak self] in
                BearyClearLocalDataState.isRunning = false
                guard let self = self else { return }
                // 清后刷新走现有广播：时间线/合集靠同步完成广播静默
                // 重拉本地（diaryFailed=false 才刷新），收藏与头像
                // 资产各走自己的变更广播；小组件快照立即重算，
                // 不留旧摘录。设置页同步状态行与存储用量当场刷新。
                NotificationCenter.default.post(name: .bearySyncDidComplete, object: nil, userInfo: ["accountId": SessionManager.localAccountId, "diaryFailed": false])
                NotificationCenter.default.post(name: BearyBookmarkSyncStore.bookmarksChangedName, object: nil)
                NotificationCenter.default.post(name: BearyProfileAssetsStore.changedName, object: nil)
                BearyWidgetSnapshotWriter.refresh()
                // 本地通知待发送/已送达含日记归属信息（entryId/日期），
                // 清后显式撤掉再按空库重算，不等下次重算差分。
                BearyLocalNotifications.shared.purgeAllAfterClearLocalData()
                self.refreshSyncStatusRow()
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let measured = BearyStorageMeter.measure()
                    DispatchQueue.main.async {
                        self?.storageDetailLabel?.text = BearyStorageMeter.formatted(bytes: measured.appTotal)
                    }
                }
                self.showToast(message: NSLocalizedString(failures == 0 ? "settings.clear_local_data.done" : "settings.clear_local_data.failed", comment: ""))
            }
        }
    }

    /// 单桶（-1）全部日记数据/附属/缓存/30 天旧桶备份：扫
    /// Application Support 顶层、按文件名前缀删（目录整删）。
    /// 返回删失败的条目数（0 为全清）。UserDefaults 只清日记相关
    /// 键，账号/会员/设置键不动。共享媒体目录（icloud-media，
    /// 内容寻址）一并清：日记已全清后媒体无引用，同步可重下。
    /// D22 指纹门「清空本地再拉」复用同一清除口径（SceneDelegate
    /// 调用），故不 private；清除范围与设置页入口完全一致。
    static func clearSingleBucketLocalData() -> Int {
        var failures = 0
        let filePrefixes = [
            "beary_entry_sync_-1",
            "beary_trash_sync_-1",
            "beary_sync_conflict_snapshots_-1",
            "beary_draft_v3_-1",
            "beary_draft_images_-1",
            "beary_diary_books_-1.json",
            "beary_diary_book_covers_-1",
            "beary_voice_-1",
            "beary_draft_attachments_-1",
            "beary_entry_attachments_-1",
            "beary_diary_templates_-1.json",
            "beary_edit_checkpoint_-1_",
            "beary_own_media_-1",
            "beary_mine_search_-1",
            "beary_snapshot_cache_-1_",
            "beary_single_bucket_legacy_backup_",
            // 缓存类（正文副本/索引边车，单桶后同为 -1 桶）。
            "beary_geocode_cache_-1",
            "beary_calendar_snapshot_-1",
            "beary_profile_stats_cache_-1",
            "beary_profile_photos_cache_-1",
            "beary_detail_cache_-1",
            "beary_search_cache_-1",
            "beary_profile_cache_-1",
            "icloud-media",
        ]
        if let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
           let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) {
            for name in names where filePrefixes.contains(where: { name.hasPrefix($0) }) {
                do {
                    try FileManager.default.removeItem(at: base.appendingPathComponent(name))
                } catch {
                    failures += 1
                }
            }
        } else {
            failures += 1
        }
        let defaults = UserDefaults.standard
        for key in [
            "beary.v2.bookmarks.-1",
            "beary.v2.bookmarks.removed.-1",
            "beary.v2.profileAssets.-1",
            "beary.lastUsedBookId.-1",
        ] {
            defaults.removeObject(forKey: key)
        }
        // 用户文字残留键（第三轮审计第 15 项）：评论草稿按篇存明文、
        // MCP 去重记录含日记衍生标识（删后外部重试同指令可能重执行，
        // 清除本机即接受此代价）、最近搜索含 legacy/guest/旧账号桶、
        // 留话含旧账号桶与 .bak。MCP key 元数据是账号资产的本地
        // 缓存，账号不在清除范围，注销时才失效，不在此清。
        for key in Array(defaults.dictionaryRepresentation().keys)
        where key.hasPrefix("beary.commentDraft.")
            || key.hasPrefix("beary.mcp.executed.")
            || key.hasPrefix("bearyRecentSearches")
            || key.hasPrefix("beary.pastSelf.v1.") {
            defaults.removeObject(forKey: key)
        }
        // 附属 store 损坏隔离副本与 last-good（评论/收藏/迁移
        // 映射）：明确清本机数据时一并清，防清完又被自愈复活；
        // 文件型隔离副本在 beary_diary_books_-1.json／
        // beary_diary_templates_-1.json 前缀内、附件隔离文件
        // 在 beary_entry_attachments_-1 目录内，上面已整删。
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("beary.v2.profileAssets.-1.")
            || key.hasPrefix("beary.v2.bookmarks.-1.")
            || key.hasPrefix("beary.v2.bookmarks.removed.-1.")
            || key.hasPrefix("beary.v2.profileAssets.migratedComments.")
            || key.hasPrefix("beary.v2.profileAssets.commentMigratedEntries.") {
            defaults.removeObject(forKey: key)
        }
        return failures
    }
}
