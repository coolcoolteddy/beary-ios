import UIKit

// O-2 拆分：注销账户（自 BearySettingsViewController.swift 纯搬移，零行为变化）
// 2026-12-15 单桶定版：注销只删服务器账号、本地日记不动，清本机
// 日记走「数据与同步 → 清除本机数据」（本文件下半段）。

/// 清除本机数据的防重入标记（extension 不能加存储属性，文件级静态）。
private enum BearyClearLocalDataState {
    static var isRunning = false
    static var requestGeneration: UInt64 = 0
    static var davClear:DAVExplicitClear?
}

/// 只绑定一次 UI 清除选择及会话，不能用作存储写入票据。
/// 既往未完成标记不是授权，是否明确提示该状态必须由确认入口传入。
struct BearyLocalClearIntent {
    fileprivate let generation: UInt64
    fileprivate let authEpoch: Int
    fileprivate let davClear = DAVExplicitClear.capture()
    let requiresFreshConfirmation: Bool
}

// Bound at the first sheet. A new login, including the same account, must
// start over rather than inheriting a confirmation or a verification code.
private struct BearyLegacyDeletionIntent {
    let account: Int
    let epoch: Int
    let generation: Int

    @MainActor init?() {
        guard let id = SessionManager.shared.currentUser?.id, id > 0 else { return nil }
        account = id
        epoch = BearyAPI.shared.authEpoch
        generation = SessionManager.shared.currentSessionGeneration
    }

    @MainActor var isCurrent: Bool {
        SessionManager.shared.currentUser?.id == account &&
            BearyAPI.shared.authEpoch == epoch &&
            SessionManager.shared.currentSessionGeneration == generation
    }
}

extension BearySettingsViewController {
    private func acceptsDeletion(_ intent: BearyLegacyDeletionIntent) -> Bool {
        intent.isCurrent && viewIfLoaded?.window != nil && !isBeingDismissed
    }

    // MARK: - 注销账户（2026-12-20 Li 定：首 sheet 带导出入口，继续后
    // 先再验证、再二次确认，取代 2026-12-09 一次确认；单桶后只删服务器）

