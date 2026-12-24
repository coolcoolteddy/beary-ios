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

    // MARK: - 整句 toast／错误／空态文案（2026-11-22 Li 定收口）
    // 同一整句散在多文件各写一份，改一处漏一处；此处单点定义，调用点只引 key。
    // 不收：短词按钮文案（重试／返回／关闭／删除／取消）；displayTitle 的
    // fallback（“无标题日记”vs“一篇日记”，按 fix/display-title-shared 收）；
    // 错误码映射表里三句（“正文最多 2000 字”等，按 fix/error-message-table-shared 收）。
    /// 引用的日记已删除。
    static var quotedEntryDeleted: String { NSLocalizedString("repeated.quoted_entry_deleted", comment: "") }
    /// 请先登录。
    static var loginRequired: String { NSLocalizedString("repeated.login_required", comment: "") }
    /// 操作失败，请重试。
    static var operationFailedRetry: String { NSLocalizedString("common.operation_failed_retry", comment: "") }
    /// 操作太频繁，请稍后再试。
    static var tooFrequentRetryLater: String { NSLocalizedString("repeated.too_frequent_retry_later", comment: "") }
    /// 登录已过期，请重新登录。
    static var sessionExpiredRelogin: String { NSLocalizedString("repeated.session_expired_relogin", comment: "") }
    /// 删除失败，请重试。
    static var deleteFailedRetry: String { NSLocalizedString("repeated.delete_failed_retry", comment: "") }
    /// 加载中。
    static var loading: String { NSLocalizedString("repeated.loading", comment: "") }
    /// 发布中。
    static var publishing: String { NSLocalizedString("repeated.publishing", comment: "") }
    /// 保存中（与 publishing 配对）。
    static var saving: String { NSLocalizedString("repeated.saving", comment: "") }
    /// 空态：还没有收藏的日记。
    static var emptyNoSavedEntries: String { NSLocalizedString("repeated.empty.no_saved_entries", comment: "") }
}
