import UIKit

// O-2 拆分：关闭/重试/登录/退出（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    // MARK: - 动作

    @objc func closeButtonTapped() {
        onClose?()
    }

    func retryButtonTapped() {
        loadAll()
    }

    @objc func editLocalProfile() {
        guard SessionManager.shared.isConfirmedLocalGuest else { return }
        onEditProfile?()
    }




    /// F8：退出登录（点按先弹确认，脚注文案入弹窗；确认后按下方乐观口径执行退出）。
    /// App 现有退出逻辑 = BearyAPI.logout + 清本地 cookie + 本地退出）。
    /// 乐观更新（退出登录失败不回滚）：点按即本地退出——成功分支的本地动作
    /// （清 cookie、清态、关设置页／弹登录页）原样提前到点按时执行，登出 POST
    /// 放后台跑；设备侧退出即最终态，服务端会话自行过期，想回来就重登。
    /// 后台 POST 的成败不改本地结论、不弹提示。
    @objc func logoutButtonTapped() {
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.logout_confirm_title", comment: ""), message: NSLocalizedString("settings.logout_confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.logout_confirm_title", comment: ""), style: .default) { [weak self] in
                guard let self = self else { return }
                // 第七轮审计 03：登出回包账号绑定——发起时捕获账号 ID＋authEpoch，
                // 回包先校验；已切号时只定向清发起账号，不碰当前号、不清 cookie、
                // 不关页/弹登录（本次退出对当前会话无事可做）。
                // 乐观退出把这道校验提前到点按时同步做：点按与清态之间没有异步
                // 间隙，会话不可能在中间切走；校验失败时沿旧口径只定向清发起账号。
                let accountId = SessionManager.shared.currentUser?.id
                let epoch = BearyAPI.shared.authEpoch
                // 登出队列（数据同步审阅 #8）：清本地态之前先把当前 token 抄进
                // 持久队列（signOutLocally 会删保管库项，事后抄不到）；本地 token
                // 无论如何丢弃，本次登出请求落定成功即撤条，失败留待下次启动／
                // 回前台按退避补发，服务端会话不再因一次失败就永远活着。
                var enqueued = false
                if let accountId = accountId, let token = SessionManager.shared.currentSessionToken(), !token.isEmpty {
                    BearyLogoutQueue.enqueue(userId: accountId, token: token)
                    enqueued = true
                }
                // 登出只走一条路：入队即试发、成功撤条、失败退避补发，
                // 不再另直发一次（双发时任一成功都可能撤掉另一枚
                // token 的条目）。只有抄不到 token、没入队时，才直发
                // 一次 cookie 登出兜底；成败不回滚、不提示。
                if !enqueued {
                    BearyAPI.shared.logout { _ in } // local-first: allow explicit logout when no token was queued
                }
                guard SessionManager.shared.isCurrentAuthSession(accountId: accountId, epoch: epoch) else {
                    if let accountId = accountId {
                        SessionManager.shared.purgeLocalState(forAccountId: accountId)
                    }
                    return
                }
                SessionManager.shared.clearLocalCookies()
                SessionManager.shared.signOutLocally()
                if let handler = self.onLoggedOut {
                    handler()
                } else {
                    self.onClose?()
                }
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel, handler: nil),
        ])
    }
}
