import UIKit

// O-2 拆分：权限重算与过滤（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

extension BearyProfilePhotosViewController {

    @objc func emptyRetryButtonTapped() {
        retryNextPage()
    }

    @objc func handlePermissionsMayHaveChanged() {
        revalidatePermissions()
    }

    /// 第七轮审计 08：权限重验——own 按当前登录账号同步重算（作者 id 与
    /// 当前账号一致才是本人，未登录即非本人）；本地版无关注关系，互关态
    /// 恒为非互关，不拉 /friends/state，直接按同步重算后的 own 值重滤。
    func revalidatePermissions() {
        let viewerId = SessionManager.shared.currentUser?.id
        if let authorId = authorIdValue {
            ownProfileValue = (viewerId != nil && authorId == viewerId)
        }
        // 未登录时互关态直接按非互关重滤（游客只看公开篇）；本人页／
        // 无作者 id 时只按同步重算后的 own 值重滤。
        if viewerId == nil { mutualFriendValue = false }
        applyPermissionsFilter()
    }


    /// 按当前权限值重滤已加载内容：丢掉查看资格的照片立即消失（仅重算
    /// photosValue，diaryEntriesValue 保留全量——互关恢复后重滤即回，
    /// 不用重新拉网）。过滤结果有变且灯箱正开着时关掉灯箱：灯箱按打开时
    /// 的快照导航，“查看日记”再按旧下标取 photosValue 会串到别篇。
    func applyPermissionsFilter() {
        // r26-#2：重滤重建同样只认已拉日记，游标未覆盖的快照照片保留。
        let refiltered = mergeUncoveredCachedPhotos(
            BearyProfileViewController.profilePhotoItems(from: diaryEntriesValue, isOwnProfile: ownProfileValue, isMutualFriend: mutualFriendValue),
            fetchedEntries: diaryEntriesValue,
            hasMore: photosHasMore
        )
        guard refiltered.map({ $0.imageKey }) != photosValue.map({ $0.imageKey }) else { return }
        // 分页失败态转空态失败态：重滤把照片滤空时，尾部重试节随隐藏的
        // 网格一起看不见、空态又只认 photosEmptyLoadFailed——不转会让
        // “加载中…”卡死且无重试入口；两态须在 reloadData 之前一起转，
        // 让数据源只报 1 节、空态现出重试按钮；重试走空态入口、不删节。
        // 与 #1243 的重滤同款。
        if refiltered.isEmpty, photosPageLoadFailed {
            photosPageLoadFailed = false
            photosEmptyLoadFailed = true
        }
        photosValue = refiltered
        collectionView.reloadData()
        updateTitleAndEmpty()
        if presentedViewController is BearyEntryImageViewerViewController {
            presentedViewController?.dismiss(animated: BearyMotion.animated(true), completion: nil)
        }
    }

    @objc func handleForegroundRefilter() {
        refilterPhotosForCurrentVisibility()
    }

    /// r24-#2：身份已变——先隐藏旧照片（清空模型并刷新、显加载态），再按
    /// 新身份重算权限（本人／互关）并从首拉取照片列表；旧身份在途请求凭
    /// 代次丢弃。常规路径下切号前本页 modal 已关，本处是缺口兜底。
    func refreshPhotosForViewerChange(currentViewerId: Int?) {
        viewerIdAtOpen = currentViewerId
        photosGeneration += 1
        let generation = photosGeneration
        ownProfileValue = (currentViewerId != nil && currentViewerId == authorIdValue)
        mutualFriendValue = false
        diaryEntriesValue = []
        photosValue = []
        // r26-#2：切号即清待确认的快照照片与缓存态，旧身份的快照不
        // 得合并进新身份的页面。
        pendingCachedPhotos = []
        photosFromCache = false
        photosRefreshFailed = false
        photosHasMore = false
        photosFetching = false
        photosPageLoadFailed = false
        photosFooterLoadingShown = false
        photosSilentRetried = false
        // 合入时补：03 空态失败态也是旧账号的残留状态，切号即清，否则重拉
        // 期间空态会把旧失败画出来（分支基线早于 03，未处理此旗）。
        photosEmptyLoadFailed = false
        isReloadingPhotos = true
        collectionView.reloadData()
        updateTitleAndEmpty()
        guard let authorId = authorIdValue else {
            isReloadingPhotos = false
            updateTitleAndEmpty()
            return
        }
        guard !ownProfileValue, currentViewerId != nil else {
            // 本人或游客：互关态即 false（本人不看互关，游客无关系），直接首拉。
            reloadPhotosFirstPage(authorId: authorId, generation: generation)
            return
        }
        // 他人页＋已登录：本地版无关注关系，不拉互关态（互关恒为 false，
        // 见上 mutualFriendValue = false），直接首拉，只拉公开篇。
        reloadPhotosFirstPage(authorId: authorId, generation: generation)
    }
}
