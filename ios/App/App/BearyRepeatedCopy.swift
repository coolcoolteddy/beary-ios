import Foundation

/// 共享文案表：全站重复整句文案的单点定义，调用点只引语义 key。
/// 文案本身是 Li 定的，不改字、只收口。
///
/// 本文件特意独立成文件（只做 NSLocalizedString 查表，无跨文件引用）：App target 与
/// BearyCoreTests target 都编它——测试包只编 22 个生产文件，
/// BearyNativeCommon.swift 不在其中，表放那边会让测试包里引用它的
/// BearyDiaryPin.swift 编不过（#2164 test 红实证）。以后往表里加条目
/// 不用改 target；但别往本文件加任何跨文件引用，保持零依赖。
/// 每条走 String Catalog：key 为 repeated.*，中文作 zh-Hans 值、英文为
/// agent 译法（非 Li 定版）；调用点只引表里的静态属性，不直接写 key。
enum BearyRepeatedCopy {
    /// 第十轮审计 dsh II-7：三句重复短句抽常量（各 4 处），文案本身不动，只收一处定义。
    /// 变基注：第四句“编辑（已超 15 分钟不可编辑）”的四处菜单项已随 main 的编辑永久可改
    /// （15 分钟门控删除）消失，该常量不再收录。
    /// 注释里的同形短句（盲盒 flow :11/:1314/:1566）不是字面量引用，不动。
    /// 盲盒今日已换过：占位＋Toast＋两处错误文案映射共 4 处。
    static let blindBoxAlreadySwappedToday = NSLocalizedString("repeated.blindbox.already_swapped_today", comment: "")
    /// 盲盒加载失败：两处错误文案映射的默认分支＋404 分支共 4 处。
    static let blindBoxLoadFailed = NSLocalizedString("repeated.blindbox.load_failed", comment: "")
    /// 公开失败且原日记恢复失败：详情／广场／个人页／时间线四处 Toast 共 4 处。
    static let publishFailedRestoreFailed = NSLocalizedString("repeated.publish.restore_failed", comment: "")

    // MARK: - 整句 toast／错误／空态文案（2026-11-22 Li 定收口）
    // 同一整句散在多文件各写一份，改一处漏一处；此处单点定义，调用点只引 key。
    // 不收：短词按钮文案（重试／返回／关闭／删除／取消）；displayTitle 的
    // fallback（“无标题日记”vs“一篇日记”，按 fix/display-title-shared 收）；
    // 错误码映射表里三句（“正文最多 2000 字”等，按 fix/error-message-table-shared 收）。
    /// 网络不稳定：盲盒／编辑器／广场／邀请／登录／九宫格／设置／SceneDelegate 共 13 处。
    static let networkUnstable = NSLocalizedString("repeated.network_unstable", comment: "")
    /// 引用的日记已删除：编辑器／详情／卡片／个人页／时间线共 13 处。
    static let quotedEntryDeleted = NSLocalizedString("repeated.quoted_entry_deleted", comment: "")
    /// 请先登录：置顶／编辑资料／广场／邀请／通知／个人页／设置／时间线／回收站／SceneDelegate 共 14 处。
    static let loginRequired = NSLocalizedString("repeated.login_required", comment: "")
    /// 操作失败：详情／广场／通知／个人页／设置子页／快照对比／快照列表／标签共 12 处。
    static let operationFailedRetry = NSLocalizedString("repeated.operation_failed_retry", comment: "")
    /// 操作太频繁：详情／置顶／广场／个人页／时间线／许愿墙共 11 处。
    static let tooFrequentRetryLater = NSLocalizedString("repeated.too_frequent_retry_later", comment: "")
    /// 登录已过期：盲盒／编辑资料／设置／SceneDelegate 共 8 处。
    static let sessionExpiredRelogin = NSLocalizedString("repeated.session_expired_relogin", comment: "")
    /// 原日记公开失败：编辑器／详情／广场／个人页／发布中心／时间线共 7 处。
    static let originalPublishFailedRetry = NSLocalizedString("repeated.original_publish_failed_retry", comment: "")
    /// 加载失败：盲盒／编辑资料／邀请／个人页／设置／标签／时间线共 7 处。
    static let loadFailedRetry = NSLocalizedString("repeated.load_failed_retry", comment: "")
    /// 删除失败：私信会话／草稿箱／表情选择器／通知／回收站／SceneDelegate 共 7 处。
    static let deleteFailedRetry = NSLocalizedString("repeated.delete_failed_retry", comment: "")
    /// 加载中：私信／地图／好友／邀请／Plus 页／个人页／设置子页／许愿墙共 13 处。
    static let loading = NSLocalizedString("repeated.loading", comment: "")
    /// 发布中：编辑器 11 处（含 6 处发布分支 toast 与 5 处保存中／发布中三元）＋草稿箱 3 处。
    static let publishing = NSLocalizedString("repeated.publishing", comment: "")
    /// 保存中：编辑器 busyTitle／toast／发布钮三元的另一分支（与 publishing 配对，共 5 处）。
    static let saving = NSLocalizedString("repeated.saving", comment: "")
    /// 空态：还没有公开的日记（广场 2 处、个人页 2 处）。
    static let emptyNoPublicEntries = NSLocalizedString("repeated.empty.no_public_entries", comment: "")
    /// 空态：还没有赞过的日记（编辑器引用面板 1 处、个人页 2 处）。
    static let emptyNoLikedEntries = NSLocalizedString("repeated.empty.no_liked_entries", comment: "")
    /// 空态：还没有收藏的日记（编辑器引用面板 1 处、个人页 2 处）。
    static let emptyNoSavedEntries = NSLocalizedString("repeated.empty.no_saved_entries", comment: "")
}