    /// 流程照同文件清除本机数据同款：确认（可先备份）→ 再验证
    /// （生物识别或设备密码；都没设时回落邮箱验证码，2026-12-20 D19）
    /// → 二次确认 → 注销。老会话服务端仍会要求邮箱验证码（生物识别
    /// 只在本地、服务端无从核验），被拦下时自动转验证码步。
    /// 注销前给真备份（可恢复，D25），不给分享格式。
    @objc func deleteButtonTapped() {
        guard !isDeleting, let intent = BearyLegacyDeletionIntent(), acceptsDeletion(intent) else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("account.delete_confirm_title", comment: ""), message: NSLocalizedString("account.delete_confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.backup.title", comment: ""), style: .default, handler: { [weak self] in
                guard let self, self.acceptsDeletion(intent) else { return }
                self.backupButtonTapped()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("account.delete.continue_action", comment: ""), style: .destructive, handler: { [weak self] in
                self?.verifyThenConfirmDeleteAccount(intent)
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    private func verifyThenConfirmDeleteAccount(_ intent: BearyLegacyDeletionIntent) {
        guard !isDeleting, acceptsDeletion(intent) else { return }
        // 无生物识别也无设备密码：evaluate 必失败，跳过本地验证直接二次
        // 确认；服务端拦下老会话时转邮箱验证码（见 confirmDeleteAccount）。
        // 不能在此先发码：无真实邮箱的账号重新登录后靠新鲜会话放行，
        // 先发码会把这类账号永远拦在发码步（Ember 复核指出）。
        guard BearyAppLockSettings.canEvaluateDeviceOwnerAuth else {
            confirmAgainDeleteAccount(intent, code: nil)
            return
        }
        let reason = String(format: NSLocalizedString("account.delete.verify_reason", comment: ""), BearyAppLockSettings.biometryName)
        BearyAppLockSettings.evaluate(reason: reason) { [weak self] success in
            guard let self, self.acceptsDeletion(intent) else { return }
            guard success else {
                self.showToast(message: NSLocalizedString("account.delete.verify_failed", comment: ""))
                return
            }
            self.confirmAgainDeleteAccount(intent, code: nil)
        }
    }

    private func confirmAgainDeleteAccount(_ intent: BearyLegacyDeletionIntent, code: String?) {
        guard !isDeleting, acceptsDeletion(intent) else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("account.delete.confirm_again_title", comment: ""), message: NSLocalizedString("account.delete_confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("account.delete.confirm_delete", comment: ""), style: .destructive, handler: { [weak self] in
                self?.confirmDeleteAccount(intent, code: code)
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    /// 邮箱验证码再验证：给本人邮箱发注销验证码（purpose=delete，服务端
    /// 核登录态与邮箱一致才用注销文案），输入型 sheet 收 6 位码后回调。
    /// 无真实邮箱的账号（如 Apple 未给邮箱）发不了码，提示重新登录后注销
    /// （新会话 10 分钟内服务端直接放行）。发码失败只提示、不回调。
    private func sendDeleteCodeThenPrompt(_ intent: BearyLegacyDeletionIntent, onCode: @escaping (String) -> Void) {
        guard acceptsDeletion(intent) else { return }
        guard let email = SessionManager.shared.currentUser?.email, !email.isEmpty, !email.lowercased().hasSuffix(".local") else {
            showToast(message: NSLocalizedString("account.delete.relogin_required", comment: ""))
            return
        }
        BearyAPI.shared.sendCode(email: email, purpose: "delete") { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.acceptsDeletion(intent) else { return }
                switch result {
                case .success:
                    self.promptDeleteCode(intent, email: email, onCode: onCode)
                case .failure(.cancelled):
                    return
                case .failure(.server(let message, _)):
                    self.showToast(message: message.nonBlank ?? NSLocalizedString("login.email.send_code_failed", comment: ""))
                case .failure:
                    self.showToast(message: NSLocalizedString("login.email.send_code_failed", comment: ""))
                }
            }
        }
    }

    private func promptDeleteCode(_ intent: BearyLegacyDeletionIntent, email: String, onCode: @escaping (String) -> Void) {
        guard acceptsDeletion(intent) else { return }
        BearyInputSheet.show(from: self,
                             title: NSLocalizedString("account.delete.code_title", comment: ""),
                             message: String(format: NSLocalizedString("account.delete.code_message", comment: ""), email),
                             placeholder: NSLocalizedString("login.email.code_placeholder", comment: ""),
                             initialText: nil,
                             keyboardType: .numberPad,
                             textContentType: .oneTimeCode,
                             emptyTextMessage: NSLocalizedString("login.email.empty_code", comment: "")) { [weak self] text in
            guard self?.acceptsDeletion(intent) == true else { return }
            let code = text.trimmed
            guard code.count == 6, code.allSatisfy({ $0.isNumber }) else {
                self?.showToast(message: NSLocalizedString("login.email.code_placeholder", comment: ""))
                self?.promptDeleteCode(intent, email: email, onCode: onCode)
                return
            }
            onCode(code)
        }
    }

    private func confirmDeleteAccount(_ intent: BearyLegacyDeletionIntent, code: String?) {
        // This UI is available only for a live legacy account. Never submit
        // without the corresponding completion path or during another request.
        guard !isDeleting, acceptsDeletion(intent), let finishDeletion = onAccountDeleted else { return }
        SceneDelegate.ageCoordinator?.retire()
        isDeleting = true
        setDeleteBusy(true)
        BearyAPI.shared.requestAccountDelete(code: code) { [weak self] result in
            DispatchQueue.main.async {
                defer {
                    self?.isDeleting = false
                    self?.setDeleteBusy(false)
                }
                guard intent.isCurrent else { return }
                switch result {
                case .success(let response):
                    guard response.ok == true else {
                        self?.showToast(message: NSLocalizedString("settings.account_delete.failed", comment: ""))
                        return
                    }
                    // Never put a UI timer or a weak settings presenter in
                    // front of the existing same-session completion handler.
                    finishDeletion()
                case .failure(let error):
                    guard let self, self.acceptsDeletion(intent) else { return }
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
                        self.sendDeleteCodeThenPrompt(intent) { [weak self] code in
                            self?.confirmDeleteAccount(intent, code: code)
                        }
                        return
                    }
                    if case .server(let serverCode, _) = error, serverCode == "wrong" {
                        self.showToast(message: NSLocalizedString("account.delete.code_wrong", comment: ""))
                        if let email = SessionManager.shared.currentUser?.email {
                            self.promptDeleteCode(intent, email: email) { [weak self] code in
                                self?.confirmDeleteAccount(intent, code: code)
                            }
                        }
                        return
                    }
                    if case .server(let serverCode, _) = error, serverCode == "expired" {
                        self.showToast(message: NSLocalizedString("account.delete.code_expired", comment: ""))
                        self.sendDeleteCodeThenPrompt(intent) { [weak self] code in
                            self?.confirmDeleteAccount(intent, code: code)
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

    // MARK: - 清除本机数据（2026-12-15 单桶定版；入口 2026-12-23
    // 并入同步页「删除数据」三选弹窗，本文件只留共享清除实现）

    /// 历史布尔无法辨别失败后新写的同路径日记。启动时绝不重扫活动库，
    /// 保留未完成标记供同步设置页显示；不伪造成功、不启动清除或发布清除广播。
    static var hasUnresolvedLocalClear: Bool {
        BearyLocalClearDurableState.hasUnresolved
    }

    static func prepareLocalClearIntent() -> BearyLocalClearIntent? {
        guard !BearyClearLocalDataState.isRunning else { return nil }
        SceneDelegate.ageCoordinator?.retire()
        BearyClearLocalDataState.requestGeneration += 1
        return BearyLocalClearIntent(generation: BearyClearLocalDataState.requestGeneration,
                                     authEpoch: SessionManager.shared.currentAuthEpoch,
                                     requiresFreshConfirmation: hasUnresolvedLocalClear)
    }

    static func isCurrentLocalClearOwner(_ intent: BearyLocalClearIntent) -> Bool {
        intent.authEpoch == SessionManager.shared.currentAuthEpoch
    }

    static func isCurrentLocalClearIntent(_ intent: BearyLocalClearIntent) -> Bool {
        !BearyClearLocalDataState.isRunning
            && intent.generation == BearyClearLocalDataState.requestGeneration
            && isCurrentLocalClearOwner(intent)
            && intent.requiresFreshConfirmation == hasUnresolvedLocalClear
    }

    static func cancelLocalClearIntent(_ intent: BearyLocalClearIntent) {
        guard isCurrentLocalClearIntent(intent) else { return }
        SceneDelegate.ageCoordinator?.retire()
        BearyClearLocalDataState.requestGeneration += 1
    }

    static func resumeClearLocalDataIfNeeded() {
        guard hasUnresolvedLocalClear else { return }
        BearyLog.debug(tag: "BearyLocalClear", message: "unfinished clear requires a new explicit confirmation")
    }

    /// 清后刷新走现有广播：专用刷新撤掉过期内存快照；只有实际全清
    /// 才用 diaryFailed=false 声明同步完成，失败保留未完成提示。
    /// 收藏与头像资产各走自己的变更
    /// 广播；小组件快照立即重算，不留旧摘录。本地通知待发送/已
    /// 送达含日记归属信息（entryId/日期），清后显式撤掉再按空库
    /// 重算，不等下次重算差分。设置页当场刷新由调用方另做。
    static func broadcastAfterClearLocalData(failures: Int) {
        // 专用清除广播先行：各页清内存缓存（时间线表/日缓存/月历、
        // 回顾语料、抽屉篇数）并立即重拉空态，不等重启。借同步
        // 广播带单桶号 -1 会被登录态按真号守卫丢弃，且清后读盘
        // 为空与读盘失败同为 nil、同步刷新路会保留现表，故不能
        // 只靠下一行。共享条目加载器的内存快照同批失效。
        BearySharedEntryLoader.shared.invalidateAll()
        BearyBroadcast.post(name: .bearyLocalDataDidClear, object: nil)
        BearyBroadcast.post(name: .bearySyncDidComplete, object: nil, userInfo: ["accountId": SessionManager.localAccountId, "diaryFailed": failures != 0])
        BearyBroadcast.post(name: BearyBookmarkSyncStore.bookmarksChangedName, object: nil)
        BearyBroadcast.post(name: BearyProfileAssetsStore.changedName, object: nil)
        BearyWidgetSnapshotWriter.refresh()
        BearyLocalNotifications.shared.purgeAllAfterClearLocalData()
    }

    /// Local preview admission reads the actual existing running state;
    /// a crash-recovery marker left after failure is not an active clear.
    static var isLocalDataClearRunning: Bool { BearyClearLocalDataState.isRunning }

    /// 共享清除入口（同步页删除数据弹窗「仅删本机／都删」调用）：
    /// 防重入＋持久标记＋后台清＋清后广播，失败数回调给调用方
    /// 出结果提示与重试。已在清时回调 1（当失败，调用方给重试）。
    static func performClearLocalDataShared(intent: BearyLocalClearIntent,
                                           acknowledgedUnresolved: Bool,
                                           completion: @escaping (Int) -> Void) {
        // This is the single main-thread clear intent boundary. Broadcast
        // observers must complete their synchronous retirement before sweep.
        if !Thread.isMainThread {
            DispatchQueue.main.async {
                performClearLocalDataShared(intent: intent,
                                            acknowledgedUnresolved: acknowledgedUnresolved,
                                            completion: completion)
            }
            return
        }
        guard isCurrentLocalClearIntent(intent),
              !intent.requiresFreshConfirmation || acknowledgedUnresolved else {
            completion(1)
            return
        }
        // 同一请求只消费一次；原选择/认证回包不能被下一笔清除复用。
        BearyClearLocalDataState.requestGeneration += 1
        BearyClearLocalDataState.davClear = intent.davClear
        BearyClearLocalDataState.isRunning = true
        BearyLocalClearDurableState.markUnresolved()
        BearyBroadcast.post(name: BearyLocalClearDurableState.didBeginNotification)
        // Withdrawal begins at the real durable intent, before the worker
        // has removed any files; a failed clear must never re-index remnants.
        BearySpotlightIndex.refreshIfNeeded()
        DispatchQueue.global(qos: .userInitiated).async {
            BearyLocalClearDurableState.drainAdmittedLocalMutations()
            let failures = clearSingleBucketLocalData()
            DispatchQueue.main.async {
                BearyClearLocalDataState.davClear = nil
                BearyClearLocalDataState.isRunning = false
                // 清净才删持久标记；失败保留明确未完成状态，不再用此布尔重扫新数据。
                if failures == 0 {
                    BearyLocalClearDurableState.markCompleted()
                } else {
                    BearyLocalClearDurableState.markFailed()
                }
                broadcastAfterClearLocalData(failures: failures)
                completion(failures)
            }
        }
    }

    /// 单桶（-1）全部日记数据/附属/缓存/30 天旧桶备份：扫
    /// Application Support 顶层、按文件名前缀删（目录整删）。
    /// 返回删失败的条目数（0 为全清）。UserDefaults 只清日记相关
    /// 键，账号/会员/设置键不动。共享媒体目录（icloud-media，
    /// 内容寻址）一并清：日记已全清后媒体无引用，同步可重下。
    /// 所有入口经 performClearLocalDataShared 单一防重入/失败标记，清除范围不变。
    private static func clearSingleBucketLocalData() -> Int {
        guard let claim = BearyClearLocalDataState.davClear else { return 1 }
        return claim.perform { clearAuthorizedLocalBucket() }
    }

    private static func clearAuthorizedLocalBucket() -> Int {
        guard BearyLocalClearDurableState.explicitClearDrained,
              let intentURL = BearyPaths.restoreIntent,
              let prior = BearyEditorPreparedFile.stamp(intentURL) else { return 1 }
        // Retire existing book editors before touching book files; a new
        // editor receipt may not enter until this actual clear returns.
        BearyDiaryBookStore.beginEditorClear()
        defer { BearyDiaryBookStore.endEditorClear() }
        // This existing clear path writes/removes primary and trash roots
        // directly. Only revoke exposure here, do not change clear scope.
        BearyPeoplePublicationFence.shared.begin()
        defer { BearyPeoplePublicationFence.shared.end() }
        var failures = 0
        // iCloud 检查点镜像含日记记录副本、token 文件与之配对，
        // 文件名不在下面前缀表里（icloud-engine-*）：显式走
        // store 的 clear()，先递增 clearEpoch 挡下在途提交写回、
        // 再删两文件，只加前缀行挡不住在途写。
        if !BearyCloudKitCheckpointStore.clear() {
            failures += 1
        }
        // The original confirmation now explicitly includes local avatar
        // and comment image copies. Only explicit file/cache failures return through the original retry.
        let profileMediaFailures = BearyProfileAssetsStore.clearExplicitProfileMedia {
            BearyImageLoader.shared.clearExplicitProfileImageCache()
        }
        guard profileMediaFailures == 0 else { return failures + profileMediaFailures }
        // 人物档案（beary.people.v1）与人脸组文件同样不在前缀
        // 表／键表里：走人物 store 自己的清除入口（递增代次挡
        // 在途扫描写回＋删组文件＋清档案键＋撤生日提醒）。
        if !SproutLocal.clear() { failures += 1 }
        if !BearyPeopleStore.clearAllLocalData() {
            failures += 1
        }
        // 草稿库/草稿独有文件由现有草稿 store 写锁负责，不在通用前缀扫中
        // 绕过其版本、缓存与损坏诊断失效。
        failures += BearyRecordingRecovery.clearLegacy(in: BearyPaths.temporary)
        failures += BearyDraftStore.clearExplicitLocalBucketDraftFiles()
        failures += BearyLivePhotoLoader.clearInputsForLocalDataClear()
        let filePrefixes = [
            "beary_entry_sync_-1",
            "beary_trash_sync_-1",
            "beary_sync_conflict_snapshots_-1",
            "beary_diary_books_-1.json",
            "beary_diary_book_covers_-1",
            "beary_voice_-1",
            "beary_entry_attachments_-1",
            "beary_diary_templates_-1.json",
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
        if let base = BearyPaths.appSupport,
           let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) {
            for name in names where name != intentURL.lastPathComponent && filePrefixes.contains(where: { name.hasPrefix($0) }) {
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
        if !BearyLocalDisplayName.clearAccountNames() { failures += 1 }
        if !BearyBookmarkSyncStore.clearLocalBookmarkTables() { failures += 1 }
        // Songs attached to entries and drafts are diary data. Recent
        // catalog selections are intentionally outside this clear scope.
        if !BearyPublishedSongStore.clearDiarySongs() { failures += 1 }
        if !BearyDraftSongStore.clearDiarySongs() { failures += 1 }
        if !BearyDiaryBackupMarkers.clearLocalData() { failures += 1 }
        for key in [
            "beary.v2.profileAssets.-1",
            "beary.lastUsedBookId.-1",
        ] {
            defaults.removeObject(forKey: key)
        }
        // 用户文字残留键（第三轮审计第 15 项）：评论草稿按篇存明文、
        // MCP 全部持久账本含日记衍生标识（去重记录删后外部重试
        // 同指令可能重执行，清除本机即接受此代价；死信/落盘失败
        // 账本不清会让清后拉回的同 id 篇被 ACK 跳过永远落不回。
        // 前缀遍历 BearyMCPPersistentKeys 登记处，新增账本自动
        // 跟上）、最近搜索含 legacy/guest/旧账号桶、
        // 已删功能的存量键含旧账号桶、.bak 与墓碑台账。MCP key
        // 元数据是账号资产的本地
        // 缓存，账号不在清除范围，注销时才失效，不在此清。
        for key in Array(defaults.dictionaryRepresentation().keys)
        where key.hasPrefix("beary.commentDraft.")
            || key.hasPrefix("beary.commentInputReceipt.revision.")
            || BearyMCPPersistentKeys.allPrefixes.contains(where: { key.hasPrefix($0) })
            || key.hasPrefix("bearyRecentSearches")
            || key.hasPrefix("beary.pastSelf.") {
            defaults.removeObject(forKey: key)
        }
        // 附属 store 损坏隔离副本与 last-good（评论/收藏/迁移
        // 映射）：明确清本机数据时一并清，防清完又被自愈复活；
        // 文件型隔离副本在 beary_diary_books_-1.json／
        // beary_diary_templates_-1.json 前缀内、附件隔离文件
        // 在 beary_entry_attachments_-1 目录内，上面已整删。
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("beary.v2.profileAssets.-1.")
            || key.hasPrefix("beary.v2.profileAssets.migratedComments.")
            || key.hasPrefix("beary.v2.profileAssets.commentMigratedEntries.") {
            defaults.removeObject(forKey: key)
        }
        // Last destructive step, still under the existing clear claim.
        guard failures == 0 else { return failures }
        guard BearyLocalClearDurableState.explicitClearDrained,
              BearyRestoreJournal.retireAfterClear(intentURL, prior: prior, failures: failures, remove: {
                  Darwin.unlink(intentURL.path) == 0
              })
        else { return 1 }
        return 0
    }
}
