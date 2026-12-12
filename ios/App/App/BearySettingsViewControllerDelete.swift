import UIKit

// O-2 拆分：注销账户（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    // MARK: - 注销账户（一次确认，立即删除，2026-12-09 Li 定）

    @objc func deleteButtonTapped() {
        guard !isDeleting else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("account.delete_confirm_title", comment: ""), message: NSLocalizedString("account.delete_confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("account.delete.confirm_delete", comment: ""), style: .destructive, handler: { [weak self] in
                self?.confirmDeleteAccount()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    func confirmDeleteAccount() {
        isDeleting = true
        setDeleteBusy(true)
        // 第八轮审计 01：注销成功回调验证发起时身份——只拦切换入口不够，
        // 1.2 秒提示窗口内仍可能切号；onAccountDeleted 清的是当时当前账号，
        // 失配时放弃清理、只复位。代次只在登录/切号/退出/401 清态时推进，
        // 同一登录态内日常 /me 成功不推进，不会误判。
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestEpoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.requestAccountDelete() { [weak self] result in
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
                    // 本地清理同步先行（opt-B21）：先落待清理标记、立即清
                    // 本机该账号数据、清完删标记；1.2 秒窗口内杀 App 也不
                    // 残留，清理中途被杀则冷启动按标记补清。onAccountDeleted
                    // 仍在 1.2 秒后走（清 cookie/退出/关页，重复清为空操作）。
                    if let accountId = requestAccountId {
                        SessionManager.shared.markPendingAccountDeletion(accountId: accountId)
                        SessionManager.shared.clearLocalDataForDeletedAccount(accountId: accountId)
                        SessionManager.shared.clearPendingAccountDeletion()
                    }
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
                    if case .server(let code, _) = error, code == "admin_cannot_delete" {
                        self.showToast(message: NSLocalizedString("account.delete.admin_cannot_delete", comment: ""))
                        return
                    }
                    self.showToast(message: NSLocalizedString("settings.account_delete.failed", comment: ""))
                }
            }
        }
    }
}
