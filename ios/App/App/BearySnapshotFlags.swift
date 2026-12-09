import UIKit

// O-2 拆分：C-P1-6 单旗灰度（自 BearySearchViewController.swift 纯搬移，零行为变化）

// MARK: - C-P1-6：搜索首屏磁盘快照（账号隔离桶模式）

/// C-P1-6 单旗灰度：UserDefaults 缺省 true；关掉即搜索不读不写快照、
/// 回收站不亮离线标注。无远控通道，先以本地开关占位。
enum BearySnapshotFlags {
    static var isDiskSnapshotEnabled: Bool {
        if let value = UserDefaults.standard.object(forKey: "beary.v2.c-p1-6.enabled") as? Bool {
            return value
        }
        return true
    }
}
