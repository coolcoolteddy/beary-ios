import UIKit

// O-2 拆分：详情回锚／脚部刷新／模块页搭建／滚动层（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {


    /// 详情打开时记下该篇相对视口的位置：日记列表已撤，无行可锚，恒返回 nil
    /// （关闭时不恢复，保留签名只为容器调用点不动）。
    func detailReturnAnchor(for entryId: String) -> CGFloat? {
        return nil
    }


    /// 照片墙来源的详情返回锚点：问照片页要该篇首张照片的视口位置；
    /// 照片页不在栈上时返回 nil（关闭时不恢复）。
    func photosDetailReturnAnchor(for entryId: String) -> CGFloat? {
        presentedPhotosVC?.detailReturnAnchor(for: entryId)
    }

    /// 照片墙来源的详情关闭恢复：把该篇首张照片放回打开时的视口位置。
    func restorePhotosDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
        presentedPhotosVC?.restoreDetailReturnAnchor(entryId: entryId, viewportOffset: viewportOffset)
    }

    /// 详情关闭时把该篇放回打开时的视口位置：日记列表已撤，无行可恢复——no-op
    /// （保留签名只为容器调用点不动）。
    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
    }

    /// 模块层装配（本页唯一“脚部”）：模块组 → 照片墙 → 地图行，顺序与旧脚部一致；
    /// 状态脚部（加载／空态／失败）已随日记列表撤掉，失败态由模块重试行承载。
    func refreshFooter() {
        guard isViewLoaded, viewerUserIdValue != nil else { return }
        let footerWidth = headerWidthValue > 0 ? headerWidthValue : moduleScrollView.bounds.width
        guard footerWidth > 0 else { return }
        let photosView = makePhotosFooterView()
        if !mapEntryInternalConstraintsActivated {
            mapEntryRow.addSubview(mapEntryMark)
            mapEntryRow.addSubview(mapEntryLabel)
            mapEntryRow.addSubview(mapEntryChevronView)
            mapEntryRow.addSubview(mapThumbnailView)
            mapEntryRow.addSubview(mapEntryButton)
            NSLayoutConstraint.activate([
                mapEntryMark.leadingAnchor.constraint(equalTo: mapEntryRow.leadingAnchor),
                mapEntryMark.centerYAnchor.constraint(equalTo: mapEntryLabel.centerYAnchor),
                mapEntryLabel.leadingAnchor.constraint(equalTo: mapEntryMark.trailingAnchor, constant: BearySpace.sm),
                mapEntryLabel.topAnchor.constraint(equalTo: mapEntryRow.topAnchor),
                mapEntryLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).bearyPriority998(),
                mapEntryLabel.trailingAnchor.constraint(lessThanOrEqualTo: mapEntryChevronView.leadingAnchor, constant: -BearySpace.sm),
                mapEntryChevronView.trailingAnchor.constraint(equalTo: mapEntryRow.trailingAnchor),
                mapEntryChevronView.centerYAnchor.constraint(equalTo: mapEntryLabel.centerYAnchor),
                mapEntryChevronView.widthAnchor.constraint(equalToConstant: 16),
                mapEntryChevronView.heightAnchor.constraint(equalToConstant: 16),
                mapThumbnailView.topAnchor.constraint(equalTo: mapEntryLabel.bottomAnchor, constant: BearySpace.md),
                mapThumbnailView.leadingAnchor.constraint(equalTo: mapEntryRow.leadingAnchor),
                mapThumbnailView.trailingAnchor.constraint(equalTo: mapEntryRow.trailingAnchor),
                mapThumbnailView.bottomAnchor.constraint(equalTo: mapEntryRow.bottomAnchor),
                mapEntryButton.topAnchor.constraint(equalTo: mapEntryRow.topAnchor),
                mapEntryButton.leadingAnchor.constraint(equalTo: mapEntryRow.leadingAnchor),
                mapEntryButton.trailingAnchor.constraint(equalTo: mapEntryRow.trailingAnchor),
                mapEntryButton.bottomAnchor.constraint(equalTo: mapEntryRow.bottomAnchor),
            ])
            mapEntryInternalConstraintsActivated = true
        }
        // 脚部用 frame 落位（与照片区同机制）：行自身走 frame，
        // 行内子视图仍走上面一次激活的约束（按行 bounds 排布）。
        mapEntryRow.translatesAutoresizingMaskIntoConstraints = true
        layoutModuleLayer(photosView: photosView, footerWidth: footerWidth)
        // 审计-个人页设置：照片墙首次出现补与空态同款 0.26s 淡入（只淡照片区
        // 本身，不整层淡入；缓存视图复用时签名不变不重播；模块组淡入已由
        // renderModules 容器落终值、内卡淡入为唯一一层，本处不重复加）。
        if let photosView = photosView, cachedPhotosFooterSignature != lastPhotosFooterFadeSignature,
           UIAccessibility.isReduceMotionEnabled == false {
            lastPhotosFooterFadeSignature = cachedPhotosFooterSignature
            photosView.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, animations: {
                photosView.alpha = 1
            })
        }
    }


    /// 模块页搭建：模块滚动层（2026-12-10 齿轮与页眉一起撤掉，设置只从抽屉进）。
    /// 抽屉手势已随日记列表一起撤掉，
    /// 模块层即本页本身，不再藏在日记层之下；模块栈约束与卡片搭建一次落位。
    func buildModulesPage() {
        view.addSubview(moduleScrollView)
        NSLayoutConstraint.activate([
            moduleScrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            moduleLeadingConstraint,
            moduleTrailingConstraint,
            moduleScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        updateModuleScrollInsets()
        modulesContainer.addSubview(modulesStack)
        NSLayoutConstraint.activate([
            modulesStack.topAnchor.constraint(equalTo: modulesContainer.topAnchor),
            modulesStack.leadingAnchor.constraint(equalTo: modulesContainer.leadingAnchor),
            modulesStack.trailingAnchor.constraint(equalTo: modulesContainer.trailingAnchor),
            modulesStack.bottomAnchor.constraint(equalTo: modulesContainer.bottomAnchor),
        ])
        buildPersonalModuleCards()
    }

    /// 模块滚动层内边距：底按底栏口径（与旧抽屉铬同值），顶为 0（页眉在滚动层之外）。
    func updateModuleScrollInsets() {
        let bottom = BearyChrome.chromeBottomInset(includesFab: true, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom)
        if moduleScrollView.contentInset.top != 0 || moduleScrollView.contentInset.bottom != bottom {
            moduleScrollView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
            moduleScrollView.scrollIndicatorInsets = moduleScrollView.contentInset
        }
    }

    /// 模块层装配（refreshFooter 调）：
    /// 本人页的模块组／照片区／地图行改装进模块层，与脚部同几何
    /// （模块宽、16 间隔、入口行 12＋48、状态脚部不进模块层）；
    /// 地图行内约束已由 refreshFooter 在本轮先行激活。
    func layoutModuleLayer(photosView: UIView?, footerWidth: CGFloat) {
        guard footerWidth > 0 else { return }
        // 模块约束先关掉再重建（与脚部同款，免得残留）。
        modulesFooterTopConstraint?.isActive = false
        modulesFooterLeadingConstraint?.isActive = false
        modulesFooterWidthConstraint?.isActive = false
        modulesFooterHeightConstraint?.isActive = false
        NSLayoutConstraint.deactivate(modulesEmptyLayoutConstraints)
        modulesEmptyLayoutConstraints.removeAll()
        // Keep visible modules attached during geometry-only refreshes so native
        // controls and canvas gestures retain their in-flight touches.
        var retainedViews: [UIView] = []
        func retain(_ child: UIView) {
            retainedViews.append(child)
            if child.superview !== moduleContentView {
                moduleContentView.addSubview(child)
            }
        }
        func removeObsoleteViews() {
            for child in moduleContentView.subviews where !retainedViews.contains(where: { $0 === child }) {
                child.removeFromSuperview()
            }
        }
        var totalHeight: CGFloat = 0
        // 回顾标题（2026-12-13 Li 定）：常显于模块组上方，个人资料块已去掉；
        // 游客／未登录同样显示，模块组位置不随资料加载跳动。
        reviewTitleTopConstraint?.isActive = false
        reviewTitleLeadingConstraint?.isActive = false
        reviewTitleWidthConstraint?.isActive = false
        reviewTitleHeightConstraint?.isActive = false
        let columnWidth = max(footerWidth - 2 * reviewSectionInset, 0)
        let columnX = (footerWidth - columnWidth) / 2
        let titleHeight = reviewTitleLabel.systemLayoutSizeFitting(
            CGSize(width: columnWidth, height: 0),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        retain(reviewTitleLabel)
        reviewTitleTopConstraint = reviewTitleLabel.topAnchor.constraint(equalTo: moduleContentView.topAnchor, constant: 8)
        reviewTitleLeadingConstraint = reviewTitleLabel.leadingAnchor.constraint(equalTo: moduleContentView.leadingAnchor, constant: columnX)
        reviewTitleWidthConstraint = reviewTitleLabel.widthAnchor.constraint(equalToConstant: columnWidth)
        reviewTitleHeightConstraint = reviewTitleLabel.heightAnchor.constraint(equalToConstant: titleHeight)
        NSLayoutConstraint.activate([
            reviewTitleTopConstraint!,
            reviewTitleLeadingConstraint!,
            reviewTitleWidthConstraint!,
            reviewTitleHeightConstraint!,
        ])
        reviewTitleLabel.frame = CGRect(x: columnX, y: 8, width: columnWidth, height: titleHeight)
        totalHeight += BearySpace.sm + titleHeight + BearySpace.xxxl
        if !modulesEmptyStateView.isTargetHidden {
            // 整页空态：标题下预留区只放空态（坐上三分之一），照片墙与地图行不进页。
            let emptyHeight: CGFloat = 320
            retain(modulesEmptyStateView)
            let emptyFittingHeight = modulesEmptyStateView.systemLayoutSizeFitting(
                CGSize(width: columnWidth, height: 0),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
            // 约束居中（Li 2026-12-16：手设 frame 与 TAMIC=false 打架，
            // 空态歪着）：横向与内容列同宽居中，纵向坐预留区上三分之一。
            modulesEmptyLayoutConstraints = [
                modulesEmptyStateView.centerXAnchor.constraint(equalTo: moduleContentView.centerXAnchor),
                modulesEmptyStateView.widthAnchor.constraint(equalToConstant: columnWidth),
                modulesEmptyStateView.topAnchor.constraint(
                    equalTo: moduleContentView.topAnchor,
                    constant: totalHeight + max(emptyHeight / 3 - emptyFittingHeight / 2, 0)),
            ]
            NSLayoutConstraint.activate(modulesEmptyLayoutConstraints)
            totalHeight += emptyHeight
            moduleContentView.frame = CGRect(x: 0, y: 0, width: footerWidth, height: totalHeight)
            moduleScrollView.contentSize = CGSize(width: footerWidth, height: totalHeight + 16)
            removeObsoleteViews()
            return
        }
        if !reviewMoment.isHidden {
            retain(reviewMoment)
            let weekWidth = min(footerWidth, max(7 * 44, columnWidth))
            reviewMoment.fit(width: weekWidth, inset: (weekWidth - columnWidth) / 2)
            let measured = reviewMoment.systemLayoutSizeFitting(
                CGSize(width: weekWidth, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            reviewMoment.frame = CGRect(x: (footerWidth - weekWidth) / 2, y: totalHeight,
                                        width: weekWidth, height: ceil(measured.height))
            totalHeight += ceil(measured.height) + BearySpace.xxxl
        }
        if !modulesContainer.isHidden {
            let modulesWidth = columnWidth
            let modulesX = columnX
            retain(modulesContainer)
            let modulesHeight = modulesContainer.systemLayoutSizeFitting(
                CGSize(width: modulesWidth, height: 0),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
            modulesFooterTopConstraint = modulesContainer.topAnchor.constraint(equalTo: moduleContentView.topAnchor, constant: totalHeight)
            modulesFooterLeadingConstraint = modulesContainer.leadingAnchor.constraint(equalTo: moduleContentView.leadingAnchor, constant: modulesX)
            modulesFooterWidthConstraint = modulesContainer.widthAnchor.constraint(equalToConstant: modulesWidth)
            modulesFooterHeightConstraint = modulesContainer.heightAnchor.constraint(equalToConstant: modulesHeight)
            NSLayoutConstraint.activate([
                modulesFooterTopConstraint!,
                modulesFooterLeadingConstraint!,
                modulesFooterWidthConstraint!,
                modulesFooterHeightConstraint!,
            ])
            modulesContainer.frame = CGRect(x: modulesX, y: totalHeight, width: modulesWidth, height: modulesHeight)
            totalHeight += modulesHeight
        }
        if let photosView = photosView {
            let photosY = totalHeight > 0 ? totalHeight + BearySpace.xxxl : 0
            photosView.frame = CGRect(x: 0, y: photosY, width: footerWidth, height: photosView.frame.height)
            retain(photosView)
            totalHeight = photosY + photosView.frame.height
        }
        // 人物模块（2026-12-23 Li 定）：照片下、无卡片，标题+箭头内容露出来，
        // 点进人物列表；地图行在其后。签名未变复用同一视图：整层重建
        // 频繁时新建整卡按钮会取消进行中的点按（点不进去）。
        let peopleExposure = BearyPeopleStore.currentExposure()
        if peopleExposure == nil { BearyPeopleStore.requestExposure() }
        let peopleStamp = peopleExposure.flatMap { BearyPeopleStore.PresentationStamp(exposure: $0) }
        let people = BearyPeopleStore.displayedPeople(in: peopleExposure)
        let scope = peopleExposure?.scope
        let peopleSignature = "\(traitCollection.preferredContentSizeCategory.rawValue)|\(peopleStamp?.groupsGeneration ?? -1)|\(peopleStamp?.groupsRevision ?? -1)|\(peopleStamp?.avatarRevision ?? -1)|\(peopleStamp?.namesRevision ?? -1)|\(peopleStamp?.recognition == true)|\(scope?.ownerGeneration ?? 0)|\(Int(footerWidth))|\(people.map { $0.id + $0.name }.joined(separator: ","))|\(scope?.accountId ?? 0)|\(scope?.authEpoch ?? 0)|\(scope?.sessionGeneration ?? 0)|\(scope?.archiveRevision ?? 0)|\(scope?.trashSequence ?? 0)|\(scope?.tombstoneRevision ?? 0)|\(scope?.publicationGeneration ?? 0)|\(scope?.generation ?? 0)"
        let peopleView: UIView?
        if cachedPeopleModuleSignature == peopleSignature, peopleStamp?.isCurrentForPresentation() == true {
            peopleView = cachedPeopleModuleView
        } else {
            let inset = max(0, columnX - BearySpace.lg)
            peopleView = BearyPeopleModule.make(proof: peopleExposure, stamp: peopleStamp, people: people,
                                                 width: footerWidth - 2 * inset,
                                                 onResize: { [weak self] shelf in
                guard let self, self.cachedPeopleModuleView === shelf else { return }
                self.refreshFooter()
            }, onOpen: { [weak self] person in self?.presentReviewPeople(person) })
            cachedPeopleModuleView = peopleView
            cachedPeopleModuleSignature = peopleSignature
        }
        if let peopleView, !peopleView.isHidden, peopleView.frame.height > 0 {
            peopleView.frame.origin = CGPoint(x: max(0, columnX - BearySpace.lg), y: totalHeight + BearySpace.xxxl)
            retain(peopleView)
            totalHeight = peopleView.frame.maxY
        }
        // 地图行无带地点日记隐藏（Li 2026-12-17 定版）：谓词缓存见
        // renderModules（与地图聚合同源）；加载未到齐不露行（防缓存语料
        // 提前露出再跳位），失败/部分态已加载部分有地点照常显。
        if mapEntryHasLocatedEntries && (modulesCorpusComplete || modulesLoadFailed || modulesCorpusPartial) {
            let headerHeight = mapEntryLabel.sizeThatFits(CGSize(width: max(columnWidth - 24 - 16 - 2 * BearySpace.sm, 0), height: .greatestFiniteMagnitude)).height
            let mapHeight = max(headerHeight, 24) + BearySpace.md + 126 // beary-lint: allow — V2 已批准的地图缩略高度
            mapEntryRow.frame = CGRect(x: columnX, y: totalHeight + BearySpace.xxxl, width: columnWidth, height: mapHeight)
            retain(mapEntryRow)
            totalHeight += BearySpace.xxxl + mapHeight
        }
        moduleContentView.frame = CGRect(x: 0, y: 0, width: footerWidth, height: totalHeight)
        moduleScrollView.contentSize = CGSize(width: footerWidth, height: totalHeight + 16)
        removeObsoleteViews()
    }
}
