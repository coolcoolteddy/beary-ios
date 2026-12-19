import UIKit

// ===== 日记 ••• 菜单共用 builder（2026-12-11 Li 定）=====
// 时间线卡片 ••• 与详情页 ••• 是同一份菜单：两边行数内容完全一样，
// 都调 BearyDiaryMoreMenu.actions，不按页面开关行。
// 8 行 5 组（2026-12-14 Li 定语义版）：[编辑内容]／[置顶、收藏]／
// [保存为图片、快照]／[暗格、上锁]／[删除]，危险单独最后。
// 各行回调由调用方给；回调为 nil 的行不显示（上锁两边都没接线、行开关
// 留着等上锁支；保存为图片详情页已接（#3213 已合入 main），时间线未接）。
// 暗格行按状态写移入／移出暗格（2026-12-13 Li 定，不再叫隐私）：
// 未进暗格点开即选同步范围，已在暗格移出或改同步范围；编辑页无开关。
// 文案统一成「编辑内容」（2026-12-10 卡片菜单定版用语；详情页原「编辑」
// 随本次收敛过来）；暗格行标题按状态走 diary.archive／vault.move_out。
// 图标：全部官方手绘包，行首 21pt（BearyConfirmSheet.Action.iconName
// 现成路子）：置顶 icon_pin、收藏 icon_bookmark(_fill)、编辑内容
// icon_edit、快照 icon_history（icon_camera 专表编辑器拍照，2026-12-19 换避撞义）、暗格 icon_archive（与抽屉盒子统一）、上锁行图标表状态
// （已上锁 icon_lock 关着、未上锁 icon_lock_open 开着，2026-12-13 Li 定）、
// 保存为图片 icon_image、删除 icon_trash。
// 收藏图标按态着色：已收藏实心＋bookmarkGold（2026-11-21 Li 定收藏选中金），
// 未收藏空心＋ink 不着色（见 BearyBookmarkStore.menuAction）。
// 置顶图标按态着色：已置顶 deepOrangeText（同卡片置顶标识色），未置顶 ink
// 不着色——图标表状态，不只靠行文案。
// 上锁行（日记上锁支 fix/diary-lock-faceid 接线用）：onLockToggle 为 nil 时
// 不显示；该支合入后把它的上锁／取消上锁回调与 isLocked 接进来，
// 不要另拼一份菜单；行文案走 diary.lock／diary.unlock（本支新建 key，
// 该支复用，不要另建）。
// 保存为图片行：onSaveAsImage 为 nil 时不显示；详情页已接
// presentShareImageOptions（#3213 已合入 main），时间线未接、接时走同一
// 回调，不要另拼一份菜单；行文案走 diary.save_image。

enum BearyDiaryMoreMenu {

    struct Config {
        /// 置顶行：onPinToggle 为 nil 时不显示。
        var onPinToggle: (() -> Void)?
        /// 编辑内容回调。
        var onEdit: (() -> Void)?
        /// 快照行：showSnapshot 为 false 时不显示
        /// （暗格篇照常用快照，2026-12-10 Li 定，调用方传 true）。
        var showSnapshot: Bool = false
        var onSnapshot: (() -> Void)?
        /// 进暗格页（移入选同步范围／移出／改同步范围）。
        var onVaultSheet: (() -> Void)?
        /// 上锁行（日记上锁支接线用）：onLockToggle 为 nil 时不显示；
        /// isLocked 为 true 时显「取消上锁」＋ icon_lock（关着的锁，表状态），
        /// 否则显「上锁」＋ icon_lock_open（开着的锁）。
        var isLocked: Bool = false
        var onLockToggle: (() -> Void)?
        /// 保存为图片行（详情页已接，时间线未接）：onSaveAsImage 为 nil 时不显示。
        var onSaveAsImage: (() -> Void)?
        /// 删除回调。
        var onDelete: (() -> Void)?
    }

    /// 按 Config 拼出 ••• 菜单分组（2026-12-14 Li 定 5 组语义版）：
    /// [编辑内容]／[置顶、收藏]／[保存为图片、快照]／[移入暗格、上锁]／
    /// [删除]，危险单独最后；回调为 nil 的行不显示、空组滤掉。
    /// 收藏行直接复用 BearyBookmarkStore.menuAction（两页早已共用同一份）。
    static func groupedActions(for entry: Entry, in viewController: UIViewController, config: Config) -> [[BearyConfirmSheet.Action]] {
        var editGroup: [BearyConfirmSheet.Action] = []
        if let onEdit = config.onEdit {
            editGroup.append(BearyConfirmSheet.Action(title: NSLocalizedString("diary.edit_content", comment: ""), style: .default, handler: onEdit, iconName: "icon_edit"))
        }
        var stateGroup: [BearyConfirmSheet.Action] = []
        if let onPinToggle = config.onPinToggle {
            stateGroup.append(BearyConfirmSheet.Action(title: NSLocalizedString(entry.isPinned ? "diary.unpin" : "diary.pin", comment: ""), style: .default, handler: onPinToggle, iconName: "icon_pin", iconTintColor: entry.isPinned ? BearyColors.deepOrangeText : nil))
        }
        stateGroup.append(BearyBookmarkStore.menuAction(for: entry, in: viewController))
        var exportGroup: [BearyConfirmSheet.Action] = []
        if let onSaveAsImage = config.onSaveAsImage {
            exportGroup.append(BearyConfirmSheet.Action(title: NSLocalizedString("diary.save_image", comment: ""), style: .default, handler: onSaveAsImage, iconName: "icon_image"))
        }
        if config.showSnapshot, let onSnapshot = config.onSnapshot {
            exportGroup.append(BearyConfirmSheet.Action(title: NSLocalizedString("snapshot_list.title", comment: ""), style: .default, handler: onSnapshot, iconName: "icon_history"))
        }
        var privacyGroup: [BearyConfirmSheet.Action] = []
        if let onVaultSheet = config.onVaultSheet {
            privacyGroup.append(BearyConfirmSheet.Action(title: NSLocalizedString(entry.isArchived ? "vault.move_out" : "diary.archive", comment: ""), style: .default, handler: onVaultSheet, iconName: "icon_archive"))
        }
        if let onLockToggle = config.onLockToggle {
            privacyGroup.append(BearyConfirmSheet.Action(title: NSLocalizedString(config.isLocked ? "diary.unlock" : "diary.lock", comment: ""), style: .default, handler: onLockToggle, iconName: config.isLocked ? "icon_lock" : "icon_lock_open"))
        }
        var deleteGroup: [BearyConfirmSheet.Action] = []
        if let onDelete = config.onDelete {
            deleteGroup.append(BearyConfirmSheet.Action(title: NSLocalizedString("diary.delete", comment: ""), style: .destructive, handler: onDelete, iconName: "icon_trash"))
        }
        return [editGroup, stateGroup, exportGroup, privacyGroup, deleteGroup].filter { !$0.isEmpty }
    }

    /// 摊平版（兼容旧调用方；新调用走 groupedActions＋showGrouped）。
    static func actions(for entry: Entry, in viewController: UIViewController, config: Config) -> [BearyConfirmSheet.Action] {
        groupedActions(for: entry, in: viewController, config: config).flatMap { $0 }
    }
}
