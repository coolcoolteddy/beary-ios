import UIKit

// O-2 拆分：详情回锚／脚部刷新／模块页搭建／滚动层（自 BearyProfileViewController.swift 纯搬移，零行为变化）

/// 身份顶栏度量（裸数值一律收这里，不散落各处）。
enum BearyProfileIdentityMetrics {
    /// 头像直径（个人页顶栏，64pt）。
    static let avatarDiameter: CGFloat = 64
    /// 头像到名字列的间距。
    static let avatarNameGap: CGFloat = 12
    /// 名字到 @handle 的间距。
    static let nameHandleGap: CGFloat = 2
    /// 顶行（头像＋名字列）到签名的间距。
    static let topRowSignatureGap: CGFloat = 10
    /// 签名到加入日期的间距。
    static let signatureJoinedGap: CGFloat = 4
    /// 身份块到模块组的间距（与模块组到照片区的 16 同档）。
    static let identityModulesGap: CGFloat = 16
}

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
            mapEntryRow.addSubview(mapEntryIconView)
            mapEntryRow.addSubview(mapEntryLabel)
            mapEntryRow.addSubview(mapEntryChevronView)
            mapEntryRow.addSubview(mapEntryButton)
            NSLayoutConstraint.activate([
                mapEntryIconView.leadingAnchor.constraint(equalTo: mapEntryRow.leadingAnchor, constant: 14),
                mapEntryIconView.centerYAnchor.constraint(equalTo: mapEntryRow.centerYAnchor),
                mapEntryIconView.widthAnchor.constraint(equalToConstant: 20),
                mapEntryIconView.heightAnchor.constraint(equalToConstant: 20),
                mapEntryLabel.leadingAnchor.constraint(equalTo: mapEntryIconView.trailingAnchor, constant: 10),
                mapEntryLabel.centerYAnchor.constraint(equalTo: mapEntryRow.centerYAnchor),
                mapEntryChevronView.trailingAnchor.constraint(equalTo: mapEntryRow.trailingAnchor, constant: -14),
                mapEntryChevronView.centerYAnchor.constraint(equalTo: mapEntryRow.centerYAnchor),
                mapEntryChevronView.widthAnchor.constraint(equalToConstant: 16),
                mapEntryChevronView.heightAnchor.constraint(equalToConstant: 16),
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
        // renderModules 的 fadeInViewIfAppearing 覆盖，本处不重复加）。
        if let photosView = photosView, cachedPhotosFooterSignature != lastPhotosFooterFadeSignature,
           UIAccessibility.isReduceMotionEnabled == false {
            lastPhotosFooterFadeSignature = cachedPhotosFooterSignature
            photosView.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, animations: {
                photosView.alpha = 1
            })
        }
    }


    /// 身份顶栏搭建（2026-12-10 Li 定加回，紧凑版）：头像＋名字＋@handle 在上，
    /// 签名和加入日期小字在下；未加载／游客／失败／已注销时整块 hidden，
    /// layoutModuleLayer 内 0 高不占位。只建一次，内容由 renderIdentity 填。
    func buildIdentityHeader() {
        identityHeaderView.translatesAutoresizingMaskIntoConstraints = false
        identityHeaderView.isHidden = true
        let topRow = UIView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        identityAvatarView.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(identityAvatarView)
        let nameStack = UIStackView(arrangedSubviews: [identityNameLabel, identityHandleLabel])
        nameStack.axis = .vertical
        nameStack.spacing = BearyProfileIdentityMetrics.nameHandleGap
        nameStack.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(nameStack)
        // 大字号下名字栈可能高过头像：顶行高取两者较大者，名字栈上下不出界、
        // 与头像同以顶行中线居中，签名随顶行撑高下移，不被名字盖住。
        NSLayoutConstraint.activate([
            identityAvatarView.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            identityAvatarView.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            identityAvatarView.widthAnchor.constraint(equalToConstant: BearyProfileIdentityMetrics.avatarDiameter),
            identityAvatarView.heightAnchor.constraint(equalToConstant: BearyProfileIdentityMetrics.avatarDiameter),
            identityAvatarView.topAnchor.constraint(greaterThanOrEqualTo: topRow.topAnchor),
            identityAvatarView.bottomAnchor.constraint(lessThanOrEqualTo: topRow.bottomAnchor),
            nameStack.leadingAnchor.constraint(equalTo: identityAvatarView.trailingAnchor, constant: BearyProfileIdentityMetrics.avatarNameGap),
            nameStack.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            nameStack.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            nameStack.topAnchor.constraint(greaterThanOrEqualTo: topRow.topAnchor),
            nameStack.bottomAnchor.constraint(lessThanOrEqualTo: topRow.bottomAnchor),
            topRow.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyProfileIdentityMetrics.avatarDiameter),
            topRow.heightAnchor.constraint(greaterThanOrEqualTo: nameStack.heightAnchor),
        ])
        identityNameLabel.font = BearyDynamicType.heroNameFont()
        identityNameLabel.adjustsFontForContentSizeCategory = true
        identityNameLabel.textColor = BearyColors.ink
        identityNameLabel.numberOfLines = 2
        identityNameLabel.lineBreakMode = .byTruncatingTail
        identityNameLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        identityHandleLabel.font = BearyDynamicType.secondaryFont()
        identityHandleLabel.adjustsFontForContentSizeCategory = true
        identityHandleLabel.textColor = BearyColors.gray
        identityHandleLabel.numberOfLines = 2
        identityHandleLabel.lineBreakMode = .byTruncatingTail
        identityHandleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        identitySignatureLabel.font = BearyDynamicType.secondaryFont()
        identitySignatureLabel.adjustsFontForContentSizeCategory = true
        identitySignatureLabel.textColor = BearyColors.gray
        // polish-p1-17：签名全文换行不截断，加入日期换行保年份完整；
        // 两行均补 adjusts 跟随字号档（默认字号下视觉不变）。
        identitySignatureLabel.numberOfLines = 0
        identitySignatureLabel.lineBreakMode = .byWordWrapping
        identityJoinedLabel.font = BearyDynamicType.captionFont()
        identityJoinedLabel.adjustsFontForContentSizeCategory = true
        identityJoinedLabel.textColor = BearyColors.gray
        identityJoinedLabel.numberOfLines = 0
        identityJoinedLabel.lineBreakMode = .byWordWrapping
        let stack = UIStackView(arrangedSubviews: [topRow, identitySignatureLabel, identityJoinedLabel])
        stack.axis = .vertical
        stack.spacing = BearyProfileIdentityMetrics.topRowSignatureGap
        stack.setCustomSpacing(BearyProfileIdentityMetrics.signatureJoinedGap, after: identitySignatureLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        identityHeaderView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: identityHeaderView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: identityHeaderView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: identityHeaderView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: identityHeaderView.bottomAnchor),
        ])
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
        buildIdentityHeader()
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
        moduleContentView.subviews.forEach { $0.removeFromSuperview() }
        var totalHeight: CGFloat = 0
        // 身份顶栏（2026-12-10 加回）：有资料时放模块组上方，紧凑版；
        // 未加载／游客／失败／已注销时 0 高不占位，模块组仍顶格。
        identityTopConstraint?.isActive = false
        identityLeadingConstraint?.isActive = false
        identityWidthConstraint?.isActive = false
        identityHeightConstraint?.isActive = false
        let columnWidth = isDesktopColumn ? footerWidth : max(footerWidth - 32, 0)
        let columnX = (footerWidth - columnWidth) / 2
        if identityProfile != nil {
            let identityHeight = identityHeaderView.systemLayoutSizeFitting(
                CGSize(width: columnWidth, height: 0),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
            moduleContentView.addSubview(identityHeaderView)
            identityTopConstraint = identityHeaderView.topAnchor.constraint(equalTo: moduleContentView.topAnchor)
            identityLeadingConstraint = identityHeaderView.leadingAnchor.constraint(equalTo: moduleContentView.leadingAnchor, constant: columnX)
            identityWidthConstraint = identityHeaderView.widthAnchor.constraint(equalToConstant: columnWidth)
            identityHeightConstraint = identityHeaderView.heightAnchor.constraint(equalToConstant: identityHeight)
            NSLayoutConstraint.activate([
                identityTopConstraint!,
                identityLeadingConstraint!,
                identityWidthConstraint!,
                identityHeightConstraint!,
            ])
            identityHeaderView.frame = CGRect(x: columnX, y: 0, width: columnWidth, height: identityHeight)
            totalHeight += identityHeight + BearyProfileIdentityMetrics.identityModulesGap
        }
        if !modulesContainer.isHidden {
            let modulesWidth = columnWidth
            let modulesX = columnX
            moduleContentView.addSubview(modulesContainer)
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
            let photosY = totalHeight > 0 ? totalHeight + 16 : 0
            photosView.frame = CGRect(x: 0, y: photosY, width: footerWidth, height: photosView.frame.height)
            moduleContentView.addSubview(photosView)
            totalHeight = photosY + photosView.frame.height
        }
        mapEntryRow.frame = CGRect(x: 20, y: totalHeight + 12, width: max(footerWidth - 40, 0), height: 48)
        moduleContentView.addSubview(mapEntryRow)
        totalHeight += 12 + 48
        moduleContentView.frame = CGRect(x: 0, y: 0, width: footerWidth, height: totalHeight)
        moduleScrollView.contentSize = CGSize(width: footerWidth, height: totalHeight + 16)
    }
}
