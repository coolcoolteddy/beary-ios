import UIKit

// O-2 拆分：照片墙脚部／灯箱／地图／登录（自 BearyProfileViewController.swift 纯搬移，零行为变化）
// 2026-12-10：齿轮已撤，本文件不再有齿轮动作。

final class ProfilePhotoButton: UIButton {
    var photoID: BearyProfilePhotoID?
    var bindingRevision = 0
    var failed = false
    // Only the six-photo wall owns this ordinal; other review prints keep
    // their own accessibility descriptions.
    var wallPhotoIndex: Int?

    func showWallImage(_ image: UIImage) {
        setImage(image, for: .normal)
        setTitle(nil, for: .normal)
        failed = false
        if let wallPhotoIndex {
            accessibilityLabel = String(
                format: NSLocalizedString("profile.photo_indexed_accessibility", comment: ""), wallPhotoIndex)
            accessibilityHint = NSLocalizedString("diary.image.accessibility_hint_view", comment: "")
        }
    }
}

extension BearyProfileViewController {
    func withdrawProfilePhotos() {
        photoSource = nil
        hidePhotoSurfaces()
    }

    private func hidePhotoSurfaces() {
        photoWallViewer?.retireProfilePages()
        reviewPeopleMedia.withdraw()
        reviewPeopleDetail?.withdrawReviewPrints()
        for map in mapSource.maps.allObjects { map.withdrawReviewMapPrints() }
        withdrawReviewWeek()
        withdrawReviewLeaves()
        presentedPhotosVC?.withdrawPhotos(reloading: photoSource == nil)
        cachedPhotosFooterView?.isHidden = true
        cachedPhotosFooterView = nil
        cachedPhotosFooterSignature = nil
        cachedPhotoIDs = []
        cachedPreviewIDs = []
    }

