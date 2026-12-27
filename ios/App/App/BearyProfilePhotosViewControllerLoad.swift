import UIKit

// O-2 拆分：首屏加载与刷新（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

extension BearyProfilePhotosViewController {

    /// 116 数据填入动效：标题计数变化时交叉淡变（0.18s，新旧字
    /// 交叠淡入淡出，不动布局、不缩放弹一下）；同值不赋值不重播；减动效或
    /// 未进窗口时直设终值。audit20-A13：旧版先换字再 alpha 0→1 单向淡入，
    /// 旧数字没有淡出，改走 transitionCrossDissolve。
    func setTitleTextFaded(_ text: String) {
        guard topBarView.titleLabel.text != text else { return }
        guard !UIAccessibility.isReduceMotionEnabled, topBarView.titleLabel.window != nil else {
            topBarView.titleLabel.text = text
            topBarView.titleLabel.alpha = 1
            return
        }
        topBarView.titleLabel.alpha = 1
        UIView.transition(with: topBarView.titleLabel, duration: BearyMotion.micro, options: .transitionCrossDissolve, animations: {
            self.topBarView.titleLabel.text = text
        })
    }

    /// 空相册自动续拉：照片为空且仍有下一页时继续取页，直到出现照片或
    /// 确认无更多页才停在空态。零格时照片节 willDisplay 永不触发，空态下
    /// 只能由本入口驱动续拉；取页守门与 hasMore 翻转全复用 fetchNextPageIfNeeded
    ///（photosFetching 防重入、不足 50 条即无更多页），不另起循环。
    func fetchMoreWhileEmptyIfNeeded() {
        guard photosValue.isEmpty else { return }
        fetchNextPageIfNeeded()
    }

    func reloadPhotoGrid() {
        for case let cell as BearyProfilePhotoCell in collectionView.visibleCells { cell.discardPhoto() }
        collectionView.reloadData()
    }

    func refreshPhotosFromDiaryEntriesIfChanged() {
        guard photoSourceIsCurrent else { withdrawPhotos(); return }
        let old = presentation
        photosValue = BearyProfileViewController.profilePhotoItems(
            from: diaryEntriesValue, proof: photoSource?.proof,
            isOwnProfile: ownProfileValue, isMutualFriend: currentMutualFriend)
        let changed = old.pages != presentation.pages || old.sections != presentation.sections
        if changed, photosFetching { invalidatePhotoRequests() }
        if changed || presentedViewer?.hasMorePages != photosHasMore {
            presentedViewer?.syncProfilePages(presentation.pages, hasMorePages: photosHasMore)
        }
        guard isViewLoaded, changed else { return }
        if photosValue.isEmpty, photosPageLoadFailed {
            photosPageLoadFailed = false
            photosEmptyLoadFailed = true
        }
        photosFromCache = false
        photosFreshConfirmed = true
        photosRefreshFailed = false
        reloadPhotoGrid()
        updateTitleAndEmpty()
        updatePhotosStatusLabel()
        if ownProfileValue, !photosValue.isEmpty { savePhotosSnapshotIfNeeded() }
    }
}
