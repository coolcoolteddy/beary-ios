import UIKit

// O-2 拆分：照片项 BearyProfilePhotoItem（自 BearyProfileViewController.swift 纯搬移，零行为变化）


// MARK: - 个人主页

/// 批 C 照片项：所属日记 + 图 key（灯箱“查看日记”凭 entry 回详情）。
struct BearyProfilePhotoItem {
    var entry: Entry
    var imageKey: String
}
