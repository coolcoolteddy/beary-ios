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
            presentSimpleAlert(message: "显示名称最多 30 个字")
            return
        }
        if !nameValue.isEmpty && nameValue.rangeOfCharacter(from: .alphanumerics) == nil {
            presentSimpleAlert(message: "昵称需至少包含一个文字或数字")
            return
        }
        let signatureValue = (signatureField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if signatureValue.utf16.count > 60 {
            presentSimpleAlert(message: "签名最多 60 个字")
            return
        }
        if handleValue != effectiveHandle {
            if !isValidHandle(handleValue) {
                presentSimpleAlert(message: "用户名需 3–20 位小写字母、数字或下划线")
                return
            }
        }
        // 非幂等不进队（审阅 #3）：无网直接 toast，不改界面（不冻结表单、
        // 不置 isSaving）；联网后用户再点保存。
        if BearyConnectivity.isOffline {
            BearyToast.show(in: view, message: NSLocalizedString("offline.toast.no_network", comment: ""))
            return
        }
        // 三件套第 2 项：点按时一次性定格完整提交快照（名字、签名、头像、
        // 封面全在此时取值），后续两步只读快照；校验用的也是同一批点按时读到的值。
        let snapshot = SaveSnapshot(
            displayName: nameValue,
            handle: handleValue,
            handleChanged: handleValue != effectiveHandle,
            nameChanged: nameValue != (committedDisplayName ?? ""),
            avatarDataURL: avatarChanged ? pendingAvatarDataURL : nil,
            avatarChanged: avatarChanged,
            coverDataURL: coverChanged ? pendingCoverDataURL : nil,
            coverChanged: coverChanged,
            coverRemoved: coverRemoved,
            signatureValue: signatureValue,
            signatureChanged: signatureHasChange,
            birthdayYear: birthdayYear,
            birthdayMonth: birthdayMonth,
            birthdayDay: birthdayDay,
            birthdayChanged: birthdayHasChange,
            cityCountry: cityCountry,
            cityRegion: cityRegion,
            cityCity: cityCity,
            cityChanged: cityHasChange)
        savingSnapshot = snapshot
        // 在途改资料落盘（数据同步审阅 #7）：只记文字（不记图片 dataURL），
        // 仅文字有改动时记；保存成功才清——被杀或断网时下次进页恢复填回。
        if snapshot.nameChanged || snapshot.handleChanged || snapshot.signatureChanged,
           let accountId = fetchedUserId ?? SessionManager.shared.currentUser?.id {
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
                accountId: accountId,
                atMs: Int(Date().timeIntervalSince1970 * 1000)))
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
            handle: effectiveHandle,
            avatar: user?.avatar)
        optimisticToastContainer = presentingViewController?.view
        optimisticSaveRetainer = self
        SessionManager.shared.applyEditedProfile(
            displayName: snapshot.displayName,
            handle: snapshot.handle,
            avatarDataURL: snapshot.avatarChanged ? snapshot.avatarDataURL : nil)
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
            avatarDataURL: backup.avatar)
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
    /// 同 handle 重发安全（服务端已是该 handle 时直接回 ok，不触发冷却）。
    func requestHandleChange(handleValue: String, snapshot: SaveSnapshot) {
        BearyAPI.shared.request("/api/account/handle", method: "POST", jsonBody: ["handle": handleValue]) { [weak self] (result: Result<BearyHandleUpdateResponse, APIError>) in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                switch result {
                case .success:
                    // G3：handle 成功后立即记下已提交 handle；第二步资料失败时
                    // 重试以它为准，跳过已成功的 handle 步，不再重发同一 handle。
                    strongSelf.submittedHandle = handleValue
                    // 5-3：改名成功后立即刷新链接行，否则复制新链、显示旧链分裂。
                    strongSelf.updateLinkRow()
                    strongSelf.saveProfile(snapshot: snapshot)
                case .failure(let err):
                    if strongSelf.isRetryableSaveError(err: err), !strongSelf.handleRetryUsed {
                        strongSelf.handleRetryUsed = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                            guard let strongSelf = self, strongSelf.isSaving else { return }
                            strongSelf.requestHandleChange(handleValue: handleValue, snapshot: snapshot)
                        }
                    } else {
                        strongSelf.finishSavingWithError(message: strongSelf.handleErrorMessage(err: err))
                    }
                }
            }
        }
    }

    /// M14 改（1-8）：保存进行态标题恒为“保存”，只加左侧圈转指示；
    /// 旧“保存中…”4 字在 44 宽钮内会被裁字，故不再改标题，另加禁用。
    /// 三件套第 2 项冻结：保存期间除保存钮外，名字 / 签名 / 用户名输入框
    /// 与头像 / 封面换图入口一并禁用（旧口径只禁保存钮，弱网等待中继续
    /// 编辑会与快照脱节）；关闭钮不禁用，点按走统一退出判断（保存中弹提示，
    /// 见 requestExit），不静默无反应；复制链接是只读操作，不冻结。
    func updateSaveButtonState() {
        // 第八轮审计 06：压缩在途时保存钮也禁用（其余冻结项仍只看 isSaving）。
        saveButton.isEnabled = !isSaving && !isCompressingImage
        saveButton.setTitle("保存", for: .normal)
        nameField.isEnabled = !isSaving
        signatureField.isEnabled = !isSaving
        birthdayField.isEnabled = !isSaving
        cityButton.isEnabled = !isSaving
        handleField.isEnabled = !isSaving
        avatarTapButton.isEnabled = !isSaving
        coverTapButton.isEnabled = !isSaving
        if isSaving {
            savingSpinner.startSpinning()
        } else {
            savingSpinner.stopSpinning()
        }
    }

    /// F9：保存 PUT 发起时，只亮本次改了的行（头像／封面）；都没改不亮条。
    func showUploadProgress(for snapshot: SaveSnapshot) {
        uploadProgressValue = 0
        avatarUploadProgressView.setProgress(0, animated: false)
        coverUploadProgressView.setProgress(0, animated: false)
        avatarUploadProgressView.isHidden = !snapshot.avatarChanged
        coverUploadProgressView.isHidden = !snapshot.coverChanged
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
            self.coverUploadProgressView.setProgress(value, animated: true)
        }
    }

    /// F9：成功／失败回包即撤行内进度条（两处 finish 共用；保存未发 PUT 时
    /// 条本就隐藏，此处是空操作）。
    func hideUploadProgress() {
        uploadProgressValue = 0
        avatarUploadProgressView.isHidden = true
        coverUploadProgressView.isHidden = true
        avatarUploadProgressView.setProgress(0, animated: false)
        coverUploadProgressView.setProgress(0, animated: false)
    }

    /// 第二步资料保存：只读点按时定格的快照，不读输入框、不读待存标记。
    func saveProfile(snapshot: SaveSnapshot) {
        var body: [String: Any] = [:]
        if snapshot.nameChanged {
            body["display_name"] = snapshot.displayName
        }
        if snapshot.avatarChanged, let avatarDataURL = snapshot.avatarDataURL {
            body["avatar"] = avatarDataURL
        }
        // 批 D 签名：与名字/头像/封面同走 PUT /api/account/profile，字段名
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
        // 生日（2026-11-20 服务端同步，年月日三件套）：成组发；清空发三个 null；
        // 只在有改动时发，未改动不发，避免无意义写。
        if snapshot.birthdayChanged {
            if let month = snapshot.birthdayMonth, let day = snapshot.birthdayDay {
                if let year = snapshot.birthdayYear { body["birthday_year"] = year }
                body["birthday_month"] = month
                body["birthday_day"] = day
            } else {
                body["birthday_year"] = NSNull()
                body["birthday_month"] = NSNull()
                body["birthday_day"] = NSNull()
            }
        }
        // 城市（P1：编辑资料页补城市行）：国家/地区/市成组发；只在有改动时发，
        // 未改动不发，避免无意义写。本页不提供清空入口，故不发三 null。
        if snapshot.cityChanged,
           let country = snapshot.cityCountry,
           let region = snapshot.cityRegion,
           let city = snapshot.cityCity {
            body["country"] = country
            body["region"] = region
            body["city"] = city
        }
        if snapshot.coverChanged {
            // 5-15 死分支标注：coverRemoved 当前不可达——移除入口已删
            // （见 viewDidLoad F14 注释），全文件没有任何地方置 true，
            // 仅在裁剪确认时复位 false；保留作将来移除入口复用，
            // 清理时须连同本分支的 cover = NSNull() 一起处理。
            if snapshot.coverRemoved {
                body["cover"] = NSNull()
            } else if let coverDataURL = snapshot.coverDataURL {
                body["cover"] = coverDataURL
            }
        }
        if body.isEmpty {
            finishSavingSuccess()
            return
        }
        // F9：头像／封面随 PUT 一起发——发前亮对应行内进度条（保存逻辑与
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
                        strongSelf.finishSavingWithError(message: message)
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
        if let accountId = fetchedUserId ?? SessionManager.shared.currentUser?.id {
            BearyPendingProfileEdit.clear(accountId: accountId)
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
        // 名字 / 头像 / 封面仍按原口径写已提交态（不在本条审计范围内）。
        if let snapshot = savingSnapshot {
            // 静态性能修复：头像替换落库成功即逐出旧头像的本机缓存（此前只靠
            // 24 小时 TTL 自然过期）。initialAvatarUrl 在本页仍是保存前的值，
            // 故此处取到的即旧头像；新头像是 dataURL 时 avatarURL 为 nil，
            // 与旧 URL 一定不同，不会误删新图；旧头像本身就是 dataURL 时
            // avatarURL 为 nil（dataURL 走直接解码、不走加载器缓存），无可逐出。
            if snapshot.avatarChanged,
               let oldAvatarURL = BearyImageURLs.avatarURL(initialAvatarUrl),
               oldAvatarURL != BearyImageURLs.avatarURL(snapshot.avatarDataURL) {
                BearyImageLoader.shared.evictURLs([oldAvatarURL])
            }
            let signatureConfirmed: Bool
            if snapshot.signatureChanged, let response = profileResponse {
                let expected: String? = snapshot.signatureValue.isEmpty ? nil : snapshot.signatureValue
                signatureConfirmed = response.signatureKeyPresent && response.signature == expected
            } else {
                signatureConfirmed = !snapshot.signatureChanged
            }
            let birthdayConfirmed: Bool
            if snapshot.birthdayChanged, let response = profileResponse {
                if !response.birthdayKeyPresent {
                    // P4 回退：老服务端 PUT 回包不 echo 生日字段；HTTP 2xx 即成功，
                    // 用本次发送的快照值更新初值（与 echo 收到时同一更新路径）。
                    // 有 echo 时仍以 echo 为准：echo 与快照不一致时保持未确认。
                    birthdayConfirmed = true
                } else {
                    birthdayConfirmed = response.birthdayYear == snapshot.birthdayYear && response.birthdayMonth == snapshot.birthdayMonth && response.birthdayDay == snapshot.birthdayDay
                }
            } else {
                birthdayConfirmed = !snapshot.birthdayChanged
            }
            let cityConfirmed: Bool
            if snapshot.cityChanged, let response = profileResponse {
                if !response.cityKeyPresent {
                    // P1 回退（P4 生日回退同款）：老服务端 PUT 回包不 echo 城市字段；
                    // HTTP 2xx 即成功，用本次发送的快照值更新初值与本地卡
                    //（与 echo 收到时同一更新路径）。有 echo 时仍以 echo 为准：
                    // echo 与快照不一致时保持未确认。
                    cityConfirmed = true
                } else {
                    cityConfirmed = response.country == snapshot.cityCountry && response.region == snapshot.cityRegion && response.city == snapshot.cityCity
                }
            } else {
                cityConfirmed = !snapshot.cityChanged
            }
            committedDisplayName = snapshot.displayName
            if snapshot.signatureChanged && signatureConfirmed {
                initialSignature = snapshot.signatureValue
                signatureLoaded = true
                signatureEdited = false
            }
            if snapshot.birthdayChanged && birthdayConfirmed {
                initialBirthdayYear = snapshot.birthdayYear
                initialBirthdayMonth = snapshot.birthdayMonth
                initialBirthdayDay = snapshot.birthdayDay
                birthdayLoaded = true
                birthdayEdited = false
            }
            if snapshot.cityChanged && cityConfirmed {
                initialCountry = snapshot.cityCountry
                initialRegion = snapshot.cityRegion
                initialCity = snapshot.cityCity
                cityLoaded = true
                cityEdited = false
            }
            avatarChanged = false
            coverChanged = false
            coverRemoved = false
            pendingAvatarDataURL = nil
            pendingCoverDataURL = nil
            SessionManager.shared.applyEditedProfile(
                displayName: snapshot.displayName,
                handle: snapshot.handle,
                avatarDataURL: snapshot.avatarChanged ? snapshot.avatarDataURL : nil)
            // 第八轮审计 05：封面改动后立即刷新 /me 同步 coverVer——
            // PUT 回包不下发新 ver，applyEditedProfile 也碰不到封面，
            // 不刷的话下次进编辑页仍按旧 ver 拼封面 URL、显示旧封面。
            // 只在封面真改动时刷一次（名字 / 头像 / 签名保存不触发）；
            // refreshMe 成功即写回 currentUser（含新 coverVer）＋快照，
            // 失败不影响已保存的资料（下次 refreshMe 再同步）。
            if snapshot.coverChanged || snapshot.coverRemoved {
                SessionManager.shared.refreshMe()
            }
            savingSnapshot = nil
            isSaving = false
            hideUploadProgress()
            updateSaveButtonState()
            if snapshot.signatureChanged && !signatureConfirmed {
                verifySignatureAfterSave(expected: snapshot.signatureValue.isEmpty ? nil : snapshot.signatureValue)
                return
            }
            optimisticSaveRetainer = nil
            if snapshot.birthdayChanged && !birthdayConfirmed {
                // 生日无公开读口可核对（不进公开资料）：只提示不确认落库，
                // 输入框原样保留，可直接重试（签名 verifySignatureAfterSave 同款诚实口径）。
                BearyToast.show(in: view, message: NSLocalizedString("editprofile.birthday_sync_unconfirmed", comment: ""))
                return
            }
            if snapshot.cityChanged && !cityConfirmed {
                // 只提示不确认落库，输入原样保留，可直接重试
                //（生日未确认分支同款诚实口径）。
                BearyToast.show(in: view, message: NSLocalizedString("editprofile.city_sync_unconfirmed", comment: ""))
                return
            }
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

    func finishSavingWithError(message: String) {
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
            case "taken": return "这个用户名已被占用"
            case "cooldown": return "用户名修改后，7 天内不能再改"
            case "bad_handle": return "用户名需 3–20 位小写字母、数字或下划线"
            default: return "用户名修改失败，请重试"
            }
        default:
            return "用户名修改失败，请重试"
        }
    }

    func profileErrorMessage(err: APIError) -> String {
        switch err {
        case .unauthorized:
            onRequireLogin?()
            return BearyRepeatedCopy.sessionExpiredRelogin
        case .server(let code, _):
            switch code {
            case "name_taken": return "这个昵称已被使用"
            case "name_too_long": return "显示名称最多 30 个字"
            case "name_no_text": return "昵称需至少包含一个文字或数字"
            case "signature_too_long": return "签名最多 60 个字"
            case "avatar_too_large": return "头像太大了，换一张小一点的吧"
            // 2026-11-14 换头像保存失败实证：服务端 BEARY_IMAGES（R2）绑定
            // 被缺绑定的部署清掉后，头像上传走 avatar_upload_failed；
            // 旧口径没映射这两个码，一律只显示“保存失败，请重试”。
            case "avatar_upload_failed": return "头像上传失败，请重试"
            case "invalid_avatar": return "头像格式不正确，换一张图试试"
            case "cover_too_large": return "这张图太大了，换一张小一点的吧"
            // 存储已满（服务端 413 storage_quota_exceeded）：头像／封面
            // 上传被拦，文案与各上传入口共用同一 key（草稿，待 Li 定稿）。
            case "storage_quota_exceeded": return NSLocalizedString("server_error.storage_quota_exceeded", comment: "")
            default: return "保存失败，请重试"
            }
        default:
            return "保存失败，请重试"
        }
    }

    func isValidHandle(_ value: String) -> Bool {
        guard value.count >= 3, value.count <= 20 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}