    @objc func photoAuthorityChanged() {
        guard !photoSourceIsCurrent else { return }
        withdrawProfilePhotos()
        // Wait out an in-progress local write. Its completion sends another invalidation.
        guard !photoRefreshPending else { return }
        photoRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.photoRefreshPending = false
            let ticket = BearyProfilePhotoSource()
            guard ticket.isCurrent, let profileId = self.viewerUserIdValue,
                  ticket.owner.accountId == profileId, !self.photoSourceIsCurrent, !self.modulesRetrying else { return }
            // Reuse the local read only. Privacy notifications must never start a server request.
            self.loadLocalModulesCorpus(generation: self.modulesGeneration, profileId: profileId, localRecovery: true)
        }
    }

    func updatePhotoSurfaces() {
        guard photoSourceIsCurrent else {
            if let source = photoSource, !source.isCurrent {
                photoAuthorityChanged()
            } else {
                hidePhotoSurfaces()
            }
            return
        }
        guard reviewIndex != nil else { prepareReviewPhotos(); return }
        if let viewer = photoWallViewer {
            guard let pages = reviewIndex?.pages else { return }
            if pages != viewer.profilePages { viewer.syncProfilePages(pages, hasMorePages: false) }
        }
        presentedPhotosVC?.refreshFromPhotoSource()
    }

    /// 日记是否滑到底（内容底 ≤ 视口底，留 8pt 容差）：到底时下箭头出现。

    /// 抽屉位移落位：日记层平移；吸顶按打开进度淡出
    /// （收起时不动，收起完成回调里由滚动回调重算）。

    func reviewWall(in projection: ReviewPhotoIndex) -> [BearyProfilePhotoItem] {
        // Suppress matching artwork on the paper only. Viewer order and occurrence identity stay intact.
        let shown = reviewPresentedIDs
        let photos = projection.items.lazy.filter { !shown.contains($0.id) }
        return Array(photos.prefix(6))
    }

    // ===== 模块区底部开口（2026-11-30 Li 定）=====
    /// 批 C 照片区：标题“照片”+ 右上角“更多照片 ›”（官方 icon_chevron_right），
    /// 下方 3 列 × 2 行 6 张墙（圆角 12、间距 8、边距 20，与预览同几何）。
    /// 无图时回 nil——整区不出现，不留空标题。墙点按直进大图灯箱（见
    /// presentPhotosLightbox），“更多照片”进全量照片页。
    func makePhotosFooterView() -> UIView? {
        guard photoSourceIsCurrent, let projection = reviewIndex else { return nil }
        let all = projection.items
        let wall = reviewWall(in: projection)
        let ids = projection.pages.ids
        let previewIDs = wall.map(\.id)
        if ids != cachedPhotoIDs || previewIDs != cachedPreviewIDs {
            cachedPreviewIDs = previewIDs
            cachedPhotosFooterView?.isHidden = true
            cachedPhotosFooterView = nil
            cachedPhotoIDs = ids
        }
        guard !all.isEmpty, let source = photoSource?.ticketOnly else {
            cachedPhotosFooterView = nil
            cachedPhotosFooterSignature = nil
            return nil
        }
        let footerWidth = headerWidthValue > 0 ? headerWidthValue : moduleScrollView.bounds.width
        guard footerWidth > 0 else { return cachedPhotosFooterView }
        let totalCount = all.count
        let columnInset = reviewSectionInset
        // 112：签名须含字号档，否则字号变化后 refreshFooter() 仍命中旧缓存、
        // 旧拟合高度原样返回；宽度保持在末尾，列宽后缀守卫（viewDidLayoutSubviews）口径不动。
        let signature = wall.map(\.imageKey).joined(separator: "|") + "|n\(totalCount)|i\(Int(columnInset))|c\(traitCollection.preferredContentSizeCategory.rawValue)|w\(Int(footerWidth))"
        if let cachedView = cachedPhotosFooterView, cachedPhotosFooterSignature == signature {
            return cachedView
        }
        cachedPhotosFooterView?.isHidden = true
        let container = UIView()
        container.backgroundColor = .clear
        let titleLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.titleBoldFont(), color: BearyColors.ink, alignment: .natural, lineBreakMode: .byTruncatingTail)
        let mark = BearyReviewPaper.glyph(.photos)
        container.addSubview(mark)
        titleLabel.numberOfLines = 0
        titleLabel.text = NSLocalizedString("profile.photos.title", comment: "")
        let moreButton = BearyHit44Button(type: .custom)
        moreButton.translatesAutoresizingMaskIntoConstraints = false
        moreButton.setTitle(NSLocalizedString("profile.photos.more", comment: ""), for: .normal)
        moreButton.setTitleColor(BearyColors.gray, for: .normal)
        moreButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        moreButton.titleLabel?.adjustsFontForContentSizeCategory = true
        moreButton.setImage(BearyIconImages.image(named: "icon_chevron_right", pointSize: 14), for: .normal)
        moreButton.tintColor = BearyColors.gray
        moreButton.semanticContentAttribute = .forceRightToLeft
        moreButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 2) // beary-lint: allow
        moreButton.addTarget(self, action: #selector(morePhotosButtonTapped), for: .touchUpInside)
        moreButton.bearyAddPressFeedback()
        // 完整相册仍包含首屏照片。只在墙上已展示全部时隐藏入口。
        moreButton.isHidden = totalCount == wall.count
        container.addSubview(titleLabel)
        container.addSubview(moreButton)
        // 40 + 16 = 56：左右各 20 边距＋两道 8 间距；footerWidth 已回退且守卫 > 0，备用宽不触发。
        let cellSide = bearyGridSide(width: footerWidth, fallbackWidth: moduleScrollView.bounds.width, horizontalDeduction: 2 * columnInset + 2 * BearySpace.sm)
        var gridRows: [UIStackView] = []
        for rowIndex in 0..<2 {
            let rowStack = UIStackView()
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            rowStack.axis = .horizontal
            rowStack.spacing = BearySpace.sm
            // 不用 fillEqually：墙不足 6 张时末行隐藏格会被拉伸成整行宽；
            // .fill + 每格固定宽，末行缺格处自然留空、左对齐。
            rowStack.distribution = .fill
            for colIndex in 0..<3 {
                let photoIndex = rowIndex * 3 + colIndex
                let photoButton = ProfilePhotoButton(type: .custom)
                photoButton.translatesAutoresizingMaskIntoConstraints = false
                photoButton.backgroundColor = BearyColors.surface2
                photoButton.layer.cornerRadius = BearyCorners.small
                photoButton.clipsToBounds = true
                photoButton.imageView?.contentMode = .scaleAspectFill
                photoButton.imageView?.clipsToBounds = true
                // 第三轮第 7 项：失败格文案字号（成功格标题恒为空，不受影响）。
                photoButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
                photoButton.titleLabel?.adjustsFontForContentSizeCategory = true
                photoButton.setTitleColor(BearyColors.gray, for: .normal)
                photoButton.addTarget(self, action: #selector(photosWallButtonTapped(_:)), for: .touchUpInside)
                // 个人页照片墙：长按不给按压效果、不变暗。长按即按住不放的
                // touchDown，与点按走同一条按压路径（bearyAddPressFeedback 的
                // touchDown 缩 .84 + 系统 highlighted 压暗），无法只在长按时
                // 单独关掉；故墙上照片钮不挂按压反馈，只关掉系统高亮压暗。
                // 点按进灯箱的 touchUpInside 不动。（2026-11-19 震动精简：
                // 点按轻震去掉）
                photoButton.adjustsImageWhenHighlighted = false
                if photoIndex < wall.count {
                    photoButton.wallPhotoIndex = photoIndex + 1
                    photoButton.accessibilityLabel = String(
                        format: NSLocalizedString("profile.photo_indexed_accessibility", comment: ""), photoIndex + 1)
                    photoButton.accessibilityHint = NSLocalizedString("diary.image.accessibility_hint_view", comment: "")
                    let id = wall[photoIndex].id
                    photoButton.photoID = id
                    photoButton.tag = projection.offsets[id] ?? -1
                    let imageKey = id.imageKey
                    if let localImage = BearySampleDiaries.bundledImage(forKey: imageKey) {
                        photoButton.showWallImage(localImage)
                    } else if let url = BearyImageURLs.imageURL(key: imageKey, thumb: true) {
                        // 缓存优先：同桶内存／磁盘里已有最新缩略图时先同步画出，
                        // 仍走下面异步加载做后台刷新。
                        if let cached = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: cellSide * UIScreen.main.scale) {
                            photoButton.showWallImage(cached)
                        }
                        // 第三轮第 7 项：加载失败不再只剩底色——格内显“重试”文案，
                        // 点按只重拉该格（见 photosWallButtonTapped 失败分支）。
                        BearyImageLoader.shared.load(url: url, downsampleToWidth: cellSide * UIScreen.main.scale) { [weak self, weak photoButton, weak container] imageValue in
                            guard container?.isHidden == false, source.isCurrent, self?.photoSourceIsCurrent == true,
                                  photoButton?.photoID == id, self?.cachedPhotoIDs == ids else { return }
                            if let imageValue = imageValue {
                                photoButton?.showWallImage(imageValue)
                            } else if photoButton?.image(for: .normal) == nil {
                                // 刷新失败只在无图时亮重试：已画出缓存图的不再
                                // 被一次刷新失败打回重试态（取消不回调，见 load）。
                                photoButton?.accessibilityLabel = String(
                                    format: NSLocalizedString("profile.photo_indexed_load_failed_accessibility", comment: ""), photoIndex + 1)
                                photoButton?.accessibilityHint = NSLocalizedString("common.retry", comment: "")
                                photoButton?.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
                                photoButton?.failed = true
                            }
                        }
                    }
                } else {
                    photoButton.isHidden = true
                }
                NSLayoutConstraint.activate([
                    photoButton.widthAnchor.constraint(equalToConstant: cellSide),
                    photoButton.heightAnchor.constraint(equalToConstant: (cellSide * 1.12).rounded(.down)),
                ])
                rowStack.addArrangedSubview(photoButton)
            }
            gridRows.append(rowStack)
            container.addSubview(rowStack)
        }
        var constraints: [NSLayoutConstraint] = [
            mark.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: columnInset),
            mark.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: BearySpace.sm),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: moreButton.leadingAnchor, constant: -BearySpace.sm),
            moreButton.topAnchor.constraint(equalTo: container.topAnchor),
            moreButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            moreButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: moreButton.bottomAnchor),
            moreButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -columnInset),
            gridRows[0].topAnchor.constraint(equalTo: moreButton.bottomAnchor, constant: BearySpace.sm),
            gridRows[0].leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: columnInset),
        ]
        if wall.isEmpty {
            for row in gridRows { row.isHidden = true }
            constraints.append(moreButton.bottomAnchor.constraint(equalTo: container.bottomAnchor))
        } else if wall.count > 3 {
            constraints += [
                gridRows[1].topAnchor.constraint(equalTo: gridRows[0].bottomAnchor, constant: 8),
                gridRows[1].leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: columnInset),
                gridRows[1].bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ]
        } else {
            // 第 6 轮第 5 项：1～3 张时第二行无可见照片，整行收起、行间间距归零，
            // 第一行底直接贴容器底 −8，不留 8 + 8 = 16pt 空白；4～6 张时原样。
            gridRows[1].isHidden = true
            constraints += [
                gridRows[1].topAnchor.constraint(equalTo: gridRows[0].bottomAnchor, constant: 0),
                gridRows[1].leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: columnInset),
                gridRows[0].bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ]
        }
        NSLayoutConstraint.activate(constraints)
        container.frame = CGRect(x: 0, y: 0, width: footerWidth, height: 0)
        let fitted = container.systemLayoutSizeFitting(
            CGSize(width: footerWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        container.frame = CGRect(x: 0, y: 0, width: footerWidth, height: fitted.height)
        cachedPhotosFooterView = container
        cachedPhotosFooterSignature = signature
        return container
    }


    @objc func morePhotosButtonTapped() {
        guard presentedViewController == nil, photoSourceIsCurrent, let source = photoSource else { return }
        let photosVC = BearyProfilePhotosViewController(
            authorIdValue: isGuestProfile ? nil : viewerUserIdValue,
            isOwnProfileValue: isOwnProfile,
            source: source,
            initialEntries: profilePhotoEntries,
            diaryHasMoreValue: !modulesCorpusComplete,
            onOpenEntryValue: { [weak self] entryValue in
                if let openFromPhotos = self?.onOpenEntryFromPhotos {
                    openFromPhotos(entryValue)
                } else {
                    self?.onOpenEntry?(entryValue)
                }
            },
            isMutualFriendValue: isMutualFriend,
            isMutualFriendProvider: { [weak self] in self?.isMutualFriend ?? false }
        )
        presentedPhotosVC = photosVC
        // r17-C6：返回本页时按日记 ID 重算照片索引（删图/换图后不再显示已删的图）。
        photosVC.onRefreshEntries = { [weak self] in
            guard let self, self.photoSourceIsCurrent, let source = self.photoSource else { return nil }
            return (entries: self.profilePhotoEntries, hasMore: !self.modulesCorpusComplete, source: source)
        }
        self.profileSubpageEdgeDismiss = bearyAttachFullscreenEdgeDismiss(to: photosVC)
        present(photosVC, animated: BearyMotion.animated(true), completion: nil)
    }

    @objc func photosWallButtonTapped(_ sender: UIButton) {
        guard let button = sender as? ProfilePhotoButton, let id = button.photoID,
              let source = photoSource?.ticketOnly, photoSourceIsCurrent, !button.isHidden else { return }
        guard let pages = reviewIndex?.pages else { return }
        if reviewMoment.photos.prints.contains(where: { $0 === button }) {
            guard currentReviewExposure() != nil, !reviewMoment.isHidden, !reviewMoment.photos.isHidden,
                  reviewMoment.photos.ids.contains(id), let index = pages.index(of: id) else { return }
            button.tag = index
            if button.failed {
                reviewMoment.photos.bind(reviewMoment.photos.ids, owner: self)
                refreshFooter()
                return
            }
        } else if liveReviewPrint(button, id: id), button.isUserInteractionEnabled,
                  (button.superview as? UIImageView)?.image != nil, let index = pages.index(of: id) {
            button.tag = index
        } else {
            guard let footer = cachedPhotosFooterView, !footer.isHidden, button.isDescendant(of: footer),
                  cachedPreviewIDs.contains(id) else { return }
        }
        guard cachedPhotoIDs.indices.contains(button.tag), cachedPhotoIDs[button.tag] == id,
              pages.matches(id, at: button.tag) else { return }
        if button.failed, let url = BearyImageURLs.imageURL(key: id.imageKey, thumb: true) {
            let side = button.bounds.width > 0 ? button.bounds.width : 100
            if let cached = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: side * UIScreen.main.scale) {
                button.showWallImage(cached)
            }
            BearyImageLoader.shared.load(url: url, downsampleToWidth: side * UIScreen.main.scale) { [weak self, weak button] image in
                guard let self, let button, button.photoID == id, source.isCurrent, self.photoSourceIsCurrent,
                      let current = self.cachedPhotosFooterView, button.isDescendant(of: current) else { return }
                if let image {
                    button.showWallImage(image)
                } else if button.image(for: .normal) == nil {
                    button.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
                }
            }
            return
        }
        guard presentedViewController == nil else { return }
        presentImageViewer(imageKeys: pages.imageKeys, startIndex: button.tag, entryIds: pages.entryIds,
                           thumbnail: button.currentImage ?? (button.superview as? UIImageView)?.image, originFrame: button.convert(button.bounds, to: nil),
                           originCornerRadius: button.layer.cornerRadius) { [weak self] viewer in
            self?.photoWallViewer = viewer
            viewer.profilePages = pages
            viewer.profileSourceIsCurrent = { [weak self] in source.isCurrent && self?.photoSourceIsCurrent == true }
            viewer.reviewPhotoRead = { [weak self, weak viewer] id in
                guard let self, let viewer, self.photoWallViewer === viewer,
                      source.isCurrent, self.photoSourceIsCurrent else { return nil }
                guard let projection = self.reviewIndex, projection.revision == self.reviewPhotoRevision,
                      let index = projection.offsets[id], projection.pages.matches(id, at: index),
                      let entry = self.photoSource?.proof?.entry(projection.items[index].entry) else { return nil }
                return entry
            }
            viewer.dismissOriginKeyProvider = { [weak self, weak viewer] entryId, imageKey in
                guard let self, let viewer, self.photoWallViewer === viewer,
                      let id = viewer.profileID(entryId: entryId, imageKey: imageKey),
                      let index = self.reviewIndex?.offsets[id],
                      self.cachedPhotoIDs.indices.contains(index), self.cachedPhotoIDs[index] == id else { return nil }
                var stack: [UIView] = []
                if let footer = self.cachedPhotosFooterView, !footer.isHidden { stack.append(footer) }
                if !self.reviewMoment.isHidden, !self.reviewMoment.photos.isHidden,
                   self.currentReviewExposure() != nil, self.reviewMoment.photos.ids.contains(id) {
                    stack.append(self.reviewMoment.photos)
                }
                for print in [self.pastPrint, self.memoryPrint, self.memorySecondPrint] where self.liveReviewPrint(print, id: id) {
                    stack.append(print)
                }
                while let view = stack.popLast() {
                    if let button = view as? ProfilePhotoButton, button.photoID == id,
                       (button.tag == index || button.isDescendant(of: self.reviewMoment.photos) || self.liveReviewPrint(button, id: id)), !button.isHidden {
                        let frame = button.convert(button.bounds, to: nil)
                        let visible = self.moduleScrollView.convert(self.moduleScrollView.bounds, to: nil)
                        guard visible.insetBy(dx: -0.5, dy: -0.5).contains(frame) else { return nil }
                        return (frame: frame, element: button)
                    }
                    stack.append(contentsOf: view.subviews)
                }
                return nil
            }
            viewer.onViewEntryAtKey = { [weak self, weak viewer] entryId, imageKey in
                guard let self, let viewer, self.photoWallViewer === viewer,
                      let id = viewer.profileID(entryId: entryId, imageKey: imageKey),
                      self.reviewIndex?.offsets[id] != nil else { return }
                let generation = self.modulesGeneration
                viewer.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                    guard let self, let entry = id.resolve(
                        request: generation, current: self.modulesGeneration,
                        sourceIsCurrent: source.isCurrent && self.photoSourceIsCurrent,
                        lookup: {
                            guard let now = self.reviewIndex, now.revision == self.reviewPhotoRevision,
                                  let index = now.offsets[id], now.pages.matches(id, at: index) else { return nil }
                            return self.photoSource?.proof?.entry(now.items[index].entry)
                        }) else { return }
                    self.onOpenEntry?(entry)
                }
            }
        }
    }

    /// A label is a disclosure too. Use the exact same projection as the map pin.
    func reviewMapPlace(for entry: Entry) -> String? {
        guard isOwnProfile, viewerUserIdValue == BearyBookmarkStore.accountId, let id = entry.id,
              let row = mapSource.reviewEntry(entry), row.id == id,
              BearyLocationMap.hasGroups(entries: [row], viewerIsAuthor: true) else { return nil }
        return BearyLocationDisplay.display(entry: row)?.trimmed.nilIfEmpty
    }

    func refreshReviewPlaces() {
        reviewDaySheet?.refreshPlaces()
        guard !reviewMoment.isHidden, let week = reviewWeek, week.days.indices.contains(reviewSlot),
              let id = week.days[reviewSlot].ids.first,
              let proof = currentReviewExposure(), let entry = week.resolve(id, in: proof)
        else { reviewMoment.setPlace(nil, entryID: nil); return }
        reviewMoment.setPlace(reviewMapPlace(for: entry), entryID: id)
    }

    @objc func openReviewPlace() {
        guard presentedViewController == nil, !reviewMoment.isHidden,
              let week = reviewWeek, week.days.indices.contains(reviewSlot),
              let id = week.days[reviewSlot].ids.first, id == reviewMoment.placeEntryID,
              let proof = currentReviewExposure(), let entry = week.resolve(id, in: proof),
              reviewMapPlace(for: entry) != nil else { return }
        presentDiaryMap(focusing: id)
    }

    @objc func openDiaryMap() { presentDiaryMap(focusing: nil) }

    private func presentDiaryMap(focusing id: String?) {
        let entries = mapSource.project(modulesCorpus, includeMissingLocal: true)
        guard viewerUserIdValue == BearyBookmarkStore.accountId,
              BearyLocationMap.hasGroups(entries: entries, viewerIsAuthor: isOwnProfile) else {
            mapSource.requestIfNeeded()
            BearyToast.show(in: view, message: NSLocalizedString("profile.still_loading_retry", comment: ""))
            return
        }
        let mapVC = BearyDiaryMapViewController(
            initialEntries: entries, source: mapSource,
            onOpenEntry: { [weak self] entry in self?.onOpenEntry?(entry) }
        )
        if let id {
            guard entries.contains(where: { $0.id == id }) else { return }
            mapVC.reviewFocusEntryID = id
        }
        // 审查 G16：地图空态 CTA 经本页 onCompose 转发到容器开编辑器。
        mapVC.onCompose = { [weak self] in self?.onCompose?() }
        if let nav = navigationController {
            // 已在导航栈内时 push 自带系统左边缘返回手势，不另接 EdgeDismiss。
            nav.pushViewController(mapVC, animated: BearyMotion.animated(true))
        } else {
            // 全站返回手势补齐：tab 个人页无导航栈时新起导航栈当根页，此前
            // 没有左边缘返回；改走 EdgeDismiss（与他人主页 modal 同款）。
            self.profileSubpageEdgeDismiss = presentFullscreenNav(root: mapVC, from: self, hidesNavigationBar: false).edgeDismiss
        }
    }

    /// 加载三件套·底部脚部：加载中 3 个跳动小圆点（0.45s 错峰 0.15s）。

    /// 自定义下拉指示器跟随（消息页同款）：手指行程 ×0.48 阻尼、上限 116。





}
