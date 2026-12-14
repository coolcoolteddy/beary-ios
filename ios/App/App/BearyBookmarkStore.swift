import UIKit

// ===== 本地收藏（书签，2026-12-10 Li 定）=====
// 收藏是书签，不是星标：点按给这篇日记加书签（收藏这篇日记），再点取消收藏。
// 星标只用于快照（星标快照长期保留），与收藏是两回事。
// 存储：纯本地 UserDefaults，按账号分桶（key beary.v2.bookmarks.<accountId>，
// 未登录游客用 -1 桶，与 BearyEntrySyncStore.accountDir(-1) 游客桶一致）；
// 值 [entryId: bookmarkedAt 毫秒]，收藏列表按收藏时间倒序排。
// 不走服务端；随 iCloud 与局域网同步（同步状态在 BearyBookmarkSyncStore，
// 见 BearySyncTransport.swift——测试 target 编 BearyEntrySync／BearyLANSync
// 但不编本文件，同步读写须走双 target 可见的符号）。
// 只留本机的日记不产生同步内容——其收藏不出本机；暗格的日记正常同步
// （收藏记录只含 entryId＋时间，不含日记内容）。
// 变更发 .bearyBookmarksChanged 通知，收藏列表据此重读。

enum BearyBookmarkStore {

    /// 当前账号 id（未登录游客为 -1，与本地同步桶一致）。
    static var accountId: Int {
        SessionManager.shared.currentUser?.id ?? -1
    }

    private static func key(accountId: Int) -> String {
        BearyBookmarkSyncStore.key(accountId: accountId)
    }

    /// 该账号的收藏表（entryId -> 收藏时间毫秒）。
    static func bookmarks(accountId: Int? = nil) -> [String: Int] {
        BearyBookmarkSyncStore.bookmarks(accountId: accountId ?? Self.accountId)
    }

    static func isBookmarked(entryId: String, accountId: Int? = nil) -> Bool {
        guard !entryId.isEmpty else { return false }
        return bookmarks(accountId: accountId)[entryId] != nil
    }

    /// 切收藏态（已收藏则取消，未收藏则收藏），返回切后是否已收藏。
    /// 取消时在墓碑表记一条（取消时间毫秒）：对端若还留着旧的收藏，
    /// 墓碑的 LWW 能把它压下去；重新收藏时清墓碑。
    @discardableResult
    static func toggle(entryId: String, accountId: Int? = nil) -> Bool {
        guard !entryId.isEmpty else { return false }
        let bookmarked = BearyBookmarkSyncStore.toggle(entryId: entryId, accountId: accountId ?? Self.accountId)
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
    /// 着色：已收藏实心＋bookmarkGold（2026-11-21 Li 定收藏选中金），
    /// 未收藏空心＋ink 不着色（iconTintColor 传 nil，随行字色）。
    static func menuAction(for entry: Entry, in viewController: UIViewController) -> BearyConfirmSheet.Action {
        guard let entryId = entry.id, !entryId.isEmpty else {
            return BearyConfirmSheet.Action(title: NSLocalizedString("timeline.foot.bookmark", comment: ""), style: .default, isEnabled: false, iconName: "icon_bookmark")
        }
        let bookmarked = isBookmarked(entryId: entryId)
        return BearyConfirmSheet.Action(
            title: NSLocalizedString(bookmarked ? "timeline.foot.unbookmark" : "timeline.foot.bookmark", comment: ""),
            style: .default,
            handler: { [weak viewController] in
                guard let viewController = viewController else { return }
                // MCP 止血：收藏强制先落本地——篇只在服务端库时先把
                // 显示版落成本地副本再记收藏，收藏列表读本地才看
                // 得到；落本地失败不记收藏、不谎报成功。取消收藏
                // 不落副本。
                if !bookmarked,
                   !BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: accountId, entry: entry) {
                    BearyToast.show(in: viewController.view, message: NSLocalizedString("composer.save_failed_retry", comment: ""))
                    return
                }
                let nowBookmarked = toggle(entryId: entryId)
                // 收藏切换 selection（Li 2026-12-13 22:26）：toggle 落地后才震。
                BearyHaptics.selection()
                BearyToast.show(in: viewController.view, message: NSLocalizedString(nowBookmarked ? "timeline.foot.bookmarked" : "timeline.foot.unbookmarked", comment: ""))
            },
            iconName: bookmarked ? "icon_bookmark_fill" : "icon_bookmark",
            iconTintColor: bookmarked ? BearyColors.bookmarkGold : nil
        )
    }
}
