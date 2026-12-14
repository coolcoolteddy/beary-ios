import UIKit

// O-2 拆分：保存（handle＋profile 两步＋乐观更新）（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

extension BearyEditProfileViewController {

    // MARK: - 保存（网页 edSaveAll 顺序：先 handle、后 profile）

    @objc func saveButtonTapped() {
        // 第八轮审计 06：压缩在途时也不接保存点按——保存快照在点按时
        // 一次性定格待存标记，压缩未完成时点保存会把新图静默丢出本次
        // 保存；保存钮在压缩期间已禁用（见 updateSaveButtonState），
        // 这里是同一口径的兜底。
        guard !isSaving, !isCompressingImage else { return }
        let nameValue = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let handleValue = (handleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !nameValue.isEmpty && nameValue.utf16.count > 30 {
            presentSimpleAlert(message: NSLocalizedString("editprofile.name_too_long", comment: ""))
            return
        }
        if !nameValue.isEmpty && nameValue.rangeOfCharacter(from: .alphanumerics) == nil {
            presentSimpleAlert(message: NSLocalizedString("editprofile.name_no_text", comment: ""))
            return
        }
        let signatureValue = (signatureField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if signatureValue.utf16.count > 60 {
            presentSimpleAlert(message: NSLocalizedString("editprofile.signature_too_long", comment: ""))
            return
        }
        if handleValue != effectiveHandle {
            if !isValidHandle(handleValue) {
                presentSimpleAlert(message: NSLocalizedString("editprofile.handle_invalid", comment: ""))
                return
            }
        }
        // 本地化批3支12：文字／用户名／签名离线不再直接 toast 丢弃——
        // 先写 pending（queued）＋乐观本地快照，联网自动提交（见
        // BearyPendingProfileEdit.resumeIfNeeded）；handle 联网冲突时
        // 回滚快照并提示。只改头像仍是纯本地保存，无网照常存。
        // 身份未确认（非游客又无账号 id）分不了桶时才回旧口径 toast，
        // 不把记录塞进游客桶冒充。
        let needsServer = handleValue != effectiveHandle
            || nameValue != (committedDisplayName ?? "")
            || signatureHasChange
        let bucketId = BearyPendingProfileEdit.bucketId(isGuest: isGuestProfile, accountId: currentAccountId)
        let queueOffline = needsServer && BearyConnectivity.isOffline
        if queueOffline && bucketId == nil {
            BearyToast.show(in: view, message: NSLocalizedString("offline.toast.no_network", comment: ""))
            return
        }
        // 三件套第 2 项：点按时一次性定格完整提交快照（名字、签名、头像
        // 全在此时取值），后续两步只读快照；校验用的也是同一批点按时读到的值。
        let snapshot = SaveSnapshot(
            displayName: nameValue,
            handle: handleValue,
            handleChanged: handleValue != effectiveHandle,
            nameChanged: nameValue != (committedDisplayName ?? ""),
            avatarData: avatarChanged ? pendingAvatarData : nil,
            avatarChanged: avatarChanged,
            signatureValue: signatureValue,
            signatureChanged: signatureHasChange)
        // 头像先落本地（字节落持久目录校验后建哈希记录），再走文字
        // 两步：乐观关页后个人页读本地记录即显新头像；文字步失败回滚
        // 只回滚文字，头像已本地存好不跟着回滚。落盘失败即停在原地
        // 提示，不关页、不丢待存图。
        if snapshot.avatarChanged {
            guard let avatarData = snapshot.avatarData,
                  let hash = BearyProfileAssetsStore.storeAssetData(avatarData) else {
                presentSimpleAlert(message: NSLocalizedString("editprofile.avatar_save_failed", comment: ""))
                return
            }
            BearyProfileAssetsStore.setAvatar(hash: hash, accountId: BearyAvatarLocal.accountId)
            BearyEntrySync.shared.kickProfileAssetsForCurrentUser()
        }
        savingSnapshot = snapshot
        // 已有 queued 记录且本次文字与排队意图一致（进页填回后直接点
        // 保存）：pending 原样保留等联网提交，不走空 body 成功路径把
        // 记录清掉；在线则立即触发自动提交。
        if !needsServer, let bucketId = bucketId,
           let queuedRecord = BearyPendingProfileEdit.load(accountId: bucketId),
           queuedRecord.queued == true,
           queuedRecord.displayName == nameValue,
           queuedRecord.handle == handleValue,
           !queuedRecord.signatureChanged || queuedRecord.signature == signatureValue {
            applyOptimisticProfile(snapshot: snapshot)
            optimisticSaveRetainer = nil
            optimisticDismissed = false
            savingSnapshot = nil
            if BearyConnectivity.isOffline {
                BearyToast.show(in: optimisticToastContainer ?? view,
                                message: NSLocalizedString("offline.toast.queued", comment: ""))
            } else {
                BearyPendingProfileEdit.resumeIfNeeded()
            }
            return
        }
        // pending 先写（在途／离线同路）：只记文字（不记图片 dataURL），
        // 仅文字有改动时记；保存成功才清。离线记 queued=true，联网
        // 自动提交；在线记 queued=false，被杀／中途断网时进页恢复或
        // 转 queued（见 finishSavingWithError）。游客 -1 桶与登录分开。
        if snapshot.nameChanged || snapshot.handleChanged || snapshot.signatureChanged,
           let bucketId = bucketId {
            BearyPendingProfileEdit.record(BearyPendingProfileEdit.Record(
                displayName: nameValue,
                handle: handleValue,
                signature: signatureValue,
                nameChanged: snapshot.nameChanged,
                handleChanged: snapshot.handleChanged,
                signatureChanged: snapshot.signatureChanged,
                baseDisplayName: committedDisplayName ?? "",
                baseHandle: effectiveHandle,
                baseSignature: initialSignature ?? "",
                accountId: bucketId,
                atMs: Int(Date().timeIntervalSince1970 * 1000),
                queued: queueOffline,
                handleSubmitted: submittedHandle == handleValue && snapshot.handleChanged ? true : nil))
        }
        if queueOffline {
            // 离线：乐观本地快照即时生效并关页，pending 已落盘等联网
            // 自动提交；不发请求、不回滚，toast 明示已排队。
            applyOptimisticProfile(snapshot: snapshot)
            optimisticSaveRetainer = nil
            optimisticDismissed = false
            savingSnapshot = nil
            BearyToast.show(in: optimisticToastContainer ?? view,
                            message: NSLocalizedString("offline.toast.queued", comment: ""))
            return
        }
        isSaving = true
        updateSaveButtonState()
        handleRetryUsed = false
        profileRetryUsed = false
        // 乐观保存：先把新值写进 currentUser 快照并调 onSaved，个人页立刻变新；
        // 旧值已留进 optimisticBackup，失败写回（见 finishSavingWithError）。
        applyOptimisticProfile(snapshot: snapshot)
        if snapshot.handleChanged {
            requestHandleChange(handleValue: handleValue, snapshot: snapshot)
        } else {
            saveProfile(snapshot: snapshot)
        }
    }

    /// 乐观写点：先把新值写进 SessionManager.currentUser 快照并调 onSaved。
    /// onSaved 的容器接线会关掉本页并刷新个人页与信息流，故先记好失败 toast
    /// 的底层落点、再自持本页到保存落定（关页后请求闭包只持 weak self，
    /// 不自持则失败回滚跑不到）。
    func applyOptimisticProfile(snapshot: SaveSnapshot) {
        let user = SessionManager.shared.currentUser
        optimisticBackup = OptimisticProfileBackup(
            displayName: user?.displayName ?? initialDisplayName ?? "",
            handle: effectiveHandle)
        optimisticToastContainer = presentingViewController?.view
        optimisticSaveRetainer = self
        // 头像已落本地记录，currentUser.avatar 不再写 dataURL；
        // 显示侧读本地哈希（BearyAvatarLocal）。
        SessionManager.shared.applyEditedProfile(
            displayName: snapshot.displayName,
            handle: snapshot.handle,
            avatarDataURL: nil)
        optimisticDismissed = onSaved != nil
        onSaved?()
    }

    /// 乐观回滚：把点按前留下的旧值写回 currentUser 快照（顶栏/信息流不再
    /// 顶着没落库的新值）。旧头像为 nil 时 applyEditedProfile 无法清回（只在
    /// 非 nil 时覆盖）：个人页本身按服务端资料渲染、显示仍正确，顶栏/信息流
    /// 里的头像待下次 /me 回包收敛，属瞬时残留。
    func restoreOptimisticProfile() {
        guard let backup = optimisticBackup else { return }
        optimisticBackup = nil
        SessionManager.shared.applyEditedProfile(
            displayName: backup.displayName,
            handle: backup.handle,
            avatarDataURL: nil)
    }

    /// 5xx/超时才后台重试一次；4xx/401/解析失败立刻回滚，不重试。
    func isRetryableSaveError(err: APIError) -> Bool {
        switch err {
        case .network:
            return true
        case .http(let status, _):
            return status >= 500
        case .server(_, let status):
            return (status ?? 0) >= 500
        default:
            return false
        }
    }

    /// 第一步改名（POST /api/account/handle）：抽出来供 5xx/超时重试复用。
    /// 同 handle 重发安全（服务端已是该 handle 时直接回 ok）。
    func requestHandleChange(handleValue: String, snapshot: SaveSnapshot) {
        BearyAPI.shared.request("/api/account/handle", method: "POST", jsonBody: ["handle": handleValue]) { [weak self] (result: Result<BearyHandleUpdateResponse, APIError>) in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                switch result {
                case .success:
                    // G3：handle 成功后立即记下已提交 handle；第二步资料失败时
                    // 重试以它为准，跳过已成功的 handle 步，不再重发同一 handle。
                    strongSelf.submittedHandle = handleValue
                    // pending 同步记 handle 已提交：资料步断网转 queued
                    // 后续传跳过 handle 步，不重发已成功的改名。
                    if let bucketId = BearyPendingProfileEdit.bucketId(
                        isGuest: strongSelf.isGuestProfile, accountId: strongSelf.currentAccountId),
                       var pending = BearyPendingProfileEdit.load(accountId: bucketId) {
                        pending.handleSubmitted = true
                        BearyPendingProfileEdit.record(pending)
                    }
                    strongSelf.saveProfile(snapshot: snapshot)
                case .failure(let err):
                    if strongSelf.isRetryableSaveError(err: err), !strongSelf.handleRetryUsed {
                        strongSelf.handleRetryUsed = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                            guard let strongSelf = self, strongSelf.isSaving else { return }
                            strongSelf.requestHandleChange(handleValue: handleValue, snapshot: snapshot)
                        }
                    } else {
                        strongSelf.finishSavingWithError(message: strongSelf.handleErrorMessage(err: err), err: err)
                    }
                }
            }
        }
    }

