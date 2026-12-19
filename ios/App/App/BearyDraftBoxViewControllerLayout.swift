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
        // B 更轻版：底部留白只由 spacer 一份算（高度见 updateBottomSpacer，
        // 已含安全区处置），滚动区不再叠加安全区 inset，否则单条时
        // 安全区那份全堆成行下空白（2026-12-20 真机约 47pt）。
        sheetScrollView.contentInsetAdjustmentBehavior = .never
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
        // v3 更轻版（2026-12-17）：标题左对齐＋灰色份数，右上「＋新建」小胶囊；
        // 删「共 N 份 · 仅保存在本设备」副行与整宽新建钮，B 更轻版去头部线。
        titleLabel.text = NSLocalizedString("timeline.drawer.drafts", comment: "")
        titleLabel.font = BearyDynamicType.sheetTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .left
        // 大字号／长文案：标题最多两行换行不截断，压缩优先级最高；
        // 先压灰色份数，再动标题与新建胶囊。
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerWrap.addSubview(titleLabel)
        countLabel.font = BearyDynamicType.captionFont()
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = BearyColors.gray
        countLabel.numberOfLines = 1
        countLabel.lineBreakMode = .byTruncatingTail
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        headerWrap.addSubview(countLabel)
        newButton.setTitle(NSLocalizedString("draftbox.new_short", comment: ""), for: .normal)
        newButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        newButton.setContentHuggingPriority(.required, for: .horizontal)
        newButton.setTitleColor(BearyColors.ink, for: .normal)
        newButton.titleLabel?.adjustsFontForContentSizeCategory = true
        newButton.tintColor = BearyColors.ink
        if let plusImage = BearyIconImages.image(named: "icon_plus", pointSize: 13) {
            newButton.setImage(plusImage, for: .normal)
        }
        newButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.iconTextGap, bottom: 0, right: 0)
        newButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.md, bottom: 0, right: BearySpace.md) // beary-lint: allow
        newButton.layer.cornerRadius = 999
        newButton.layer.masksToBounds = true
        // 视觉高 36（compact 档），热区由 BearyHit44Button 扩到 44。
        newButton.titleLabel?.numberOfLines = 1
        newButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        // B 更轻版：胶囊宽下限钉死（预览 76 宽），不靠 intrinsic 猜宽——
        // 真机曾整颗不可见，宽被压到零时底色与字一并消失。
        newButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 76).isActive = true
        newButton.accessibilityLabel = NSLocalizedString("draftbox.new_draft_accessibility", comment: "")
        newButton.addTarget(self, action: #selector(newDraftTapped), for: .touchUpInside)
        newButton.translatesAutoresizingMaskIntoConstraints = false
        headerWrap.addSubview(newButton)
        // 等高 999 防约束欠定被 solver 撑高挤掉滚动区（同抽屉头行根因）。
        let headerPreferredHeight = headerWrap.heightAnchor.constraint(equalToConstant: 46)
        headerPreferredHeight.priority = UILayoutPriority(999)
        headerPreferredHeight.isActive = true
        NSLayoutConstraint.activate([
            headerWrap.heightAnchor.constraint(greaterThanOrEqualToConstant: 46),
            titleLabel.leadingAnchor.constraint(equalTo: headerWrap.leadingAnchor, constant: 16),
            titleLabel.centerYAnchor.constraint(equalTo: headerWrap.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: headerWrap.topAnchor, constant: BearySpace.tightGap),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: headerWrap.bottomAnchor, constant: -4),
            countLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: BearySpace.sm),
            countLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: newButton.leadingAnchor, constant: -BearySpace.sm),
            newButton.trailingAnchor.constraint(equalTo: headerWrap.trailingAnchor, constant: -16),
            newButton.centerYAnchor.constraint(equalTo: headerWrap.centerYAnchor),
        ])
        // 审计第 10 项（草稿箱部分）：头部固定在面板顶部——把手行与
        // 标题行移出滚动栈，钉在 view 顶部的固定容器内；
        // 滚动区改为从容器下方起，余下内容按原顺序仍在滚动栈内。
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
        listStack.spacing = 0
        listStack.alignment = .fill
        listStack.translatesAutoresizingMaskIntoConstraints = false
        listWrap.translatesAutoresizingMaskIntoConstraints = false
        listWrap.addSubview(listStack)
        NSLayoutConstraint.activate([
            listStack.topAnchor.constraint(equalTo: listWrap.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: listWrap.bottomAnchor),
            listStack.leadingAnchor.constraint(equalTo: listWrap.leadingAnchor, constant: 16),
            listStack.trailingAnchor.constraint(equalTo: listWrap.trailingAnchor, constant: -16),
        ])
        contentStack.addArrangedSubview(listWrap)

        bottomSpacer.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(bottomSpacer)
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
        // 底部留白已含在内容 spacer 里（updateBottomSpacer 按窗口安全区
        // 算，见下），量高不再另加安全区（extraBottomInset 只作协议
        // 兼容，不叠加，防双算底部空隙）。
        _ = extraBottomInset
        let height = min(fittingHeight, draftBoxMaxHeight)
        let preferred = CGSize(width: width, height: ceil(height))
        if preferredContentSize != preferred {
            preferredContentSize = preferred
            BearySystemSheet.refreshDetentsIfNeeded(for: self)
        }
    }

    func updateBottomSpacer() {
        // 底部留白取 spacer 16 与安全区处置的较大者，不相加防虚胖：
        // 悬浮卡底边距屏底 floatingMargin（8），窗口安全区 34 的机型
        // 需卡内 26 才能让末行下沿落在指示区上沿之外（8+26=34），
        // 多条滚到底末行与垃圾桶热区不压 Home Indicator 区；
        // 无指示区/iPad 安全区为 0 时回落 16，与其他 sheet 的
        // floatingBottomSafeArea 口径一致。单条量高含此 spacer，
        // detent 随之贴合，不另加一份。
        let windowSafeBottom = view.window?.safeAreaInsets.bottom ?? 0
        let height = max(BearySystemSheet.floatingBottomSafeArea,
                         windowSafeBottom - BearySheetChrome.floatingMargin)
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
