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
        #if DEBUG
        reviewForegroundProbe?.footers += 1
        #endif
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


    /// 模块页搭建：模块滚动层（2026-12-10 齿轮与页眉一起撤掉）。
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
        modulesStack.spacing = 48 // beary-lint: allow — Review journal section rhythm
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
    func layoutModuleLayer(photosView: UIView?, footerWidth: CGFloat, withdrawalOnly: Bool = false) {
        guard footerWidth > 0 else { return }
        #if DEBUG
        defer { reviewForegroundProbe?.didLayout(withdrawalOnly: withdrawalOnly) }
        #endif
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
            if !withdrawalOnly, child.superview !== moduleContentView {
                moduleContentView.addSubview(child)
            }
        }
        func removeObsoleteViews() {
            for child in moduleContentView.subviews where !retainedViews.contains(where: { $0 === child }) {
                child.removeFromSuperview()
            }
        }
        // Empty and preparing states use the same title-only layout path.
        func finishPlaceholderLayout(_ totalHeight: CGFloat) {
            moduleContentView.frame = CGRect(x: 0, y: 0, width: footerWidth, height: totalHeight)
            moduleScrollView.contentSize = CGSize(width: footerWidth, height: totalHeight + 16)
            removeObsoleteViews()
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
        let textWidth = max(0, columnWidth - 52)
        let titleHeight = reviewTitleLabel.systemLayoutSizeFitting(
            CGSize(width: textWidth, height: 0),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        retain(reviewTitleLabel)
        retain(sprout.button)
        sprout.button.frame = CGRect(x: columnX + columnWidth - 44, y: 8 + max(0, (titleHeight - 44) / 2), width: 44, height: 44)
        reviewTitleTopConstraint = reviewTitleLabel.topAnchor.constraint(equalTo: moduleContentView.topAnchor, constant: 8)
        reviewTitleLeadingConstraint = reviewTitleLabel.leadingAnchor.constraint(equalTo: moduleContentView.leadingAnchor, constant: columnX)
        reviewTitleWidthConstraint = reviewTitleLabel.widthAnchor.constraint(equalToConstant: textWidth)
        reviewTitleHeightConstraint = reviewTitleLabel.heightAnchor.constraint(equalToConstant: titleHeight)
        NSLayoutConstraint.activate([
            reviewTitleTopConstraint!,
            reviewTitleLeadingConstraint!,
            reviewTitleWidthConstraint!,
            reviewTitleHeightConstraint!,
        ])
        reviewTitleLabel.frame = CGRect(x: columnX, y: 8, width: textWidth, height: titleHeight)
        totalHeight += BearySpace.sm + titleHeight + BearySpace.xxl
        if !modulesEmptyStateView.isTargetHidden, !withdrawalOnly || modulesEmptyStateView.superview === moduleContentView {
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
            finishPlaceholderLayout(totalHeight)
            return
        }
        // Do not publish lower sections while the first authorized week is
        // still being prepared. The proven empty and failure routes above/
        // below retain their own existing geometry and never invent a date.
        let preparingFirstWeek = modulesCorpusComplete && photoSourceIsCurrent
            && (reviewPhotoPending != nil || reviewWeekPending)
        let readingFirstCorpus = !modulesCorpusComplete && modulesRetrying
        // A resumed week has already withdrawn its private preview. Do not
        // collapse the entire settled page into the cold-start placeholder
        // while that preview is being rebuilt for the same current source.
        let resumingAttachedModules = reviewActivationHandled && modulesCorpusComplete && photoSourceIsCurrent
            && reviewInactiveSource != nil && reviewInactiveSource === photoSource
            && modulesContainer.superview === moduleContentView && !modulesContainer.isHidden
        if !withdrawalOnly, isOwnProfile, !modulesCorpusPartial, !modulesLoadFailed,
           !resumingAttachedModules, reviewMoment.isHidden, preparingFirstWeek || readingFirstCorpus {
            retain(reviewPreparingLabel)
            let height = ceil(reviewPreparingLabel.sizeThatFits(
                CGSize(width: columnWidth, height: .greatestFiniteMagnitude)).height)
            reviewPreparingLabel.frame = CGRect(x: columnX, y: totalHeight, width: columnWidth, height: height)
            totalHeight += height
            finishPlaceholderLayout(totalHeight)
            return
        }
        if !withdrawalOnly, !reviewMoment.isHidden {
            retain(reviewMoment)
            let weekWidth = min(footerWidth, max(7 * 44, columnWidth))
            reviewMoment.fit(width: weekWidth, inset: (weekWidth - columnWidth) / 2)
            let measured = reviewMoment.systemLayoutSizeFitting(
                CGSize(width: weekWidth, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            reviewMoment.frame = CGRect(x: (footerWidth - weekWidth) / 2, y: totalHeight,
                                        width: weekWidth, height: ceil(measured.height))
            totalHeight += ceil(measured.height) + 32 // beary-lint: allow — .module.rhythm
        }
        if !modulesContainer.isHidden, !withdrawalOnly || modulesContainer.superview === moduleContentView {
            let modulesWidth = columnWidth
            let modulesX = columnX
            retain(modulesContainer)
            updateStatsGridLayout(width: modulesWidth)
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
            let photosY = totalHeight > 0 ? totalHeight + modulesStack.spacing : 0
            photosView.frame = CGRect(x: 0, y: photosY, width: footerWidth, height: photosView.frame.height)
            retain(photosView)
            totalHeight = photosY + photosView.frame.height
        }
        // The pre-uncover pass may only reposition attached, authorized views.
        if !withdrawalOnly {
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
                                                      contentSizeCategory: traitCollection.preferredContentSizeCategory,
                                                     onResize: { [weak self] shelf in
                    guard let self, self.cachedPeopleModuleView === shelf else { return }
                    self.refreshFooter()
                }, onOpen: { [weak self] person in self?.presentReviewPeople(person) })
                cachedPeopleModuleView = peopleView
                cachedPeopleModuleSignature = peopleSignature
            }
            if let peopleView, !peopleView.isHidden, peopleView.frame.height > 0 {
                peopleView.frame.origin = CGPoint(x: max(0, columnX - BearySpace.lg), y: totalHeight + modulesStack.spacing)
                retain(peopleView)
                totalHeight = peopleView.frame.maxY
            }
        }
        // 地图行无带地点日记隐藏（Li 2026-12-17 定版）：谓词缓存见
        // renderModules（与地图聚合同源）；加载未到齐不露行（防缓存语料
        // 提前露出再跳位），失败/部分态已加载部分有地点照常显。
        if mapEntryHasLocatedEntries && (modulesCorpusComplete || modulesLoadFailed || modulesCorpusPartial),
           !withdrawalOnly || mapEntryRow.superview === moduleContentView {
            let headerHeight = mapEntryLabel.sizeThatFits(CGSize(width: max(columnWidth - 24 - 16 - 2 * BearySpace.sm, 0), height: .greatestFiniteMagnitude)).height
            let mapHeight = max(headerHeight, 24) + BearySpace.md + 126 // beary-lint: allow — V2 已批准的地图缩略高度
            mapEntryRow.frame = CGRect(x: columnX, y: totalHeight + modulesStack.spacing, width: columnWidth, height: mapHeight)
            retain(mapEntryRow)
            totalHeight += modulesStack.spacing + mapHeight
        }
        moduleContentView.frame = CGRect(x: 0, y: 0, width: footerWidth, height: totalHeight)
        moduleScrollView.contentSize = CGSize(width: footerWidth, height: totalHeight + 16)
        removeObsoleteViews()
    }
}

