import UIKit

// O-2 拆分：索引换算与灯箱（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

extension BearyProfilePhotosViewController {

    /// 分节下标 → 灯箱用的扁平下标（灯箱仍持扁平数组，本换算只做桥接）。
    func flatIndex(for indexPath: IndexPath) -> Int {
        var flat = indexPath.item
        for section in photoSections.prefix(indexPath.section) { flat += section.items.count }
        return flat
    }

    /// 灯箱用的扁平下标 → 分节下标（关场回格、续拉新格定位用）。
    func indexPath(forFlatIndex flat: Int) -> IndexPath? {
        var remaining = flat
        for (section, group) in photoSections.enumerated() {
            if remaining < group.items.count { return IndexPath(item: remaining, section: section) }
            remaining -= group.items.count
        }
        return nil
    }

    /// 审计 8 第 1 项：凭 (entryId, imageKey) 双标识在实时网格里定位照片
    /// 下标；entryId 缺失时退化为按 imageKey 单一定位（imageKey 本身是
    /// 唯一存储 key）；双标识与单 key 都找不到时返回 nil。
    func photoIndex(forEntryId entryId: String?, imageKey: String) -> Int? {
        if let entryId = entryId,
           let index = photosValue.firstIndex(where: { $0.imageKey == imageKey && $0.entry.id == entryId }) {
            return index
        }
        return photosValue.firstIndex(where: { $0.imageKey == imageKey })
    }

    func presentLightbox(startIndex: Int, originFrame: CGRect? = nil, thumbnail: UIImage? = nil) {
        // r24-#2：开灯箱前核对身份——身份已变先刷新本页、不展示旧账号的
        // 旧 key（尤其旧账号私密照）；刷新完成前不进灯箱。
        if SessionManager.shared.currentUser?.id != viewerIdAtOpen {
            refreshPhotosForViewerChange(currentViewerId: SessionManager.shared.currentUser?.id)
            return
        }
        guard !photosValue.isEmpty, startIndex >= 0, startIndex < photosValue.count else { return }
        // 第七轮审计 08：打开前重验权限——点按与重滤之间权限可能已变，
        // 该篇若已不再可见，先重滤再放弃本次打开，灯箱入口同步失效。
        guard BearyProfileViewController.isProfileDiaryDisplayable(entry: photosValue[startIndex].entry, isOwnProfile: ownProfileValue, isMutualFriend: mutualFriendValue) else {
            applyPermissionsFilter()
            return
        }
        guard presentedViewController == nil else { return }
        let keys = photosValue.map { $0.imageKey }
        var wallLiveVideos: [String: String] = [:]
        for photo in photosValue {
            if let liveKey = photo.entry.liveVideos?[photo.imageKey] {
                wallLiveVideos[photo.imageKey] = liveKey
            }
        }
        presentImageViewer(imageKeys: keys, liveVideos: wallLiveVideos.isEmpty ? nil : wallLiveVideos, startIndex: startIndex, entryIds: photosValue.map { $0.entry.id }, thumbnail: thumbnail, originFrame: originFrame) { [weak self] viewer in
            guard let self = self else { return }
            self.presentedViewer = viewer
            // C1：网格和灯箱订阅同一个分页结果——网格续拉的新页追加进灯箱；
            // 灯箱翻到末尾要下一页时由这里触发网格续拉。
            viewer.hasMorePages = self.photosHasMore
            viewer.onRequestMorePages = { [weak self] in self?.requestNextPageFromLightbox() }
            // 审计 8 第 1 项：关场回当前照片——凭 (entryId, imageKey) 在实时
            // 网格里定位，不用灯箱下标（后台回包重排后下标会串到别篇）；
            // 在视口内才给矩形与焦点视图，格不在视口内时返回 nil、走淡出兜底。
            // 月份分节后 photoIndex 回的是扁平下标，须经 indexPath(forFlatIndex:)
            // 换算成（节，项），不能直接当 section 0 的 item。
            viewer.dismissOriginKeyProvider = { [weak self] entryId, imageKey in
                guard let self = self, let index = self.photoIndex(forEntryId: entryId, imageKey: imageKey),
                      let path = self.indexPath(forFlatIndex: index) else { return nil }
                // 灯箱覆盖期间续拉回包可能已 reloadData（非纯追加／跨月增节）：
                // 底层 view 不在窗口时布局未必跑过，先强制布局再取格，
                // 否则 cellForItem 为 nil 或 frame 过期，本该飞回的格
                // 降级淡出、甚至落点偏到旧位置。
                self.collectionView.layoutIfNeeded()
                guard let cell = self.collectionView.cellForItem(at: path) as? BearyProfilePhotoCell,
                      cell.configuredImageKey == imageKey else { return nil }
                let frame = cell.convert(cell.bounds, to: nil)
                // 半露格（底行被屏切／顶行被跳转条切）不飞：临时图飞到
                // 完整格矩形、移除那帧真实格却是被裁切的，落点跳一帧；
                // 格未完整落在网格可见区内一律降级淡出，不飞错位。
                let visible = self.collectionView.convert(self.collectionView.bounds, to: nil)
                guard visible.insetBy(dx: -0.5, dy: -0.5).contains(frame) else { return nil }
                return (frame: frame, element: cell)
            }
            viewer.onViewEntryAtKey = { [weak self, weak viewer] entryId, imageKey in
                guard let strongSelf = self, let viewerValue = viewer else { return }
                // r24-#2：灯箱打开期间身份变了（返回后 viewWillAppear 会重拉），
                // 此处不再按旧快照开旧账号的日记详情，只关灯箱。
                guard SessionManager.shared.currentUser?.id == strongSelf.viewerIdAtOpen else {
                    viewerValue.dismiss(animated: BearyMotion.animated(true), completion: nil)
                    return
                }
                // 审计 8 第 1 项：凭 (entryId, imageKey) 在实时网格里定位目标
                // 日记；找不到（该图已被重滤撤下）时只关灯箱，不开错篇。
                guard let index = strongSelf.photoIndex(forEntryId: entryId, imageKey: imageKey) else {
                    viewerValue.dismiss(animated: BearyMotion.animated(true), completion: nil)
                    return
                }
                let targetEntry = strongSelf.photosValue[index].entry
                viewerValue.dismiss(animated: BearyMotion.animated(true)) {
                    strongSelf.onOpenEntry?(targetEntry)
                }
            }
        }
    }

    @objc func backButtonTapped() {
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }
}
