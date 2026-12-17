import UIKit

// O-2 拆分：首屏加载与刷新（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

extension BearyProfilePhotosViewController {

    /// r24-#2：按新身份从首拉取照片（Profile 页首拉同款：
    /// fetchEntries(scope: .author, limit: 50)，不带 before 游标）。
    func reloadPhotosFirstPage(authorId: Int, generation: Int) {
        // 本地先出（本地化批3 B）：本人照片先本地聚合（本地条目
        // 图片，含 key-only 旧图引用），不被服务器挡；非 Beary
        // 云路线纯走本地、0 请求（照片是日记数据，非云路线禁
        // 直连服务器拉），失败态不出现。云路线才后台回填合并。
        if ownProfileValue {
            let local = BearyDiaryBookStore.localEntries(accountId: authorId)
                .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            if !local.isEmpty {
                diaryEntriesValue = local
                photosValue = BearyProfileViewController.profilePhotoItems(
                    from: local, isOwnProfile: true, isMutualFriend: mutualFriendValue)
                photosEmptyLoadFailed = false
                photosPageLoadFailed = false
                photosFromCache = false
                photosFreshConfirmed = true
                photosRefreshFailed = false
                BearyMotion.crossfade(collectionView) { self.collectionView.reloadData() }
                updateTitleAndEmpty()
                updatePhotosStatusLabel()
            }
            if !BearySyncRouter.allowsBearyServerSync(accountId: authorId) {
                photosHasMore = false
                photosFetching = false
                isReloadingPhotos = false
                if local.isEmpty {
                    photosEmptyLoadFailed = false
                    updateTitleAndEmpty()
                }
                return
            }
        }
        photosHasMore = true
        photosFetching = true
        BearyAPI.shared.fetchEntries(scope: .author(authorId), limit: 50) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self, generation == strongSelf.photosGeneration else { return }
                strongSelf.photosFetching = false
                strongSelf.isReloadingPhotos = false
                switch result {
                case .success(let listValue):
                    var fresh = listValue.entries ?? []
                    // 本人回填合并：本地版胜（本地独有字段/未同步
                    // 编辑只在本地），服务端只补本地没有的篇。
                    if strongSelf.ownProfileValue {
                        let localById = Dictionary(
                            strongSelf.diaryEntriesValue.compactMap { e in e.id.map { ($0, e) } },
                            uniquingKeysWith: { first, _ in first })
                        fresh = fresh.map { e in e.id.flatMap { localById[$0] } ?? e }
                        let freshIds = Set(fresh.compactMap { $0.id })
                        fresh += strongSelf.diaryEntriesValue.filter {
                            $0.id.map { !freshIds.contains($0) } ?? false
                        }
                        fresh.sort { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
                    }
                    strongSelf.photosHasMore = fresh.count >= 50
                    strongSelf.diaryEntriesValue = fresh
                    strongSelf.photosValue = BearyProfileViewController.profilePhotoItems(from: fresh, isOwnProfile: strongSelf.ownProfileValue, isMutualFriend: strongSelf.mutualFriendValue)
                    strongSelf.photosPageLoadFailed = false
                    // 合入时补：首拉成功即新回包确认——同 fetchNextPageIfNeeded
                    // 成功分支，清 03 空态失败态与 r17-C6 快照态（分支基线早于
                    // 这两处，未处理；不清则旧快照提示行会贴在新账号新数据上）。
                    strongSelf.photosEmptyLoadFailed = false
                    strongSelf.photosFromCache = false
                    strongSelf.photosFreshConfirmed = true
                    strongSelf.photosRefreshFailed = false
                    BearyMotion.crossfade(strongSelf.collectionView) { strongSelf.collectionView.reloadData() }
                    strongSelf.updateTitleAndEmpty()
                    strongSelf.updatePhotosStatusLabel()
                    strongSelf.fetchMoreWhileEmptyIfNeeded()
                case .failure:
                    // 本人本地已有照片：服务器失败不弹错、不进失败
                    // 态，本地照片照常看（本地化批3 B）。
                    if strongSelf.ownProfileValue, !strongSelf.photosValue.isEmpty {
                        strongSelf.updateTitleAndEmpty()
                        return
                    }
                    BearyToast.show(in: strongSelf.view, message: NSLocalizedString("photowall.load_failed", comment: ""))
                    // 合入时改：首拉失败时照片为空，尾部重试节插进隐藏的网格里
                    // 看不见，改走 03 同款空态重试按钮（photosEmptyLoadFailed）；
                    // 分支原样无条件插节，在现行主线下会“加载中…”卡死且无重试入口。
                    if strongSelf.photosValue.isEmpty {
                        strongSelf.photosEmptyLoadFailed = true
                    } else if !strongSelf.photosPageLoadFailed {
                        strongSelf.photosPageLoadFailed = true
                        strongSelf.collectionView.insertSections(IndexSet(integer: strongSelf.photosRetrySectionIndex))
                    }
                    strongSelf.updateTitleAndEmpty()
                }
            }
        }
    }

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

    /// 第 22 轮 B5：按实时互关态与公开态重滤（回前台／关系变化／
    /// 续拉后触发）；照片集合无变化时不 reload、不碰滚动位置。
    /// 同步撤下灯箱里已失效的照片（灯箱持有的照片数组是打开时的快照）。
    func refilterPhotosForCurrentVisibility() {
        let oldKeys = photosValue.map { $0.imageKey }
        // r26-#2：重滤重建同样只认已拉日记，游标未覆盖的快照照片保留。
        let freshPhotos = mergeUncoveredCachedPhotos(
            BearyProfileViewController.profilePhotoItems(from: diaryEntriesValue, isOwnProfile: ownProfileValue, isMutualFriend: currentMutualFriend),
            fetchedEntries: diaryEntriesValue,
            hasMore: photosHasMore
        )
        let freshKeys = freshPhotos.map { $0.imageKey }
        guard freshKeys != oldKeys else {
            return
        }
        // 分页失败态转空态失败态：重滤把照片滤空时，尾部重试节随隐藏的
        // 网格一起看不见、空态又只认 photosEmptyLoadFailed——不转会让
        // “加载中…”卡死且无重试入口；两态须在 reloadData 之前一起转，
        // 让数据源只报 1 节、空态现出重试按钮；重试走空态入口、不删节。
        if freshPhotos.isEmpty, photosPageLoadFailed {
            photosPageLoadFailed = false
            photosEmptyLoadFailed = true
        }
        photosValue = freshPhotos
        let removedKeys = Set(oldKeys).subtracting(freshKeys)
        // 有照片被滤掉（可见性收回）必须瞬时撤下不淡出；纯新增才交叉淡入。
        if removedKeys.isEmpty {
            BearyMotion.crossfade(collectionView) { self.collectionView.reloadData() }
        } else {
            collectionView.reloadData()
        }
        updateTitleAndEmpty()
        if !removedKeys.isEmpty {
            presentedViewer?.pruneImageKeys(removedKeys)
        }
        // 重滤把照片滤空且仍有下一页时，网格已隐藏、尾部单元格触发不了
        // 分页，不主动续拉会一直停在加载占位；本函数内有 isEmpty 守门，
        // 照片未空时是空操作。
        fetchMoreWhileEmptyIfNeeded()
    }

    /// 详情扇入后按日记重算照片索引：签名变了才 reload（签名不变不碰，
    /// 不动滚动位置）；视图未加载时只改模型。
    func refreshPhotosFromDiaryEntriesIfChanged() {
        let freshPhotos = BearyProfileViewController.profilePhotoItems(from: diaryEntriesValue, isOwnProfile: ownProfileValue, isMutualFriend: currentMutualFriend)
        guard photosSignature(freshPhotos) != photosSignature(photosValue) else { return }
        photosValue = freshPhotos
        guard isViewLoaded else { return }
        BearyMotion.crossfade(collectionView) { self.collectionView.reloadData() }
        updateTitleAndEmpty()
    }
}
