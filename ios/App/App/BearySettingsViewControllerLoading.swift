import UIKit

// O-2 拆分：淡入/滚动锚点＋loadAll/Plus/设备列表（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    // MARK: - 加载

    /// 116 数据填入动效：文案变化时只淡入该元素本身（alpha 0→1、
    /// 0.26s，不动 transform／布局、不重建节点、不缩放弹一下）；同值
    /// 不赋值不重播；减动效或未进窗口时直设终值。容器首次出现时
    /// 只淡入容器本身，已可见时不重播。
    func setLabelTextFaded(_ label: UILabel, _ text: String) {
        BearyLabelFade.setText(text, on: label, duration: BearyMotion.normal)
    }

    /// Plus／账号／失败态等整组显隐的轻过渡：栈内显隐与高度让位
    /// 同钟（normal 档，与 finishSettingsLayoutChange 的布局动画
    /// 同长）；状态没变直接返回，不重播淡入。未进窗口时
    /// setHidden 直设终值，首屏不播。
    func setSettingsWrapHidden(_ view: UIView, _ hidden: Bool) {
        guard view.isHidden != hidden else { return }
        BearyMotion.setHidden(hidden, on: view, duration: BearyMotion.normal)
    }

    func captureSettingsScrollAnchor(candidates: [UIView]) -> SettingsScrollAnchor? {
        let visibleTop = scrollView.contentOffset.y
        let visibleBottom = visibleTop + scrollView.bounds.height
        for candidate in candidates {
            guard !candidate.isHidden, candidate.window != nil else { continue }
            let frame = candidate.convert(candidate.bounds, to: scrollView)
            guard frame.maxY > visibleTop, frame.minY < visibleBottom else { continue }
            return SettingsScrollAnchor(view: candidate, viewportY: frame.minY - visibleTop)
        }
        return nil
    }

    func restoreSettingsScrollAnchor(_ anchor: SettingsScrollAnchor?) {
        guard let anchor = anchor, anchor.view.window != nil else { return }
        view.layoutIfNeeded()
        let frame = anchor.view.convert(anchor.view.bounds, to: scrollView)
        let maxOffsetY = max(0, scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height)
        let targetY = min(max(0, frame.minY - anchor.viewportY), maxOffsetY)
        scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
    }

    /// 上方布局变化收尾：已滚动时按采样锚点瞬时恢复偏移；停在顶部时
    /// 不改偏移，布局变化走一次 normal 动画平滑过渡（与年度回顾顶部
    /// 场景同款口径）；减动效时直接落位。
    func finishSettingsLayoutChange(anchor: SettingsScrollAnchor?, wasScrolled: Bool) {
        if wasScrolled {
            restoreSettingsScrollAnchor(anchor)
        } else if BearyMotion.animated(true) {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                self.view.layoutIfNeeded()
            })
        } else {
            view.layoutIfNeeded()
        }
    }

    func loadAll() {
        guard !isLoadingMe else { return }
        isLoadingMe = true
        meLoadGeneration += 1
        let meGeneration = meLoadGeneration
        // A2：新一轮 loadAll 丢弃上一轮的 Plus/设备缓存结果（账号变化后
        // 不复用旧号数据）；本轮内 loadPlusDetail 的两次调用点
        // （缓存路径先拉 + /me 成功后再拉）共用 loader 的同一份在途结果，
        // 各只发一次请求。登录设备不在设置页打开时预拉，进安全页才拉
        // （2026-12-11 死 UI 三档）。
        plusDetailLoad.invalidate()
        accountSessionsLoad.invalidate()
        let session = SessionManager.shared
        let cachedAccountId = session.currentUser?.id
        reconcileAuxOwner()
        setSettingsWrapHidden(failureStateView, true)
        setSettingsWrapHidden(plusWrap, false)
        refreshAccountCard()
        if cachedAccountId != nil {
            loadingView.stopSpinning()
            BearyMotion.setHidden(true, on: loadingView)
            loadPlusDetail()
        } else if session.identityResolved, session.isConfirmedLocalGuest, !session.authUnknown {
            isLoadingMe = false
            loadingView.stopSpinning()
            BearyMotion.setHidden(true, on: loadingView)
            plusEntryLabel.text = NSLocalizedString("plus.entry.open", comment: "")
            plusEntryRowButton?.accessibilityValue = plusEntryLabel.text
            return
        } else {
            loadingView.startSpinning()
            BearyMotion.setHidden(false, on: loadingView)
        }

        // 与全局 /me 共用在途请求。会话在主线程核验凭据、应用用户后逐个交付；
        // 首次登录可能合法推进 epoch，直接读取此时的会话，不另排队或缓存回包。
        session.refreshMe { [weak self] result in
            guard let self, meGeneration == self.meLoadGeneration else { return }
            self.isLoadingMe = false
            let wasLoading = cachedAccountId == nil
            let anchor = wasLoading ? self.captureSettingsScrollAnchor(candidates: [
                self.generalNotifyWrap, self.storageDataWrap, self.dataFeedbackWrap, self.versionFooterWrap
            ]) : nil
            let wasScrolled = self.scrollView.contentOffset.y > 0
            defer {
                if wasLoading { self.finishSettingsLayoutChange(anchor: anchor, wasScrolled: wasScrolled) }
            }
            if wasLoading {
                self.loadingView.stopSpinning()
                BearyMotion.setHidden(true, on: self.loadingView)
            }

            switch result {
            case .success(let user?):
                guard let id = user.id, id == session.currentUser?.id else { return }
                self.handleUserChanged()
            case .success(nil):
                // 401 可保留离线资料，不能把仍在的本地账号画成游客。
                self.handleUserChanged()
                guard session.currentUser == nil else { return }
                self.plusEntryLabel.text = NSLocalizedString("plus.entry.open", comment: "")
                self.plusEntryRowButton?.accessibilityValue = self.plusEntryLabel.text
            case .failure(.cancelled):
                self.reconcileAuxOwner()
                return
            case .failure:
                self.reconcileAuxOwner()
                // 已有本地资料时静默保留，无缓存时才显示重试。
                guard session.currentUser == nil else { return }
                self.refreshAccountCard()
                self.setSettingsWrapHidden(self.failureStateView, false)
            }
        }
    }

    // C4：fillAccountRows 已随旧账户组删除（显示名称 / 用户名 / 邮箱 /
    // 注册时间四行不再渲染）。

    /// Plus 详情 TTL：5 分钟内拉过、同账号、且详情与统一门
    /// 一致时不重拉（设置页每次出现／从子页返回不再 force）。
    /// 刚买完返回时统一门已 Plus 而详情尚无有效期，两边不
    /// 一致，绕过 TTL 立刻 force 补到期日；详情为空、换号、
    /// 超 TTL 同样 force。明确变更后的 force 调用点不受影响。
    func loadPlusDetailIfStale() {
        guard let owner = reconcileAuxOwner(), !plusDetailLoad.isLoading(for: owner) else { return }
        if let detail = currentPlusDetail,
           let fetchedAt = plusDetailFetchedAt,
           Date().timeIntervalSince(fetchedAt) < 5 * 60 {
            let detailPlus = detail.permanent == true || (detail.effectiveUntil ?? 0) > Date.nowMs
            if detailPlus || !BearyPlusGate.isRealPlus(user: SessionManager.shared.currentUser) {
                return
            }
        }
        loadPlusDetail(force: true)
    }

    func loadPlusDetail(force: Bool = false) {
        guard let owner = reconcileAuxOwner() else { return }
        // 第三轮审计 13：同一代次内只请求一次（loadAll 缓存路径里 /me 成功
        // 后的第二轮调用直接跳过，第二轮不依赖 /me 的任何字段）；force 供
        // 明确变更后的刷新用。
        guard force || plusDetailRequestedGeneration != meLoadGeneration else { return }
        plusDetailRequestedGeneration = meLoadGeneration
        // 静默刷新：已有旧值时不先清标签/发放行，新值到了再覆盖；
        // 首拉（plusDetail 为 nil）才走现行置“–”+ 空发放态。
        if plusDetail == nil {
            plusEntryLabel.text = "–"
            plusEntryRowButton?.accessibilityValue = plusEntryLabel.text
        }
        // A2：force 时先丢弃本轮缓存再拉取（与 loadSessions 同款）；
        // 其余调用点（loadAll 两次调用）共用同一份在途结果，同轮次内
        // 只发一次请求。
        plusDetailGeneration += 1
        let requestGeneration = plusDetailGeneration
        if force { plusDetailLoad.invalidate() }
        plusDetailLoad.load(for: owner) { [weak self] result in
            guard let self, self.isCurrentAuxResponse(generation: requestGeneration,
                                                      currentGeneration: self.plusDetailGeneration, owner: owner) else { return }
            switch result {
            case .success(let detail):
                self.plusDetail = detail
                self.plusDetailFetchedAt = Date()
                self.fillPlusDetail(detail: detail)
            case .failure(let error):
                // 401 由会话统一处理，保留离线账号，不从附属请求拉起登录。
                if case .unauthorized = error { return }
                if case .cancelled = error { return }
                if self.plusDetail != nil { return }
                let failed = NSLocalizedString("common.load_failed", comment: "")
                self.setLabelTextFaded(self.plusEntryLabel, failed)
                self.plusEntryRowButton?.accessibilityValue = failed
            }
        }
    }

    /// 2026-11-19 七组版：Plus 组只留入口行，fillPlusDetail 只刷入口行尾。
    func fillPlusDetail(detail: BearyPlusDetailResponse) {
        let now = Date.nowMs
        let permanent = detail.permanent == true
        let effective = detail.effectiveUntil ?? 0
        // 116：Plus 组文案随数据到达变化时只淡入该 label 本身（文案
        // 先算后一次赋值，分支逻辑与原口径一字不动）。
        // 入口行尾与当前状态同源：永久→永久有效、有期→到期日、无期→未开通。
        let plusEntryText: String
        if permanent {
            plusEntryText = NSLocalizedString("settings.plus.permanent", comment: "")
        } else if effective > now {
            plusEntryText = String(format: NSLocalizedString("settings.plus.valid_until_format", comment: ""), BearyAccountText.dateString(ms: effective))
        } else if BearyPlusGate.isRealPlus(user: SessionManager.shared.currentUser) {
            // RC 已确认/限免期内功能已解锁，设置不显未开通（opt-B11）。
            plusEntryText = NSLocalizedString("plus.cta.subscribed", comment: "")
        } else {
            plusEntryText = NSLocalizedString("plus.entry.open", comment: "")
        }
        setLabelTextFaded(plusEntryLabel, plusEntryText)
        plusEntryRowButton?.accessibilityValue = plusEntryText
    }

    /// A2：force 仅撤销其他设备成功后用（现行单独刷新口径不变）——
    /// 先丢弃本轮缓存再拉取；其余调用点（loadAll 两次调用）共用同一份
    /// 在途结果，同轮次内只发一次请求。
    func loadSessions(force: Bool = false) {
        guard let owner = reconcileAuxOwner() else { return }
        // 第三轮审计 13：与 loadPlusDetail 同款——同一代次内只请求一次；
        // 退出其他设备成功后的刷新走 force: true。
        guard force || sessionsRequestedGeneration != meLoadGeneration else { return }
        sessionsRequestedGeneration = meLoadGeneration
        // 首拉前不再预先 rebuildSessions(nil)：空标签只在拉取返回空后出现，
        // 失败态只在拉取失败后出现（现行失败分支不动）；静默刷新不再先清旧内容。
        sessionsGeneration += 1
        let requestGeneration = sessionsGeneration
        if force { accountSessionsLoad.invalidate() }
        accountSessionsLoad.load(for: owner) { [weak self] result in
            guard let self, self.isCurrentAuxResponse(generation: requestGeneration,
                                                      currentGeneration: self.sessionsGeneration, owner: owner) else { return }
            switch result {
            case .success(let resp):
                let list = resp.sessions ?? []
                self.accountSessions = list
                self.sessionsLoadFailed = false
                // 全修 4-4（二选一取“计数文案标活跃、列表不过滤”）：/api/account/sessions
                // 下发 activeCount（与 sessions 全量分开的字段，过期行以 expired 另标灰化），
                // 故计数用 activeCount 并标“（活跃）”，列表仍含过期行（灰化 + “已过期”注，
                // 用户可见完整登录史，不过滤）；activeCount 缺失时才回落全量计数，此时不标
                // “（活跃）”（回落值含过期行，标活跃会误导）。
                self.setLabelTextFaded(self.deviceCountLabel, resp.deviceCountText)
                self.rebuildSessions(sessions: list, failed: false)
            case .failure(let error):
                // 401 由会话统一处理，保留离线账号，不从附属请求拉起登录。
                if case .unauthorized = error { return }
                if case .cancelled = error { return }
                self.sessionsLoadFailed = true
                self.rebuildSessions(sessions: nil, failed: true)
            }
        }
    }

    /// 2026-10-29 第 11 项：设备列表已抽成独立页——本函数不再内联建设备行，
    /// 只缓存失败态（列表数据走既有 accountSessions；子页打开时传入，未拉到
    /// 时子页自己拉一次）。行格式（设备名 15 墨 + 状态 pill：「当前」绿、
    /// 「已过期」灰 + 「地区 · 上次活跃 dateTime」13 灰，过期行不再降
    /// 透明度、副文案不再拼「· 已过期」）已原样搬进 BearyDevicesViewController；
    /// 原错峰淡入 fadeInNewStackRows 随内联列表一并删除（子页内无此动效）。
    func rebuildSessions(sessions: [BearyAccountSession]?, failed: Bool) {
        sessionsLoadFailed = failed
    }

    /// 审计 E2 第 23 项：注销请求期的忙碌外观——钮禁用 + 半透明 + 既有
    /// 加载图标旋转；终结时恢复。标题文案与确认步骤不变。
    func setDeleteBusy(_ busy: Bool) {
        deleteRowButton.isEnabled = !busy
        BearyMotion.animateAlpha(deleteRowButton, to: busy ? 0.6 : 1)
        if busy { deleteSpinner.startSpinning() } else { deleteSpinner.stopSpinning() }
    }
}
