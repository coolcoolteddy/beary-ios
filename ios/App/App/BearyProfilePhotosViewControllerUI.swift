import UIKit

// O-2 拆分：标题／空态／月份跳转（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

extension BearyProfilePhotosViewController {

    /// 08：网格宽按实宽定——仅 iPad 且页面宽度 ≥821 时 600 居中、其余时全宽，与全站
    /// iPad 口径一致；只在目标宽变化时改约束并失效布局，不反复触发。
    func updatePhotosGridWidth() {
        let targetWidth: CGFloat = BearyDesktop.isWide(view.bounds.width) ? BearyDesktop.columnWidth : view.bounds.width
        guard collectionViewWidthConstraint?.constant != targetWidth else { return }
        collectionViewWidthConstraint?.constant = targetWidth
        collectionView.collectionViewLayout.invalidateLayout()
    }

    /// 03：空态按状态分流渲染——照片为 0 时：
    /// 加载期（切号重拉中／仍有下一页）显 D5 的 3 列灰色缩略图占位，
    /// 不写「加载中…」文字、不套日记卡骨架；失败显“照片没加载出来”
    /// ＋空态重试按钮；确认取尽（无更多页）才显“还没有照片”。
    /// 失败分支也要调本函数，不能只往隐藏的网格里插重试节。
    func updateTitleAndEmpty() {
        setTitleTextFaded(String(format: NSLocalizedString("profile.photos.count_title", comment: ""), photosValue.count))
        // 月份节一变即重算跳转条（本函数是各路数据写回后的公共出口）。
        updateMonthJumpStrip()
        // 状态切换渐显（2026-12-15 全 App 硬蹦清查）：只在显隐真变时
        // 走 BearyMotion.setHidden 淡入淡出，同态重复刷新不重播。
        func show(_ view: UIView, _ visible: Bool) {
            guard view.isHidden == visible else { return }
            BearyMotion.setHidden(!visible, on: view)
        }
        guard photosValue.isEmpty else {
            show(emptyStateView, false)
            show(photosLoadingPlaceholderView, false)
            show(collectionView, true)
            return
        }
        show(collectionView, false)
        // r24-#2：切号重拉进行中显加载占位，不把“正在拉新账号照片”画成“没有照片”。
        if isReloadingPhotos {
            show(emptyStateView, false)
            show(photosLoadingPlaceholderView, true)
        } else if photosEmptyLoadFailed {
            show(photosLoadingPlaceholderView, false)
            emptyStateView.configure(
                kind: .error,
                title: NSLocalizedString("photowall.load_failed", comment: ""),
                subtitle: nil,
                iconName: "icon_photos",
                actionTitle: NSLocalizedString("common.retry", comment: ""),
                actionIconName: "icon_refresh",
                onAction: { [weak self] in self?.emptyRetryButtonTapped() }
            )
            show(emptyStateView, true)
        } else if photosHasMore {
            show(emptyStateView, false)
            show(photosLoadingPlaceholderView, true)
        } else {
            show(photosLoadingPlaceholderView, false)
            emptyStateView.configure(
                kind: .empty,
                title: NSLocalizedString("profile.photos.empty_title", comment: ""),
                subtitle: nil,
                iconName: "icon_photos",
                actionTitle: nil
            )
            show(emptyStateView, true)
        }
    }