    /// M14 改（1-8）：保存进行态标题恒为“保存”，只加左侧圈转指示；
    /// 旧“保存中…”4 字在 44 宽钮内会被裁字，故不再改标题，另加禁用。
    /// 三件套第 2 项冻结：保存期间除保存钮外，名字 / 签名 / 用户名输入框
    /// 与头像换图入口一并禁用（旧口径只禁保存钮，弱网等待中继续
    /// 编辑会与快照脱节）；关闭钮不禁用，点按走统一退出判断（保存中弹提示，
    /// 见 requestExit），不静默无反应。
    func updateSaveButtonState() {
        // 第八轮审计 06：压缩在途时保存钮也禁用（其余冻结项仍只看 isSaving）。
        saveButton.isEnabled = !isSaving && !isCompressingImage
        saveButton.setTitle(NSLocalizedString("books.save", comment: ""), for: .normal)
        nameField.isEnabled = !isSaving
        signatureField.isEnabled = !isSaving
        handleField.isEnabled = !isSaving
        avatarTapButton.isEnabled = !isSaving
        if isSaving {
            savingSpinner.startSpinning()
        } else {
            savingSpinner.stopSpinning()
        }
    }

    /// 头像已改本地保存，不再随 PUT 上传，行内进度条恒隐藏
    /// （视图保留，布局不动）。
    func showUploadProgress(for snapshot: SaveSnapshot) {
        uploadProgressValue = 0
        avatarUploadProgressView.setProgress(0, animated: false)
        avatarUploadProgressView.isHidden = true
    }

