import UIKit

// ===== 本地收藏（书签，2026-12-10 Li 定）=====
// 收藏是书签，不是星标：点按给这篇日记加书签（收藏这篇日记），再点取消收藏。
// 星标只用于快照（星标快照长期保留），与收藏是两回事。
// 存储：纯本地 UserDefaults，按账号分桶（key beary.v2.bookmarks.<accountId>，
// 未登录游客用 -1 桶，与 BearyEntrySyncStore.accountDir(-1) 游客桶一致）；
// 值 [entryId: bookmarkedAt 毫秒]，收藏列表按收藏时间倒序排。
// 不走服务端、不进 iCloud 同步；服务端无 bookmarkedByMe 字段。
// 变更发 .bearyBookmarksChanged 通知，收藏列表据此重读。

enum BearyBookmarkStore {

    /// 当前账号 id（未登录游客为 -1，与本地同步桶一致）。
    static var accountId: Int {
        SessionManager.shared.currentUser?.id ?? -1
    }

    private static func key(accountId: Int) -> String {
        "beary.v2.bookmarks.\(accountId)"
    }

    /// 该账号的收藏表（entryId -> 收藏时间毫秒）。
    static func bookmarks(accountId: Int? = nil) -> [String: Int] {
        let id = accountId ?? Self.accountId
        return UserDefaults.standard.dictionary(forKey: key(accountId: id)) as? [String: Int] ?? [:]
    }

    static func isBookmarked(entryId: String, accountId: Int? = nil) -> Bool {
        guard !entryId.isEmpty else { return false }
        return bookmarks(accountId: accountId)[entryId] != nil
    }

    /// 切收藏态（已收藏则取消，未收藏则收藏），返回切后是否已收藏。
    @discardableResult
    static func toggle(entryId: String, accountId: Int? = nil) -> Bool {
        guard !entryId.isEmpty else { return false }
        let id = accountId ?? Self.accountId
        var table = bookmarks(accountId: id)
        let bookmarked: Bool
        if table[entryId] != nil {
            table.removeValue(forKey: entryId)
            bookmarked = false
        } else {
            table[entryId] = Int(Date().timeIntervalSince1970 * 1000)
            bookmarked = true
        }
        UserDefaults.standard.set(table, forKey: key(accountId: id))
        NotificationCenter.default.post(name: .bearyBookmarksChanged, object: nil)
        return bookmarked
    }

    /// 按收藏时间倒序的 entryId 列表（收藏列表用）。
    static func bookmarkedEntryIds(accountId: Int? = nil) -> [String] {
        bookmarks(accountId: accountId)
            .sorted { $0.value > $1.value }
            .map { $0.key }
    }

    /// 三处 ••• 菜单共用的收藏项：标题按当前态取「收藏」／「取消收藏」，
    /// 图标书签空心／实心；点按切 store、按结果 toast。
    static func menuAction(for entry: Entry, in viewController: UIViewController) -> BearyConfirmSheet.Action {
        guard let entryId = entry.id, !entryId.isEmpty else {
            return BearyConfirmSheet.Action(title: NSLocalizedString("timeline.foot.bookmark", comment: ""), style: .default, isEnabled: false)
        }
        let bookmarked = isBookmarked(entryId: entryId)
        return BearyConfirmSheet.Action(
            title: NSLocalizedString(bookmarked ? "timeline.foot.unbookmark" : "timeline.foot.bookmark", comment: ""),
            style: .default,
            handler: { [weak viewController] in
                guard let viewController = viewController else { return }
                let nowBookmarked = toggle(entryId: entryId)
                BearyToast.show(in: viewController.view, message: NSLocalizedString(nowBookmarked ? "timeline.foot.bookmarked" : "timeline.foot.unbookmarked", comment: ""))
            },
            iconName: bookmarked ? "icon_bookmark_fill" : "icon_bookmark"
        )
    }
}