    /// 体验检查第 11 项：按当前月份节重建跳转条——多于 1 个月节时显
    /// 横向月份 chip（高度 40），单月／无照片时塌到 0 不占位；节 key
    /// 串不变不重建，保跳转条滚动位置（updateTitleAndEmpty 是各路
    /// 数据写回后的公共出口，故跳转条在此处重算）。
    func updateMonthJumpStrip() {
        let sections = photoSections
        for path in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: UICollectionView.elementKindSectionHeader)
            where sections.indices.contains(path.section) {
            let header = collectionView.supplementaryView(forElementKind: UICollectionView.elementKindSectionHeader,
                                                         at: path) as? BearyProfilePhotosMonthHeaderView
            header?.configure(title: printedMonth(path.section))
        }
        let keys = sections.map { $0.key }.joined(separator: ",")
        guard sections.count > 1 else {
            highlightedPrintMonth = nil
            monthJumpStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
            monthJumpScrollView.isHidden = true
            monthJumpHeightConstraint?.constant = 0
            lastMonthJumpKeys = keys
            return
        }
        monthJumpScrollView.isHidden = false
        let chipHeight = max(44, BearyDynamicType.buttonSmallFont().lineHeight.rounded(.up) + BearySpace.sm)
        monthJumpHeightConstraint?.constant = chipHeight + BearySpace.tightGap * 2
        guard keys != lastMonthJumpKeys else { return }
        lastMonthJumpKeys = keys
        monthJumpStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, section) in sections.enumerated() {
            let chip = BearyHit44Button(type: .custom)
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.setTitle(section.title, for: .normal)
            chip.setTitleColor(BearyColors.gray, for: .normal)
            chip.setTitleColor(BearyColors.ink, for: .selected)
            chip.titleLabel?.font = BearyDynamicType.buttonSmallFont()
            chip.titleLabel?.adjustsFontForContentSizeCategory = true
            let underline = ReviewYearUnderline()
            underline.backgroundColor = .clear
            underline.isUserInteractionEnabled = false
            underline.translatesAutoresizingMaskIntoConstraints = false
            chip.addSubview(underline)
            NSLayoutConstraint.activate([
                underline.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: BearySpace.sm),
                underline.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -BearySpace.sm),
                underline.bottomAnchor.constraint(equalTo: chip.bottomAnchor),
                underline.heightAnchor.constraint(equalToConstant: BearySpace.sm),
            ])
            chip.contentEdgeInsets = UIEdgeInsets(top: BearySpace.xs, left: BearySpace.pillHorizontalInset, bottom: BearySpace.xs, right: BearySpace.pillHorizontalInset)
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            chip.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            chip.tag = index
            chip.accessibilityLabel = String(format: NSLocalizedString("profile.photos.jump_to_accessibility", comment: ""), section.title)
            chip.addTarget(self, action: #selector(monthJumpChipTapped(_:)), for: .touchUpInside)
            chip.bearyAddPressFeedback()
            monthJumpStackView.addArrangedSubview(chip)
        }
        highlightedPrintMonth = nil
        markPrintMonth(collectionView.indexPathsForVisibleItems.map(\.section).min() ?? 0)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === collectionView, !monthJumpScrollView.isHidden,
              photoSourceIsCurrent, let first = collectionView.indexPathsForVisibleItems.map(\.section).min() else { return }
        let atEnd = collectionView.contentSize.height > collectionView.bounds.height &&
            collectionView.contentOffset.y + collectionView.bounds.height >= collectionView.contentSize.height - 1
        markPrintMonth(atEnd ? photoSections.count - 1 : first)
    }

    private func markPrintMonth(_ index: Int) {
        guard highlightedPrintMonth != index, photoSections.indices.contains(index),
              monthJumpStackView.arrangedSubviews.indices.contains(index) else { return }
        highlightedPrintMonth = index
        for case let link as UIButton in monthJumpStackView.arrangedSubviews {
            link.isSelected = link.tag == index
            link.accessibilityTraits = link.isSelected ? [.button, .selected] : .button
            link.subviews.first(where: { $0 is ReviewYearUnderline })?.isHidden = !link.isSelected
        }
        let link = monthJumpStackView.arrangedSubviews[index]
        guard !monthJumpScrollView.isDragging, !monthJumpScrollView.isDecelerating, link.bounds.width > 0 else { return }
        monthJumpScrollView.scrollRectToVisible(link.convert(link.bounds, to: monthJumpScrollView),
                                                animated: BearyMotion.animated(true))
    }

    @objc func monthJumpChipTapped(_ sender: UIButton) {
        guard photoSourceIsCurrent else { return }
        markPrintMonth(sender.tag)
        scrollToMonthSection(sender.tag)
    }

    /// 点按月份 chip 滚到对应月份节头——按节 header 的布局位置定
    /// 偏移（不用 scrollToItem，节头会顶到可视区顶沿、header 不被盖住）；
    /// 取不到 header 布局时退回 scrollToItem。
    func scrollToMonthSection(_ section: Int) {
        guard section >= 0, section < photoSections.count else { return }
        collectionView.layoutIfNeeded()
        let indexPath = IndexPath(item: 0, section: section)
        if let attributes = collectionView.layoutAttributesForSupplementaryElement(ofKind: UICollectionView.elementKindSectionHeader, at: indexPath) {
            let topInset = collectionView.adjustedContentInset.top
            let maximum = max(-topInset, collectionView.contentSize.height + collectionView.adjustedContentInset.bottom - collectionView.bounds.height)
            let offset = min(maximum, max(attributes.frame.minY - topInset, -topInset))
            collectionView.setContentOffset(CGPoint(x: 0, y: offset), animated: BearyMotion.animated(true))
        } else {
            collectionView.scrollToItem(at: indexPath, at: .top, animated: BearyMotion.animated(true))
        }
    }
}