    /// F9：上传字节进度回调（URLSession delegate 线程，非主线程）——
    /// 回主线程、只在保存进行中更新；封顶 0.95，成功／失败回包才撤条。
    func updateUploadProgress(sent: Int64, expected: Int64) {
        guard expected > 0, sent >= 0 else { return }
        let value = min(Float(sent) / Float(expected), 0.95)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isSaving, value > self.uploadProgressValue else { return }
            self.uploadProgressValue = value
            self.avatarUploadProgressView.setProgress(value, animated: true)
        }
    }

    /// F9：成功／失败回包即撤行内进度条（两处 finish 共用；保存未发 PUT 时
    /// 条本就隐藏，此处是空操作）。
    func hideUploadProgress() {
        uploadProgressValue = 0
        avatarUploadProgressView.isHidden = true
        avatarUploadProgressView.setProgress(0, animated: false)
    }

    /// 第二步资料保存：只读点按时定格的快照，不读输入框、不读待存标记。
    func saveProfile(snapshot: SaveSnapshot) {
        var body: [String: Any] = [:]
        if snapshot.nameChanged {
            body["display_name"] = snapshot.displayName
        }
        // 头像不再 PUT（本地哈希记录＋通用同步腿）；display_name／
        // signature 保存路不变。
        // 批 D 签名：与名字/头像同走 PUT /api/account/profile，字段名
        // signature，清空发 null（与原个人页弹框口径一致）；只在有改动时发，
        // 未改动不发，避免无意义写。服务端已存 signature（2026-10-31 批）：
        // PUT 写 users.signature、回包前回读当前行原样 echo；回包未原样带回
        // 时走 finishSavingSuccess 的诚实分支（不写已提交态、只给中性提示），
        // 不本地谎报已改。
        if snapshot.signatureChanged {
            if snapshot.signatureValue.isEmpty {
                body["signature"] = NSNull()
            } else {
                body["signature"] = snapshot.signatureValue
            }
        }
        if body.isEmpty {
            finishSavingSuccess()
            return
        }
        // F9：头像随 PUT 一起发——发前亮对应行内进度条（保存逻辑与
        // 失败态不动，回包仍走 finishSavingSuccess／finishSavingWithError）。
        showUploadProgress(for: snapshot)
        requestProfileSave(body: body, snapshot: snapshot)
    }

    /// 第二步资料保存的 PUT 请求：抽出来供 5xx/超时重试复用（同 body 重发
    /// 幂等；handle 步已成功时重试不再重发 handle，见 G3）。
    /// 上传字节进度经 uploadProgress 回调驱动行内进度条（发布中心同款接线）。
    func requestProfileSave(body: [String: Any], snapshot: SaveSnapshot) {
        BearyAPI.shared.request("/api/account/profile", method: "PUT", jsonBody: body, uploadProgress: { [weak self] sent, expected in
            self?.updateUploadProgress(sent: sent, expected: expected)
        }) { [weak self] (result: Result<BearyProfileUpdateResponse, APIError>) in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                switch result {
                case .success(let response):
                    strongSelf.finishSavingSuccess(profileResponse: response)
                case .failure(let err):
                    if strongSelf.isRetryableSaveError(err: err), !strongSelf.profileRetryUsed {
                        strongSelf.profileRetryUsed = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                            guard let strongSelf = self, strongSelf.isSaving else { return }
                            strongSelf.requestProfileSave(body: body, snapshot: snapshot)
                        }
                    } else {
                        // 审计-个人页设置：两步保存分裂态提示区分——handle 步已成功、
                        // 资料步失败时明示用户名已保存，重试不再重发 handle（G3 已跳过），
                        // 避免用户误以为两步全失败而重复改名。
                        var message = strongSelf.profileErrorMessage(err: err)
                        if let snapshot = strongSelf.savingSnapshot, snapshot.handleChanged,
                           strongSelf.submittedHandle == snapshot.handle {
                            message += NSLocalizedString("editprofile.handle_saved_suffix", comment: "")
                        }
                        // 失败态持久化（数据同步审阅 #10）：记下 {字段，服务端码，
                        // 提交值}，回到编辑页时在字段旁内联复现原因。
                        if let snapshot = strongSelf.savingSnapshot {
                            strongSelf.persistProfileSaveFailure(err: err, snapshot: snapshot)
                        }
                        strongSelf.finishSavingWithError(message: message, err: err)
                    }
                }
            }
        }
    }

    func finishSavingSuccess() {
        finishSavingSuccess(profileResponse: nil)
    }

    func finishSavingSuccess(profileResponse: BearyProfileUpdateResponse?) {
        // 在途改资料落盘（数据同步审阅 #7）：保存成功即清——签名 echo 未确认
        // 只是复核问题，PUT 本身已落库，不再恢复填回。
        if let bucketId = BearyPendingProfileEdit.bucketId(isGuest: isGuestProfile, accountId: currentAccountId) {
            BearyPendingProfileEdit.clear(accountId: bucketId)
        }
        // 失败态持久化（数据同步审阅 #10）：保存成功即清上次失败记录。
        if let accountId = currentAccountId {
            BearyEditFailureStore.clear(accountId: accountId)
        }
        // 三件套第 3 项：先把已提交快照写进 SessionManager.currentUser
        // 统一快照（名字 / 用户名 / 头像），再走 onSaved 通知容器刷新个人页
        // 与信息流——下次打开编辑资料的初值即新值，不再是旧值。
        // 快照缺失时（理论上到不了：两步入口都先置快照）只做原有成功路径。
        // 审计-个人页设置（签名诚实口径；后端 PUT 回包原样 echo 提交值）：
        // 签名有改动时，只有回包原样带回提交值才算确认落库；未确认时不写
        // 签名已提交态（initialSignature 不动、输入框原样保留），先由
        // verifySignatureAfterSave 后台读一次公开资料核对：核对上即按确认
        // 处理并调 onSaved，核对不上/读失败才提示——不再让用户回个人页确认。
        // 乐观保存已在点按时调过 onSaved（页已关），这里的 onSaved 是成功后
        // 的再次刷新，不再是关页的唯一触发点。
        // 名字 / 头像仍按原口径写已提交态（不在本条审计范围内）。
        if let snapshot = savingSnapshot {
            // 静态性能修复：头像替换落库成功即逐出旧头像的本机缓存（此前只靠
            // 24 小时 TTL 自然过期）。initialAvatarUrl 在本页仍是保存前的值，
            // 故此处取到的即旧头像；新头像是 dataURL 时 avatarURL 为 nil，
            // 与旧 URL 一定不同，不会误删新图；旧头像本身就是 dataURL 时
            // avatarURL 为 nil（dataURL 走直接解码、不走加载器缓存），无可逐出。
            // 头像本地记录已在点保存时落盘，这里只收文字步的尾。
            let signatureConfirmed: Bool
            if snapshot.signatureChanged, let response = profileResponse {
                let expected: String? = snapshot.signatureValue.isEmpty ? nil : snapshot.signatureValue
                signatureConfirmed = response.signatureKeyPresent && response.signature == expected
            } else {
                signatureConfirmed = !snapshot.signatureChanged
            }
            committedDisplayName = snapshot.displayName
            if snapshot.signatureChanged && signatureConfirmed {
                initialSignature = snapshot.signatureValue
                signatureLoaded = true
                signatureEdited = false
                // 签名基线缓存随确认值更新，离线进页按它显示与比对。
                if let bucketId = BearyPendingProfileEdit.bucketId(isGuest: isGuestProfile, accountId: currentAccountId) {
                    BearyProfileSignatureBaseline.save(
                        signature: snapshot.signatureValue.isEmpty ? nil : snapshot.signatureValue,
                        accountId: bucketId)
                }
            }
            avatarChanged = false
            pendingAvatarData = nil
            SessionManager.shared.applyEditedProfile(
                displayName: snapshot.displayName,
                handle: snapshot.handle,
                avatarDataURL: nil)
            savingSnapshot = nil
            isSaving = false
            hideUploadProgress()
            updateSaveButtonState()
            if snapshot.signatureChanged && !signatureConfirmed {
                verifySignatureAfterSave(expected: snapshot.signatureValue.isEmpty ? nil : snapshot.signatureValue)
                return
            }
            optimisticSaveRetainer = nil
            onSaved?()
            return
        }
        savingSnapshot = nil
        isSaving = false
        hideUploadProgress()
        updateSaveButtonState()
        optimisticSaveRetainer = nil
        onSaved?()
    }

    /// 18：PUT 回包未确认签名时，后台读一次公开资料核对，不再让用户回个人页确认。
    /// 核对上（读回值与提交值一致）即按确认处理并调 onSaved；读回值不一致时提示
    /// “签名尚未同步”，读失败或无账号 id 时给中性提示；两种情况输入框都原样保留、
    /// 不调 onSaved，可直接重试。
    func verifySignatureAfterSave(expected: String?) {
        guard let id = fetchedUserId ?? SessionManager.shared.currentUser?.id else {
            BearyToast.show(in: backgroundToastContainer, message: NSLocalizedString("editprofile.signature_sync_unconfirmed", comment: ""))
            optimisticSaveRetainer = nil
            return
        }
        BearyAPI.shared.fetchUserProfile(userIdValue: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.optimisticSaveRetainer = nil
                switch result {
                case .success(let profile):
                    if profile.signature == expected {
                        strongSelf.initialSignature = expected
                        strongSelf.signatureLoaded = true
                        strongSelf.signatureEdited = false
                        if let bucketId = BearyPendingProfileEdit.bucketId(
                            isGuest: strongSelf.isGuestProfile, accountId: strongSelf.currentAccountId) {
                            BearyProfileSignatureBaseline.save(signature: expected, accountId: bucketId)
                        }
                        strongSelf.onSaved?()
                    } else {
                        BearyToast.show(in: strongSelf.backgroundToastContainer, message: NSLocalizedString("editprofile.signature_not_synced", comment: ""))
                    }
                case .failure:
                    BearyToast.show(in: strongSelf.backgroundToastContainer, message: NSLocalizedString("editprofile.signature_sync_unconfirmed", comment: ""))
                }
            }
        }
    }

    func finishSavingWithError(message: String, err: APIError? = nil) {
        // 在线保存中途断网（传输层失败）：pending 转 queued、乐观快照
        // 保留不回滚，联网自动提交；与离线保存同一口径，不再把已改
        // 的名字／用户名／签名打回旧值。
        if let err = err, case .network = err,
           let bucketId = BearyPendingProfileEdit.bucketId(isGuest: isGuestProfile, accountId: currentAccountId),
           var pending = BearyPendingProfileEdit.load(accountId: bucketId) {
            pending.queued = true
            BearyPendingProfileEdit.record(pending)
            savingSnapshot = nil
            isSaving = false
            hideUploadProgress()
            updateSaveButtonState()
            let container = backgroundToastContainer
            optimisticDismissed = false
            optimisticSaveRetainer = nil
            BearyToast.show(in: container, message: NSLocalizedString("offline.toast.queued", comment: ""))
            return
        }
        // 确定性失败：pending 保留供进页填回，但 queued 置 false 不再
        // 自动提交（handle 冲突等裁决后回滚乐观快照，见下）。
        if let bucketId = BearyPendingProfileEdit.bucketId(isGuest: isGuestProfile, accountId: currentAccountId),
           var pending = BearyPendingProfileEdit.load(accountId: bucketId),
           pending.queued == true {
            pending.queued = false
            BearyPendingProfileEdit.record(pending)
        }
        // 失败恢复：快照丢弃（重试时按当前输入重新定格），但待存标记与
        // 已提交 handle 保留（G3：重试跳过已成功的 handle 步）。
        savingSnapshot = nil
        isSaving = false
        hideUploadProgress()
        updateSaveButtonState()
        // 乐观回滚：点按时已把新值写进 currentUser，失败须把旧值写回（否则
        // 顶栏/信息流一直顶着没落库的新值）。已调 onSaved 关页时，再在底层
        // toast 一句说明保存失败、可重试（通用失败即“保存失败，请重试”；
        // 页已关，旧 alert/shake 无处贴，不再走）。登录失效仍走 onRequireLogin
        // （见 profileErrorMessage）。
        restoreOptimisticProfile()
        if optimisticDismissed {
            let container = backgroundToastContainer
            optimisticDismissed = false
            optimisticSaveRetainer = nil
            BearyToast.show(in: container, message: message)
            return
        }
        optimisticSaveRetainer = nil
        // 未关页（onSaved 未接线）的旧口径：拒绝动效（卡片同款摇头 + warning
        // 震动，减动效只跳过视觉抖动）；本地草稿保留在输入框内（不清空、不回滚
        // 输入），服务端未写入，可直接重试，改动不静默丢失。
        playDenyShake(on: saveButton)
        presentSimpleAlert(message: message)
    }

    /// 拒绝动效（卡片 playDenyShake 同口径：values [0,-8,8,-5,5,0] / 0.38s）。
    func playDenyShake(on button: UIButton) {
        BearyIconMotion.playDenyShake(on: button, key: "bearyDenyShake")
    }

    func handleErrorMessage(err: APIError) -> String {
        switch err {
        case .unauthorized:
            onRequireLogin?()
            return BearyRepeatedCopy.sessionExpiredRelogin
        case .server(let code, _):
            switch code {
            case "taken": return NSLocalizedString("editprofile.handle_taken", comment: "")
            case "bad_handle": return NSLocalizedString("editprofile.handle_invalid", comment: "")
            default: return NSLocalizedString("editprofile.handle_change_failed", comment: "")
            }
        default:
            return NSLocalizedString("editprofile.handle_change_failed", comment: "")
        }
    }

    func profileErrorMessage(err: APIError) -> String {
        switch err {
        case .unauthorized:
            onRequireLogin?()
            return BearyRepeatedCopy.sessionExpiredRelogin
        case .server(let code, _):
            switch code {
            case "name_taken": return NSLocalizedString("editprofile.name_taken_hint", comment: "")
            case "name_too_long": return NSLocalizedString("editprofile.name_too_long", comment: "")
            case "name_no_text": return NSLocalizedString("editprofile.name_no_text", comment: "")
            case "signature_too_long": return NSLocalizedString("editprofile.signature_too_long", comment: "")
            case "avatar_too_large": return NSLocalizedString("editprofile.avatar_too_large", comment: "")
            // 2026-11-14 换头像保存失败实证：服务端 BEARY_IMAGES（R2）绑定
            // 被缺绑定的部署清掉后，头像上传走 avatar_upload_failed；
            // 旧口径没映射这两个码，一律只显示“保存失败，请重试”。
            case "avatar_upload_failed": return NSLocalizedString("editprofile.avatar_upload_failed", comment: "")
            case "invalid_avatar": return NSLocalizedString("editprofile.avatar_invalid", comment: "")
            // 存储已满（服务端 413 storage_quota_exceeded）：头像
            // 上传被拦，文案与各上传入口共用同一 key（草稿，待 Li 定稿）。
            case "storage_quota_exceeded": return NSLocalizedString("server_error.storage_quota_exceeded", comment: "")
            default: return NSLocalizedString("composer.save_failed_retry", comment: "")
            }
        default:
            return NSLocalizedString("composer.save_failed_retry", comment: "")
        }
    }

    func isValidHandle(_ value: String) -> Bool {
        guard value.count >= 3, value.count <= 20 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}
