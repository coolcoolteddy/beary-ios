import UIKit

// O-2 拆分：视图搭建＋尺寸（自 BearyDraftBoxViewController.swift 纯搬移，零行为变化）

extension BearyDraftBoxViewController {

    // MARK: - 视图搭建

    func buildViews() {
        // 自研容器已退役：遮罩（点按关闭）与面板阴影／圆角走系统 sheet；
        // 内容直接挂在 view 上（view 即 sheet 内容，底色透明、走系统液态玻璃）。
        sheetScrollView.showsVerticalScrollIndicator = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        sheetScrollView.delaysContentTouches = false
        sheetScrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(sheetScrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 0
        contentStack.alignment = .fill
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        sheetScrollView.addSubview(contentStack)

        // 系统抓手占位：handleWrapView 只留 14pt 高（顶距 10 + 抓手 4），
        // 与旧把手行同高、标题位置不动；抓手本身由系统 sheet 绘制，
        // 下滑关闭走系统，不再挂自研 pan 手势。
        handleWrapView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            handleWrapView.heightAnchor.constraint(equalToConstant: BearySheetChrome.grabberTop + BearySheetChrome.grabberHeight),
        ])
        // 审计第 10 项：把手行不进滚动栈，改由下方固定头部容器收纳。

        headerWrap.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = NSLocalizedString("timeline.drawer.drafts", comment: "")
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerWrap.addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.centerXAnchor.constraint(equalTo: headerWrap.centerXAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: headerWrap.leadingAnchor, constant: BearySpace.lg),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerWrap.trailingAnchor, constant: -BearySpace.lg),
            // UI 审查二轮第 11 项：把手 14 + 标题区最小 46 = 头部 60（规范顶栏高）；
            // 标题大字号/换行时标题区随字长高（标题底 ≤ 约束撑开），默认 60。
            headerWrap.heightAnchor.constraint(greaterThanOrEqualToConstant: 46),
            titleLabel.topAnchor.constraint(equalTo: headerWrap.topAnchor, constant: BearySpace.tightGap),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: headerWrap.bottomAnchor, constant: -4),
        ])
        // 审计第 10 项（草稿箱部分）：头部固定在面板顶部——把手行与
        // 标题行移出滚动栈，钉在 view 顶部的固定容器内；
        // 滚动区改为从容器下方起，余下内容（副标题起）按原顺序仍在
        // 滚动栈内。标题文案与头高均不动。
        fixedHeaderView.backgroundColor = .clear
        fixedHeaderView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(fixedHeaderView)
        fixedHeaderView.addSubview(handleWrapView)
        fixedHeaderView.addSubview(headerWrap)
        NSLayoutConstraint.activate([
            fixedHeaderView.topAnchor.constraint(equalTo: view.topAnchor),
            fixedHeaderView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            fixedHeaderView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            handleWrapView.topAnchor.constraint(equalTo: fixedHeaderView.topAnchor),
            handleWrapView.leadingAnchor.constraint(equalTo: fixedHeaderView.leadingAnchor),
            handleWrapView.trailingAnchor.constraint(equalTo: fixedHeaderView.trailingAnchor),
            headerWrap.topAnchor.constraint(equalTo: handleWrapView.bottomAnchor),
            headerWrap.leadingAnchor.constraint(equalTo: fixedHeaderView.leadingAnchor),
            headerWrap.trailingAnchor.constraint(equalTo: fixedHeaderView.trailingAnchor),
            headerWrap.bottomAnchor.constraint(equalTo: fixedHeaderView.bottomAnchor),
        ])

        subLabel.font = BearyDynamicType.captionFont()
        subLabel.adjustsFontForContentSizeCategory = true
        subLabel.textColor = BearyColors.gray
        subLabel.textAlignment = .center
        subLabel.numberOfLines = 0
        subWrap.translatesAutoresizingMaskIntoConstraints = false
        subLabel.translatesAutoresizingMaskIntoConstraints = false
        subWrap.addSubview(subLabel)
        NSLayoutConstraint.activate([
            subLabel.topAnchor.constraint(equalTo: subWrap.topAnchor),
            subLabel.bottomAnchor.constraint(equalTo: subWrap.bottomAnchor, constant: -12),
            subLabel.leadingAnchor.constraint(equalTo: subWrap.leadingAnchor),
            subLabel.trailingAnchor.constraint(equalTo: subWrap.trailingAnchor),
        ])
        contentStack.addArrangedSubview(subWrap)

        newButton.setTitle(NSLocalizedString("draftbox.new_diary", comment: ""), for: .normal)
        newButton.setTitleColor(BearyColors.gray, for: .normal)
        newButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        newButton.titleLabel?.adjustsFontForContentSizeCategory = true
        newButton.tintColor = BearyColors.gray
        if let editImage = BearyIconImages.image(named: "icon_edit", pointSize: 13) {
            newButton.setImage(editImage, for: .normal)
        }
        newButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.iconTextGap, bottom: 0, right: 0)
        newButton.contentEdgeInsets = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0) // beary-lint: allow
        // unslop 17：虚线描边改实线（secondaryOutline：1pt line 边框＋
        // surface2 底、圆角 12；虚线只留给拖放区／占位区）。文案、图标、
        // 字号与位置不变，只改描边口径。
        // 弹窗审计 E1-10：新建钮原视觉高约 37（13pt 字 + 上下各 10 内边距），
        // 未达 44。最小 44 高约束补足热区；
        // 外包 wrap 上缘 = 钮上缘、下缘留 12pt 底边距，44 帧完整落在 wrap 内，
        // 不被父容器截断；文案与位置不变，只实线框高一档。
        newButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        newButton.addTarget(self, action: #selector(newDraftTapped), for: .touchUpInside)
        let newWrap = wrapWithBottomPadding(newButton, bottom: 12, horizontal: 16)
        contentStack.addArrangedSubview(newWrap)

        // 删除撤销条：删卡后出现，6 秒内点“撤销”恢复该篇，超时自动消失。
        undoWrap.isHidden = true
        undoWrap.translatesAutoresizingMaskIntoConstraints = false
        undoBar.backgroundColor = BearyColors.surface2
        undoBar.layer.cornerRadius = BearyCorners.single
        undoBar.layer.masksToBounds = true
        undoBar.translatesAutoresizingMaskIntoConstraints = false
        undoLabel.text = NSLocalizedString("draftbox.deleted", comment: "")
        undoLabel.font = BearyDynamicType.secondaryFont()
        undoLabel.adjustsFontForContentSizeCategory = true
        undoLabel.textColor = BearyColors.ink
        undoLabel.translatesAutoresizingMaskIntoConstraints = false
        undoButton.setTitle(NSLocalizedString("common.undo", comment: ""), for: .normal)
        undoButton.setTitleColor(BearyColors.ink, for: .normal)
        undoButton.titleLabel?.font = BearyDynamicType.buttonCompactFont()
        undoButton.titleLabel?.adjustsFontForContentSizeCategory = true
        undoButton.translatesAutoresizingMaskIntoConstraints = false
        undoButton.addTarget(self, action: #selector(undoDeleteTapped), for: .touchUpInside)
        undoButton.bearyAddPressFeedback()
        // 弹窗审计 E1-10：撤销为纯文字约 19 高，未达 44。BearyHit44Button 扩热区
        // + 最小 44 高约束；undoBar 同补最小 44 高——否则 44 帧会超出约 41 高的
        // bar、上缘被 undoWrap 截断（wrap 上缘 = bar 上缘、无上边距）。
        // bar 高 44 时 label 上下 12 约束仍成立，文案居中位置基本不动。
        undoButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        undoBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        undoWrap.addSubview(undoBar)
        undoBar.addSubview(undoLabel)
        undoBar.addSubview(undoButton)
        NSLayoutConstraint.activate([
            undoBar.topAnchor.constraint(equalTo: undoWrap.topAnchor),
            undoBar.bottomAnchor.constraint(equalTo: undoWrap.bottomAnchor, constant: -12),
            undoBar.leadingAnchor.constraint(equalTo: undoWrap.leadingAnchor, constant: 16),
            undoBar.trailingAnchor.constraint(equalTo: undoWrap.trailingAnchor, constant: -16),
            undoLabel.leadingAnchor.constraint(equalTo: undoBar.leadingAnchor, constant: BearySpace.cardInset),
            undoLabel.topAnchor.constraint(equalTo: undoBar.topAnchor, constant: 12),
            undoLabel.bottomAnchor.constraint(equalTo: undoBar.bottomAnchor, constant: -12),
            undoButton.trailingAnchor.constraint(equalTo: undoBar.trailingAnchor, constant: -BearySpace.cardInset),
            undoButton.centerYAnchor.constraint(equalTo: undoBar.centerYAnchor),
            undoButton.leadingAnchor.constraint(greaterThanOrEqualTo: undoLabel.trailingAnchor, constant: 8),
        ])
        contentStack.addArrangedSubview(undoWrap)

        listStack.axis = .vertical
        listStack.spacing = 10 // beary-lint: allow
        listStack.alignment = .fill
        listStack.translatesAutoresizingMaskIntoConstraints = false
        listWrap.translatesAutoresizingMaskIntoConstraints = false
        listWrap.addSubview(listStack)
        NSLayoutConstraint.activate([
            listStack.topAnchor.constraint(equalTo: listWrap.topAnchor, constant: 2),
            listStack.bottomAnchor.constraint(equalTo: listWrap.bottomAnchor, constant: -4),
            listStack.leadingAnchor.constraint(equalTo: listWrap.leadingAnchor, constant: 16),
            listStack.trailingAnchor.constraint(equalTo: listWrap.trailingAnchor, constant: -16),
        ])
        contentStack.addArrangedSubview(listWrap)

        bottomSpacer.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(bottomSpacer)
    }

    private func wrapWithBottomPadding(_ inner: UIView, bottom: CGFloat, horizontal: CGFloat = 0) -> UIView {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        inner.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: wrap.topAnchor),
            inner.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -bottom),
            inner.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: horizontal),
            inner.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -horizontal),
        ])
        return wrap
    }

    func buildConstraints() {
        NSLayoutConstraint.activate([
            // 审计第 10 项：滚动区从固定头部下方起，不再盖住头部。
            sheetScrollView.topAnchor.constraint(equalTo: fixedHeaderView.bottomAnchor),
            sheetScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            sheetScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sheetScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: sheetScrollView.contentLayoutGuide.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: sheetScrollView.contentLayoutGuide.bottomAnchor),
            contentStack.leadingAnchor.constraint(equalTo: sheetScrollView.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: sheetScrollView.contentLayoutGuide.trailingAnchor),
            contentStack.widthAnchor.constraint(equalTo: sheetScrollView.frameLayoutGuide.widthAnchor),
        ])
    }

    // MARK: - 尺寸（系统 sheet 定高口径，见 BearySystemSheetSizing）

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高；宽/字号档变化时跟帧补齐。
    /// extraBottomInset 只在进场前（未进窗口、安全区为 0）用调用方的安全区补齐。
    /// 第 13 项：面板高度按内容算，320 只作封顶；量不到（未布局／内容未就绪）
    /// 时保持原高（旧 draftBoxContentHeight 同款守卫）。
    /// 审计第 8 轮第 5 项：首轮数据未到时量的是加载态，面板保持加载态高；
    /// 回包后由 loadDrafts 完成回调再量一次，detent 经 refreshDetentsIfNeeded
    /// 一段动画过渡到内容态，顶边不跳。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = view.bounds.width > 0 ? view.bounds.width : 375
        let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        // 审计第 10 项：面板总高 = 固定头部高（把手占位 + 标题行）+ 滚动内容高；
        // 头部已移出滚动栈，故此处须把两部分相加，否则面板会矮一截。
        let headerHeight = fixedHeaderView.systemLayoutSizeFitting(
            target,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        let contentHeight = contentStack.systemLayoutSizeFitting(
            target,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        let fittingHeight = headerHeight + contentHeight
        guard fittingHeight > 100 else { return }
        let height = min(fittingHeight, draftBoxMaxHeight) + extraBottomInset
        let preferred = CGSize(width: width, height: ceil(height))
        if preferredContentSize != preferred {
            preferredContentSize = preferred
            BearySystemSheet.refreshDetentsIfNeeded(for: self)
        }
    }

    func updateBottomSpacer() {
        // 网页 sheet 底部内边距：14 + safe-area；滚动内容底边留出同样空间。
        let height = 14 + view.safeAreaInsets.bottom
        if let spacerConstraint = bottomSpacerHeight {
            if abs(spacerConstraint.constant - height) > 0.5 {
                spacerConstraint.constant = height
            }
        } else {
            let spacerConstraint = bottomSpacer.heightAnchor.constraint(equalToConstant: height)
            spacerConstraint.isActive = true
            bottomSpacerHeight = spacerConstraint
        }
    }

}
