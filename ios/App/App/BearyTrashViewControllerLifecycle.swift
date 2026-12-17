import UIKit

// O-2 拆分：生命周期内非 override 方法（自 BearyTrashViewController.swift 纯搬移，零行为变化）

extension BearyTrashViewController {

    /// 列宽直派：仅 iPad 且宽 ≥821 取 600 居中、其余取全宽减 32（两侧各 16），与旧口径一致。
    /// 95 包实证：@750 协商宽 + 上限开关在加载态（无列表行撑宽）仍退化成内容拟合宽
    /// （列约 92pt、说明文案被截断），故改必需约束，协商余地清零。
    func updateColumnWidth() {
        guard let widthConstraint = trashColWidthConstraint else { return }
        let boundsWidth = view.bounds.width
        guard boundsWidth > 0 else { return }
        let constant = BearyDesktop.columnWidthConstant(boundsWidth: boundsWidth)
        if widthConstraint.constant != constant {
            widthConstraint.constant = constant
        }
    }

    /// 第六轮 03：账号切换时立即清空当前 UI、作废在途结果。
    /// 旧号回收站行不得残留到新号眼前；在途旧号请求回包已由切号时
    /// bump 的 authEpoch 代次丢弃（各加载回调的 isStaleTrashRequest 门）。
    /// 切号时容器不关回收站 modal，故本页当场为新身份重拉；已退出登录
    /// 时只显“请先登录”空态，不弹登录门（不替新身份做登录决定）。
    /// 在途确认框（彻底删除）一并收掉：框内标识属于旧号，切号后确认
    /// 会对着新号发旧号条目请求，宁可让用户重进再点。
    @objc func handleUserChanged() {
        if presentedViewController != nil {
            dismiss(animated: false, completion: nil)
        }
        trashDraggingRow = nil
        trashItems = []
        trashHasMore = false
        trashShowingLocalSnapshot = false
        trashSnapshotSavedAt = nil
        trashFirstLoadFailed = false
        trashLoginEmpty = false
        trashLoadMoreFailed = false
        trashLoadMoreSilentRetried = false
        trashLoading = false
        trashLoadingMore = false
        trashSilentRefreshing = false
        trashBucketLoading = false
        trashBucketPresent = false
        trashSilentRefreshStartSequence = nil
        trashRemovedDuringSilentRefresh.removeAll()
        trashSilentRefreshDeferred = false
        updateTrashFooter()
        loadMoreRetryWrap.isHidden = true
        updateListRowsIncrementally()
        if SessionManager.shared.currentUser?.id != nil {
            loadFirstPage()
        } else {
            // 本地免登：从未登录过时不显登录空态，走正常空态；会话过期时保留登录空态。
            trashLoginEmpty = SessionManager.shared.hasPriorSession
            renderStateViews()
        }
    }
}
