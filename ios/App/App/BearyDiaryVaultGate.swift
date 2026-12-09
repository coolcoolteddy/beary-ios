import Foundation

// ===== 暗格验证门（2026-12-09 暗格）=====
// 暗格所有入口走同一道门：App 锁同款 LAContext（BearyAppLockSettings.evaluate），
// 生物识别或设备密码均可，取消／失败返回 false、无跳过。
// 入口：抽屉暗格行（经 presentArchived）、回收站里已删除暗格日记的「查看日记」。
// 切后台回来重新判断：暗格列表页与暗格日记详情页在 willResignActive 时自行关闭，
// 回来须重新走这道门（见 BearyArchivedViewController / BearyDetailViewController）。
// 通知／小组件目前没有暗格入口；将来加入口时同样走这里，不另起判断。

enum BearyDiaryVaultGate {

    /// 请求开暗格：验证通过调 completion(true)，取消／失败调 completion(false)。
    static func requestAccess(completion: @escaping (Bool) -> Void) {
        BearyAppLockSettings.evaluate(
            reason: NSLocalizedString("vault.unlock.reason", comment: ""),
            completion: completion)
    }
}
