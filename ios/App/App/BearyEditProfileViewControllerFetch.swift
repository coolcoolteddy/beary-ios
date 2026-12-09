import UIKit

// O-2 拆分：初值拉取＋主页链接行＋签名初值（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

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
        guard let accountId = fetchedUserId ?? SessionManager.shared.currentUser?.id,
              let record = BearyPendingProfileEdit.load(accountId: accountId) else { return }
        guard (committedDisplayName ?? "") == record.baseDisplayName,
              effectiveHandle == record.baseHandle,
              initialSignature == nil || (initialSignature ?? "") == record.baseSignature else {
            BearyPendingProfileEdit.clear(accountId: accountId)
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
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            BearyToast.show(in: self.view, message: NSLocalizedString("editprofile.toast.unsynced_restored", comment: ""))
        }
    }

    /// F12：/me 刷新链接行（首启与复制重试共用）：成功记 id、失败记
    /// meFetchFailed；thenCopy 时拿到 handle/id 即补复制，否则按
    /// “未登录”或“加载失败”分别提示，不静默。
    func refreshLinkRowFromMe(thenCopy: Bool = false) {
        // 取态收口：走 SessionManager.refreshPlusStatus（在途合并，/me 回包
        // 同时写回 currentUser；此前直调 BearyAPI.fetchMe 不写 currentUser，
        // fetchedPlus 与共享态是两份值）。未取到时按旧口径记 meFetchFailed。
        SessionManager.shared.refreshPlusStatus { [weak self] isPlus, user in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                guard let isPlus = isPlus else {
                    strongSelf.meFetchFailed = true
                    if thenCopy {
                        strongSelf.presentSimpleAlert(message: NSLocalizedString("common.load_failed", comment: ""))
                    }
                    return
                }
                strongSelf.meFetchFailed = false
                strongSelf.fetchedUserId = user?.id
                strongSelf.fetchedPlus = isPlus
                strongSelf.updateLinkRow()
                strongSelf.fetchInitialSignature()
                strongSelf.fillBirthdayInitialFromMe(user)
                strongSelf.fillCityInitialFromMe(user)
                if thenCopy {
                    if !strongSelf.effectiveHandle.isEmpty || strongSelf.fetchedUserId != nil {
                        strongSelf.copyLinkButtonTapped()
                    } else {
                        strongSelf.presentSimpleAlert(message: NSLocalizedString("common.login_first", comment: ""))
                    }
                }
            }
        }
    }

    /// F12：主页链接文案（@handle 优先口径：有 handle 用 @handle，无 handle
    /// 才回退 /u/id，再无回退 @用户名；与个人主页分享、设置页隐私文案一致）。
    /// 116 数据填入动效：链接行文案随 /me 到达或改名成功变化时只淡入
    /// 该 label 本身（alpha 0→1、0.26s，不动 transform／布局、不重建
    /// 节点、不缩放弹一下）；同值不赋值不重播；减动效或未进窗口时
    /// 直设终值。签名输入框内容为可编辑文档，不做淡入（与编辑器
    /// 表单回填同口径）。
    func setLinkLabelTextFaded(_ text: String) {
        BearyLabelFade.setText(text, on: linkLabel, duration: BearyMotion.localStateDuration)
    }

    func updateLinkRow() {
        if !effectiveHandle.isEmpty {
            setLinkLabelTextFaded("主页链接 teddyhn.com/beary/@\(effectiveHandle)")
        } else if let id = fetchedUserId {
            setLinkLabelTextFaded("主页链接 teddyhn.com/beary/u/\(id)")
        } else {
            setLinkLabelTextFaded("主页链接 teddyhn.com/beary/@用户名")
        }
    }

    /// 批 D 签名初值：/me 不下发 signature，故用账号 id 调既有公开资料
    /// 读口（beary Worker profilePayload 已下发 signature，未设为 null）自取；
    /// 只取一次；回包前用户已动手输入时不覆盖已打内容（以 signatureEdited 为准）。
    /// 拉取失败不锁死：占位保留，用户现打的非空内容仍可按改动发。
    /// 13：id 优先取本地会话（SessionManager.shared.currentUser），不等 /me；
    /// 本地无 id 时仍等 /me 补齐（refreshLinkRowFromMe 成功后会再调一次本函数）。
    func fetchInitialSignature() {
        guard !signatureFetchStarted else { return }
        guard let id = fetchedUserId ?? SessionManager.shared.currentUser?.id else { return }
        signatureFetchStarted = true
        BearyAPI.shared.fetchUserProfile(userIdValue: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                switch result {
                case .success(let profile):
                    strongSelf.initialSignature = profile.signature
                    strongSelf.signatureLoaded = true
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
}