#if DEBUG
// Only the offline simulator probe substitutes this label. Expose counts, never row data.
final class BearyReviewForegroundProbe: UILabel {
    weak var owner: BearyProfileViewController?
    var resigns = 0
    var activations = 0
    private var inactiveEvents = 0
    private var shieldEvents = 0
    private var inactiveDepth = 0
    var deferrals = 0
    var footers = 0
    private var layouts = 0
    private var inactiveLayouts = 0
    private var withdrawalFailures = 0

    var clears = 0
    var uncovers = 0
    var activeFirst = 0
    private var drains = 0

    // Sample only a surviving module in the same window. Never scroll, force layout,
    // or substitute another view when the captured one disappears.
    var tracksViewport = false
    private weak var anchor: UIView?
    private weak var originalWindow: UIWindow?
    private var originalConnection: UUID?
    private var before = "-"
    private var drained = "-"
    private var removed = "-"

    private func viewportSample(_ view: UIView?, in window: UIWindow?, requireVisible: Bool = false) -> String? {
        guard let owner, let window, let view, view.window === window else { return nil }
        let scroll = owner.moduleScrollView
        guard view.isDescendant(of: scroll), !window.isHidden else { return nil }
        let frame = view.convert(view.bounds, to: window)
        let viewport = scroll.convert(scroll.bounds, to: window)
        let visible = viewport.intersection(window.bounds.inset(by: window.safeAreaInsets)).intersection(frame)
        var onScreen = visible.width > 0 && visible.height >= 24
        var ancestor: UIView? = view
        while let current = ancestor {
            if current.isHidden || current.alpha <= 0.01 { onScreen = false }
            ancestor = current.superview
        }
        guard onScreen || !requireVisible else { return nil }
        let lower = -scroll.adjustedContentInset.top
        let upper = max(lower, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        let idle = !scroll.isTracking && !scroll.isDragging && !scroll.isDecelerating
        let values = [frame.minY, scroll.contentOffset.y, lower, upper,
                      viewport.minX, viewport.minY, viewport.width, viewport.height]
        let kind = view === owner.statsCard ? "1" : (view === owner.yearCard ? "2" : "3")
        let flags = [idle ? "1" : "0", onScreen ? "1" : "0", kind]
        return (values.map { String(Int(($0 * 10).rounded())) } + flags).joined(separator: ",")
    }

    private func visibleAnchor(in window: UIWindow?) -> UIView? {
        guard let owner else { return nil }
        let candidates: [UIView] = [owner.mapEntryRow, owner.yearCard, owner.statsCard]
        return candidates.first { viewportSample($0, in: window, requireVisible: true) != nil }
    }

    func captureViewport() {
        guard tracksViewport else { return }
        originalWindow = owner?.viewIfLoaded?.window
        originalConnection = (originalWindow?.windowScene?.delegate as? SceneDelegate)?.reviewConnection
        anchor = visibleAnchor(in: originalWindow)
        before = viewportSample(anchor, in: originalWindow) ?? "-"
        drained = "-"
        removed = "-"
    }

    private func withdrawnSample(in window: UIWindow, connection: UUID) -> String {
        guard let owner, originalWindow === window, originalConnection == connection,
              (window.windowScene?.delegate as? SceneDelegate)?.reviewConnection == connection,
              owner.reviewMoment.superview == nil, owner.cachedPeopleModuleView?.superview == nil else {
            withdrawalFailures += 1
            return "-"
        }
        checkWithdrawal(owner, exposureChanged: true)
        return viewportSample(anchor, in: window) ?? "-"
    }

    func didDrainViewport(on window: UIWindow, shield: UIView, connection: UUID) {
        guard tracksViewport else { return }
        drained = withdrawnSample(in: window, connection: connection)
        BearyAppLockScene.observeReviewUncover(on: window, shield: shield) { [weak self, weak window] in
            guard let self, let window else { return }
            self.removed = self.withdrawnSample(in: window, connection: connection)
        }
    }

    var viewportValue: String {
        let current = owner?.viewIfLoaded?.window
        // At the top the week can fill the entire screen. Allow initial range discovery
        // there, but never use a fallback for the captured viewport or returned page.
        let live = resigns == 0 ? (visibleAnchor(in: current) ?? owner?.statsCard) : anchor
        return [accessibilityValue ?? "-", viewportSample(live, in: current) ?? "-", before, drained, removed]
            .joined(separator: "|")
    }

    func didLayout(withdrawalOnly: Bool) {
        if withdrawalOnly {
            drains += 1
            if let owner, let window, BearyAppLockScene.hasInstalledShield(on: window),
               owner.reviewMoment.superview == nil, owner.cachedPeopleModuleView?.superview == nil {
                checkWithdrawal(owner, exposureChanged: false)
            } else {
                withdrawalFailures += 1
            }
        }
        layouts += 1
        if inactiveDepth > 0 { inactiveLayouts += 1 }
    }

    func beginInactiveEvent() {
        inactiveEvents += 1
        inactiveDepth += 1
        if let window = owner?.viewIfLoaded?.window, BearyAppLockScene.hasInstalledShield(on: window) {
            shieldEvents += 1
        }
    }

    func endInactiveEvent(exposureChanged: Bool) {
        inactiveDepth -= 1
        guard let owner else { return }
        checkWithdrawal(owner, exposureChanged: exposureChanged)
    }

    private func checkWithdrawal(_ owner: BearyProfileViewController, exposureChanged: Bool) {
        if exposureChanged && (!owner.thisDayCard.isHidden || !owner.randomCard.isHidden
            || owner.thisDayContentStack.accessibilityLabel != nil) {
            withdrawalFailures += 1
        }
        let moment = owner.reviewMoment
        if owner.reviewWeek != nil || !moment.isHidden || moment.read.accessibilityLabel != nil
            || moment.read.accessibilityValue != nil || moment.placeEntryID != nil || !moment.photos.ids.isEmpty
            || !owner.randomMemoryAXRevoked || !owner.randomPersonMemoryLabel.isHidden || owner.randomPersonMemoryLabel.text != nil
            || owner.randomContentStack.accessibilityLabel != NSLocalizedString("profile.random_walk_title", comment: "") {
            withdrawalFailures += 1
        }
    }

    private var visibleGeneration: Int {
        guard let owner, let window, !window.isHidden, !owner.view.isHidden, owner.view.window === window,
              let exposure = owner.currentReviewExposure(), owner.reviewMoment.window === window,
              !owner.reviewMoment.isHidden, !owner.reviewMoment.bounds.isEmpty, !owner.reviewMoment.read.isHidden,
              owner.reviewMoment.read.accessibilityLabel?.isEmpty == false else { return -1 }
        return exposure.scope.generation
    }

    override var accessibilityValue: String? {
        get {
            [resigns, activations, inactiveEvents, deferrals, footers, layouts, inactiveLayouts,
             withdrawalFailures, visibleGeneration, shieldEvents, uncovers, drains, activeFirst, clears].map(String.init).joined(separator: ",")
        }
        set { super.accessibilityValue = newValue }
    }
}
#endif
