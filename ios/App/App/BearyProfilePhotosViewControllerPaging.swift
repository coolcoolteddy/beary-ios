import UIKit

// O-2 拆分：分页续拉与重试（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

extension BearyProfilePhotosViewController {

    func fetchNextPageIfNeeded(silentRetry: Bool = false) {
        // 04：失败后自动入口守门——失败态下 willDisplay 不再自动重拉，只留
        // 手动重试（尾部重试节 / 空态重试按钮）；点“重试”清掉失败态后才再拉。
        guard photosHasMore, !photosFetching, !photosPageLoadFailed, !photosEmptyLoadFailed, let authorId = authorIdValue else { return }
        // 体验检查第 11 项：游标取最后一条带日期（createdAt > 0）＋id 的
        // 日记——尾篇缺 createdAt 时不再静默停拉，改用更早的有日期篇作
        // 游标继续拉（去重守门防重复取回）；全无有日期篇时才停（无游标可取）。
        guard let cursorEntry = diaryEntriesValue.reversed().first(where: { ($0.createdAt ?? 0) > 0 && $0.id != nil }),
              let lastCreated = cursorEntry.createdAt, let lastId = cursorEntry.id else {
            photosHasMore = false
            return
        }
        // 静默重试复位：每批新翻页各一次；静默重拉本身（silentRetry）不复位，
        // 否则每次失败都复位、循环重拉。
        if !silentRetry {
            photosSilentRetried = false
        }
        photosFetching = true
        // 翻页在途脚部亮三点：willDisplay 里直接插节会撞布局，下一轮
        // 再插；回包已先到（photosFetching 复位）或照片为空时守门跳过。
        DispatchQueue.main.async { [weak self] in self?.insertPhotosLoadingFooterIfNeeded() }
        // r24-#2：代次快照——切号换代后本页旧分页回包在写回前丢弃，
        // 不得把旧账号的下一页追加进新身份的列表；photosFetching 也只由
        // 同代回包复位，不由过期回包乱改。
        let generation = photosGeneration
        BearyAPI.shared.fetchEntries(scope: .author(authorId), limit: 50, before: lastCreated, beforeId: lastId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self, generation == strongSelf.photosGeneration else { return }
                strongSelf.photosFetching = false
                switch result {
                case .success(let listValue):
                    let fresh = listValue.entries ?? []
                    if fresh.count < 50 {
                        strongSelf.photosHasMore = false
                    }
                    var seenIds = Set<String>()
                    for existingEntry in strongSelf.diaryEntriesValue {
                        if let existingId = existingEntry.id {
                            seenIds.insert(existingId)
                        }
                    }
                    var appended: [Entry] = []
                    for freshEntry in fresh {
                        if let freshId = freshEntry.id, !seenIds.contains(freshId) {
                            seenIds.insert(freshId)
                            appended.append(freshEntry)
                        }
                    }
                    // 续拉页同样按创建时间倒序并案：新页全部更旧，直接追加即可保持倒序。
                    let oldPhotoCount = strongSelf.photosValue.count
                    // 体验检查第 11 项：批量插格前记下旧月份节数——新页跨月
                    // 会新增节，节结构一变就不能只插格（见下 performBatchUpdates 前）。
                    let oldSectionCount = strongSelf.photoSections.count
                    // 第 18 轮①：重滤可能让旧照片因关系变化被移除，
                    // 旧照片 key 留作差分基线（见 performBatchUpdates 前的判断）。
                    let oldKeys = strongSelf.photosValue.map { $0.imageKey }
                    strongSelf.diaryEntriesValue.append(contentsOf: appended)
                    // 第 22 轮 B5：续拉重算走实时互关态（currentMutualFriend），不沿用进页旧值。
                    // r26-#2：重建只认已拉日记，游标尚未覆盖的快照照片保留
                    // 在末尾，不因本页无图就整批丢掉闪回加载占位。
                    strongSelf.photosValue = strongSelf.mergeUncoveredCachedPhotos(
                        BearyProfileViewController.profilePhotoItems(from: strongSelf.diaryEntriesValue, isOwnProfile: strongSelf.ownProfileValue, isMutualFriend: strongSelf.currentMutualFriend),
                        fetchedEntries: strongSelf.diaryEntriesValue,
                        hasMore: strongSelf.photosHasMore
                    )
                    // 07：批量更新只插新增格——reloadData 会让所有可见已有格重走
                    // configure（清图＋转圈再加载），改 insertItems 后已有格保留不重配；
                    // 新页照片只追加在末尾，新增项即 oldPhotoCount..<新总数。
                    // 成功即清持续失败态：尾部重试节（如有）在同一批更新里删掉。
                    let newPhotoCount = strongSelf.photosValue.count
                    let hadRetrySection = strongSelf.photosPageLoadFailed
                    // 加载脚部随本次回包撤下：批量更新里删节、整表刷新前
                    // 先清旗（数据源节数以旗为准，见 insertPhotosLoadingFooterIfNeeded）。
                    let hadLoadingFooterSection = strongSelf.photosFooterLoadingShown
                    strongSelf.photosFooterLoadingShown = false
                    strongSelf.photosPageLoadFailed = false
                    strongSelf.photosEmptyLoadFailed = false
                    strongSelf.updateTitleAndEmpty()
                    // r17-C6：新回包确认后缓存态解除、按新索引落快照；
                    // 确认结果为空（已翻到尾仍无照片）时旧快照失效，下次
                    // 不再先恢复已删的照片，空态由 updateTitleAndEmpty 显。
                    // r26-#2：仍有未覆盖的快照照片时仍是缓存态，未确认前
                    // 不标“新回包确认”。
                    strongSelf.photosFromCache = !strongSelf.pendingCachedPhotos.isEmpty
                    strongSelf.photosFreshConfirmed = strongSelf.pendingCachedPhotos.isEmpty
                    strongSelf.photosRefreshFailed = false
                    strongSelf.updatePhotosStatusLabel()
                    if strongSelf.ownProfileValue {
                        if strongSelf.photosValue.isEmpty, !strongSelf.photosHasMore {
                            if let accountId = SessionManager.shared.currentUser?.id {
                                BearyProfilePhotosCache.purge(bucket: "\(accountId)")
                            }
                        } else if !strongSelf.photosValue.isEmpty {
                            strongSelf.savePhotosSnapshotIfNeeded()
                        }
                    }
                    // （116 错峰滑入与空相册续拉已在下面 performBatchUpdates
                    // 完成回调里，主线后移的位置为准，此处不重复。）
                    // 第 18 轮①：重滤可能减数或换序，批量更新只插新增格会让
                    // 集合视图内部计数与数据源不一致而触发数量断言。按稳定
                    // imageKey 差分：仅当旧照片原序仍为新列表前缀时才走 insert
                    // 批量更新，否则走完整刷新并同步灯箱。
                    let newKeys = strongSelf.photosValue.map { $0.imageKey }
                    let isPureAppend = newPhotoCount >= oldPhotoCount && Array(newKeys.prefix(oldPhotoCount)) == oldKeys
                    guard isPureAppend else {
                        let removedKeys = Set(oldKeys).subtracting(newKeys)
                        if removedKeys.isEmpty {
                            BearyMotion.crossfade(strongSelf.collectionView) { strongSelf.collectionView.reloadData() }
                        } else {
                            strongSelf.collectionView.reloadData()
                        }
                        if !removedKeys.isEmpty {
                            strongSelf.presentedViewer?.pruneImageKeys(removedKeys)
                        }
                        if let viewer = strongSelf.presentedViewController as? BearyEntryImageViewerViewController {
                            // 审计 8 第 1 项：非纯追加时按网格有序列表整体同步灯箱，
                            // 不再把新图追加到末尾（旧写法会让灯箱顺序与网格分叉，
                            // 下标再去查网格就串到别篇）；当前图凭标识保住。
                            var allLiveVideos: [String: String] = [:]
                            for photo in strongSelf.photosValue {
                                if let liveKey = photo.entry.liveVideos?[photo.imageKey] {
                                    allLiveVideos[photo.imageKey] = liveKey
                                }
                            }
                            viewer.syncImageKeys(newKeys, liveVideos: allLiveVideos.isEmpty ? nil : allLiveVideos, hasMorePages: strongSelf.photosHasMore, entryIds: strongSelf.photosValue.map { $0.entry.id })
                        }
                        if strongSelf.photosValue.isEmpty, !appended.isEmpty {
                            strongSelf.fetchMoreWhileEmptyIfNeeded()
                        }
                        return
                    }
                    // 体验检查第 11 项：月份节结构变了（新页跨月新增节）时
                    // 批量插格会与数据源节数对不上，整表刷新；节结构不变
                    // 时仍走批量插格，保已有格不重配（见 07）。重试节旧下标
                    // 是旧节数（照片节数），不是写死的 1。
                    if strongSelf.photoSections.count != oldSectionCount {
                        strongSelf.collectionView.reloadData()
                        if let viewer = strongSelf.presentedViewController as? BearyEntryImageViewerViewController {
                            let newPhotos = Array(strongSelf.photosValue.suffix(from: min(oldPhotoCount, strongSelf.photosValue.count)))
                            var newLiveVideos: [String: String] = [:]
                            for photo in newPhotos {
                                if let liveKey = photo.entry.liveVideos?[photo.imageKey] {
                                    newLiveVideos[photo.imageKey] = liveKey
                                }
                            }
                            // entryIds 须随 key 同步追加（与下方批量插格路径同口径）：
                            // 漏传时新照片 entryId 全 nil，关场回格退化为 imageKey
                            // 单一定位，同一 key 多篇引用时会串到别篇的格。
                            viewer.appendImageKeys(newPhotos.map { $0.imageKey }, liveVideos: newLiveVideos.isEmpty ? nil : newLiveVideos, hasMorePages: strongSelf.photosHasMore, entryIds: newPhotos.map { $0.entry.id })
                        }
                        strongSelf.staggerNewCells(from: oldPhotoCount)
                        if strongSelf.photosValue.isEmpty, !appended.isEmpty {
                            strongSelf.fetchMoreWhileEmptyIfNeeded()
                        }
                        return
                    }
                    strongSelf.collectionView.performBatchUpdates({
                        if hadRetrySection || hadLoadingFooterSection {
                            strongSelf.collectionView.deleteSections(IndexSet(integer: oldSectionCount))
                        }
                        if newPhotoCount > oldPhotoCount {
                            let newPaths = (oldPhotoCount..<newPhotoCount).compactMap { strongSelf.indexPath(forFlatIndex: $0) }
                            strongSelf.collectionView.insertItems(at: newPaths)
                        }
                    }, completion: { _ in
                        // C1：灯箱订阅同一分页结果——新页按片 key 追加到灯箱末尾；
                        // 灯箱未打开时 presentedViewController 不是灯箱，自然跳过。
                        if let viewer = strongSelf.presentedViewController as? BearyEntryImageViewerViewController {
                            let newPhotos = Array(strongSelf.photosValue.suffix(from: min(oldPhotoCount, strongSelf.photosValue.count)))
                            var newLiveVideos: [String: String] = [:]
                            for photo in newPhotos {
                                if let liveKey = photo.entry.liveVideos?[photo.imageKey] {
                                    newLiveVideos[photo.imageKey] = liveKey
                                }
                            }
                            viewer.appendImageKeys(newPhotos.map { $0.imageKey }, liveVideos: newLiveVideos.isEmpty ? nil : newLiveVideos, hasMorePages: strongSelf.photosHasMore, entryIds: newPhotos.map { $0.entry.id })
                        }
                        // 116：续拉新格错峰滑入（已有格不重播）；放完成回调里，
                        // 此时新格已建好，可见判断才准。
                        strongSelf.staggerNewCells(from: oldPhotoCount)
                        // 空相册续拉：本页仍无可见照片时继续取下一页；仅当本页
                        // 确实推进了游标（去重后有新增）才续拉，去重后零新增时
                        // 不续拉，避免同一游标重复取页死循环。
                        if strongSelf.photosValue.isEmpty, !appended.isEmpty {
                            strongSelf.fetchMoreWhileEmptyIfNeeded()
                        }
                    })
                case .failure(let error):
                    // 失败静默自动重试一次（2026-11-22 Li 定，盲盒 poolSilentRetried
                    // 同款口径）：每批翻页首次失败先静默重拉同一页——失败未追加，
                    // 游标仍从 diaryEntriesValue 取，页码／游标不动；重拉在途不亮
                    // 失败态、不弹 toast、不通知灯箱。再失败才落失败态。取消与离线
                    // 是确定性失败，不重试。
                    let isDeterministicFailure: Bool = {
                        if case .cancelled = error { return true }
                        if case .network(let underlying) = error,
                           let urlError = underlying as? URLError {
                            return urlError.code == .notConnectedToInternet
                        }
                        return false
                    }()
                    if !strongSelf.photosSilentRetried, !isDeterministicFailure {
                        strongSelf.photosSilentRetried = true
                        strongSelf.fetchNextPageIfNeeded(silentRetry: true)
                        return
                    }
                    // 109：续拉失败不再封死 hasMore，但失败态下 willDisplay 不再
                    // 自动重拉（fetchNextPageIfNeeded 有失败态守门）；同时给一次
                    // 失败提示（toast，与全 App 失败提示口径一致），已有照片照常看。
                    // 原“不 toast”口径改为提示，因为静默断流会让用户误以为后面
                    // 没有照片；失败时不 reload，不会因重建触发 willDisplay 循环重拉。
                    // 尾部重试入口——有照片时只插一节，不 reload 已有照片（保留照片
                    // 与滚动位置）；末格留屏时用户点尾部按钮即可重试。空相册时网格
                    // 整个隐藏、节插进去也看不见，改由空态重试按钮承载（见 03），
                    // 不插节。
                    BearyToast.show(in: strongSelf.view, message: NSLocalizedString("photowall.load_failed", comment: ""))
                    // C1：灯箱正等着这页时，把失败态同步给灯箱（边缘提示切失败文案）。
                    if let viewer = strongSelf.presentedViewController as? BearyEntryImageViewerViewController {
                        viewer.notifyMorePagesFailed()
                    }
                    // r17-C6：失败时已有照片照常看；正显快照时标“显示的是
                    // 上次的数据”。
                    // r26-#4：翻页失败不再经顶部提示行（会顶动网格 20pt），
                    // 只留 toast＋尾部重试节（已有照片时插第 1 节）。
                    if strongSelf.photosFromCache {
                        strongSelf.photosRefreshFailed = true
                        strongSelf.updatePhotosStatusLabel()
                    }
                    if strongSelf.photosValue.isEmpty {
                        strongSelf.photosEmptyLoadFailed = true
                        strongSelf.updateTitleAndEmpty()
                    } else if !strongSelf.photosPageLoadFailed {
                        strongSelf.photosPageLoadFailed = true
                        if strongSelf.photosFooterLoadingShown {
                            // 加载脚部已在位：只把三点翻成重试格，不再插一节。
                            strongSelf.photosFooterLoadingShown = false
                            strongSelf.collectionView.reloadSections(IndexSet(integer: strongSelf.photosRetrySectionIndex))
                        } else {
                            strongSelf.collectionView.insertSections(IndexSet(integer: strongSelf.photosRetrySectionIndex))
                        }
                    }
                }
            }
        }
    }

    /// 翻页加载脚部插节：仅翻页请求在途且已有照片时插一节，复用
    /// 失败重试节的下标（两态互斥，共用一节）。willDisplay 里调
    /// fetchNextPageIfNeeded 时本函数走下一轮（见调用处），避开
    /// 布局中插节；回包先到、照片为空或节已在位时直接跳过。
    func insertPhotosLoadingFooterIfNeeded() {
        guard photosFetching, !photosValue.isEmpty, !photosPageLoadFailed, !photosFooterLoadingShown else { return }
        guard collectionView.numberOfSections == photoSections.count else { return }
        photosFooterLoadingShown = true
        collectionView.insertSections(IndexSet(integer: photosRetrySectionIndex))
    }

    /// 审计三轮 #26：灯箱续页入口——与网格重试按钮走同一入口
    /// （retryNextPage 先清两失败旗再拉页），失败态下灯箱请求不再被
    /// fetchNextPageIfNeeded 的守卫静默拦掉。每次请求必须有收尾，不静默
    /// 死锁：在途请求由回包的 appendImageKeys／notifyMorePagesFailed 收尾；
    /// 未拉起且已确认无更多页时同步告诉灯箱（复位标志、恢复回绕）；
    /// 未拉起且仍有更多页时给失败回调收尾，下次向前滑可再试。
    /// 用 presentedViewer 而不用 presentedViewController：首开即末张时
    /// maybeRequestMorePages 在 viewDidLoad 里就发请求，此时呈现关系未必
    /// 已建立，presentedViewer 在 present 之前已赋值。
    func requestNextPageFromLightbox() {
        guard let viewer = presentedViewer else { return }
        let wasFetching = photosFetching
        retryNextPage()
        if photosFetching || wasFetching { return }
        if !photosHasMore {
            viewer.appendImageKeys([], liveVideos: nil, hasMorePages: false)
        } else {
            viewer.notifyMorePagesFailed()
        }
    }

    /// 尾部重试唯一入口：先撤重试节（不 reload，保滚动位置），再走已有
    /// 翻页入口；photosFetching 守门保证点按只触发一次，不自动循环重拉。
    /// 空相册失败走空态重试按钮进同一入口：只清空态失败态、不删节（没插过节）。
    func retryNextPage() {
        guard photosHasMore, !photosFetching, authorIdValue != nil else { return }
        if photosPageLoadFailed {
            photosPageLoadFailed = false
            collectionView.deleteSections(IndexSet(integer: photosRetrySectionIndex))
        }
        if photosEmptyLoadFailed {
            photosEmptyLoadFailed = false
            updateTitleAndEmpty()
        }
        fetchNextPageIfNeeded()
    }
}
