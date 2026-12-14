import UIKit

// O-2 拆分：初值拉取＋签名初值（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

extension BearyEditProfileViewController {

    /// 在途改资料恢复（数据同步审阅 #7）：有未落定保存记录、且当前已确认
    /// 的基线（名字／用户名／签名）仍等于记录时的基线时，把记录里的文字
    /// 填回输入框并提示；基线对不上（别处已改过）则丢弃记录，不覆盖新值。
    /// 签名基线进页时尚未拉到（initialSignature 为 nil）时不比对签名基线，
    /// 只按名字／用户名基线恢复；恢复后 signatureEdited 置真，防稍后的
    /// 签名初值拉取把填回的内容盖掉。恢复后记录保留——保存成功才清，
    /// 不保存离开、再进页仍会恢复。提示 toast 下一 runloop 再贴（进页
    /// 时 view 刚建，晚一拍贴才看得见）。
    func restorePendingProfileEditIfNeeded() {
        // 游客 -1 桶与登录账号分开读；身份未确认不读任何桶。
        guard let bucketId = BearyPendingProfileEdit.bucketId(isGuest: isGuestProfile, accountId: currentAccountId),
              let record = BearyPendingProfileEdit.load(accountId: bucketId) else { return }
        // 基线比对与联网自动提交共用 baselineMatches：当前值等于基线
        // 或已等于意图（离线乐观快照已生效）都对得上；对不上说明别处
        // 已改过，丢弃记录不覆盖新值。签名基线优先缓存（离线也有），
        // 无缓存未拉到时传 nil 跳过签名比对。
        let signatureBaseline: String? = signatureLoaded
            ? (initialSignature ?? "")
            : BearyProfileSignatureBaseline.load(accountId: bucketId)
        guard BearyPendingProfileEdit.baselineMatches(
            record,
            displayName: committedDisplayName ?? "",
            handle: effectiveHandle,
            signature: signatureBaseline) else {
            BearyPendingProfileEdit.clear(accountId: bucketId)
            return
        }
        if record.nameChanged {
            nameField.text = record.displayName
        }
        if record.handleChanged {
            handleField.text = record.handle
        }
        if record.signatureChanged {
            signatureField.text = record.signature
            signatureEdited = true
            if record.queued == true {
                // queued 意图已乐观生效：签名初值按意图记，保存时
                // 不误判成新改动（原基线由 pending 记录保留）。
                initialSignature = record.signature
                signatureLoaded = true
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            BearyToast.show(in: self.view, message: NSLocalizedString("editprofile.toast.unsynced_restored", comment: ""))
        }
    }

    /// /me 补账号 id（入口没带 ID 时）：成功记 id 并拉签名初值；
    /// 失败不提示——签名初值拉不到时占位保留，现打非空内容仍可发。
    func refreshInitialFromMe() {
        // 取态收口：走 SessionManager.refreshPlusStatus（在途合并，/me 回包
        // 同时写回 currentUser；此前直调 BearyAPI.fetchMe 不写 currentUser）。
        SessionManager.shared.refreshPlusStatus { [weak self] isPlus, user in
            DispatchQueue.main.async {
                guard let strongSelf = self, isPlus != nil else { return }
                strongSelf.fetchedUserId = user?.id
                strongSelf.fetchInitialSignature()
            }
        }
    }

    /// 批 D 签名初值：/me 不下发 signature，故用账号 id 调既有公开资料
    /// 读口（beary Worker profilePayload 已下发 signature，未设为 null）自取；
    /// 只取一次；回包前用户已动手输入时不覆盖已打内容（以 signatureEdited 为准）。
    /// 拉取失败不锁死：占位保留，用户现打的非空内容仍可按改动发。
    /// 13：id 优先取本地会话（SessionManager.shared.currentUser），不等 /me；
    /// 本地无 id 时仍等 /me 补齐（refreshInitialFromMe 成功后会再调一次本函数）。
    func fetchInitialSignature() {
        guard !signatureFetchStarted else { return }
        guard let id = fetchedUserId ?? SessionManager.shared.currentUser?.id else { return }
        signatureFetchStarted = true
        BearyAPI.shared.fetchUserProfile(userIdValue: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                switch result {
                case .success(let profile):
                    strongSelf.applyJoinedDate(createdAtMs: profile.createdAt)
                    // 签名基线缓存：拉到即按桶落盘，离线进页用它作初值
                    // 与 pending 比对基线（游客 -1 与登录分桶）。
                    if let bucketId = BearyPendingProfileEdit.bucketId(
                        isGuest: strongSelf.isGuestProfile, accountId: strongSelf.currentAccountId) {
                        BearyProfileSignatureBaseline.save(signature: profile.signature, accountId: bucketId)
                    }
                    // 有 queued 签名意图时初值已按意图记（见恢复处），
                    // 服务端旧值不盖回；其余按拉取值刷新。
                    let hasQueuedSignature = BearyPendingProfileEdit.bucketId(
                        isGuest: strongSelf.isGuestProfile, accountId: strongSelf.currentAccountId)
                        .flatMap { BearyPendingProfileEdit.load(accountId: $0) }
                        .map { $0.queued == true && $0.signatureChanged } ?? false
                    if !hasQueuedSignature {
                        strongSelf.initialSignature = profile.signature
                        strongSelf.signatureLoaded = true
                    }
                    if !strongSelf.signatureEdited {
                        strongSelf.signatureField.text = profile.signature
                    }
                    // 上次保存失败复现（数据同步审阅 #10）：签名初值刚拉到，
                    // 此时才能核对签名失败记录的值是否对得上。
                    strongSelf.restoreLastSaveFailureHint()
                case .failure:
                    break
                }
            }
        }
    }

    /// 加入日期填值（2026-12-14 Li 定）：created_at 毫秒 epoch，按北京
    /// 时间算年月、只到月（与网页版个人页「YYYY 年 M 月加入」同口径）。
    /// 无值／非正／未来时间整行保持隐藏，不显占位、不猜。
    func applyJoinedDate(createdAtMs: Int?) {
        guard let createdAtMs = createdAtMs, createdAtMs > 0 else { return }
        let joinedDate = Date(timeIntervalSince1970: TimeInterval(createdAtMs) / 1000)
        guard joinedDate <= Date() else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let parts = calendar.dateComponents([.year, .month], from: joinedDate)
        guard let year = parts.year, let month = parts.month else { return }
        joinedValueLabel.text = String(
            format: NSLocalizedString("editprofile.joined_value", comment: ""),
            locale: Locale.current, year, month)
        joinedRowWrap?.isHidden = false
        joinedSeparatorView?.isHidden = false
    }
}
