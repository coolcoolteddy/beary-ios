import UIKit

// O-2 拆分：渲染（行视图／拖动手势／菜单）（自 BearyTrashViewController.swift 纯搬移，零行为变化）

extension BearyTrashViewController {

    // MARK: - 渲染（原地更新：只增删行视图，不整列重建、不滚顶）

    func renderStateViews() {
        // 空/失败态淡入只留 BearyStateView 自带一层（isHidden 覆写
        // micro 淡入），本处不再叠第二遍；登录态无自带淡入，保留
        // 本处一层。整页转场期三态一律落终值，不与右滑入叠播。
        let loginWasHidden = loginWrap.isHidden
        let hasItems = trashItems.isEmpty == false
        // 首屏骨架：只在网络首拉在途且尚无行时出；有缓存秒显／静默重拉不出。
        let showSkeleton = false // 纯本地直接显示（Li 2026-12-16）：不出骨架屏
        skeletonStack.isHidden = showSkeleton == false
        for row in skeletonStack.arrangedSubviews {
            (row as? BearyTrashSkeletonRowView)?.setShimmerActive(showSkeleton)
        }
        emptyStateView.isHidden = hasItems || trashLoading || trashFirstLoadFailed || trashLoginEmpty || trashStaleEmpty
        contentStack.setCustomSpacing(emptyStateView.isHidden ? 6 : 0, after: headerRow)
        // 失败态：首拉失败仍是「加载失败」；旧空缓存未确认时同一位置显示
        // 「回收站内容暂时看不了」，重试同走 retryTapped。副文案全站同一句、
        // 图标与带图标重试钮走统一失败态（标题／重试动作不变）。
        // configure 可重调（同样式不重建按钮），此处按当前失败旗取值。
        if trashFirstLoadFailed {
            failureStateView.configure(kind: .error, title: NSLocalizedString("trash.load_failed.title", comment: ""), subtitle: NSLocalizedString("common.network_unstable", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.retryTapped() })
        } else if trashStaleEmpty {
            failureStateView.configure(kind: .error, title: NSLocalizedString("trash.load_failed.unconfirmed", comment: ""), subtitle: NSLocalizedString("common.network_unstable", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.retryTapped() })
        }
        failureStateView.isHidden = (trashFirstLoadFailed == false && trashStaleEmpty == false) || trashLoginEmpty
        loginWrap.isHidden = trashLoginEmpty == false
        // 三态全藏（有行／加载中）wrap 塌掉，不留视口高空白可滚。
        stateWrap.isHidden = emptyStateView.isTargetHidden && failureStateView.isTargetHidden && loginWrap.isHidden
        if BearyMotion.isPageTransitionActive(self) {
            for stateView in [emptyStateView, failureStateView, loginWrap] where stateView.isHidden == false {
                stateView.layer.removeAllAnimations()
                stateView.alpha = 1
            }
        } else if UIAccessibility.isReduceMotionEnabled == false,
                  loginWasHidden, loginWrap.isHidden == false {
            loginWrap.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal) {
                self.loginWrap.alpha = 1
            }
        }
        listStack.isHidden = hasItems == false
        // B-G14: web trash has no trailing "已到底" footer (the list just ends);
        // this page no longer renders one.
        // 一键清空钮有日记才出现；清空在途禁用防重复点按。
        emptyAllButton.isHidden = hasItems == false
        emptyAllButton.isEnabled = trashEmptying == false
        emptyAllButton.alpha = trashEmptying ? 0.5 : 1
        // 空态保留期天数跟随当前 Plus 态（免费 30／Plus 90）。
        refreshTrashEmptyState()
        updateTrashStaleLabel()
    }

    /// C-P1-6：离线标注显隐——仅当 flag 开、本次列表来自本地桶、有保存
    /// 时间且列表非空时亮；静默刷新成功 / 网络首拉成功后标志已清，
    /// 这里自然摘掉。文案走 String Catalog（i18n-guard 口径）；相对
    /// 时间复用全站统一口径 publishedRelativeString（中文存量，英文
    /// 相对时间随本地化 v7 后续批次统一换）。
    func updateTrashStaleLabel() {
        guard BearySnapshotFlags.isDiskSnapshotEnabled,
              trashShowingLocalSnapshot,
              trashItems.isEmpty == false,
              let savedAt = trashSnapshotSavedAt else {
            trashStaleLabel.isHidden = true
            return
        }
        let ms = Int(savedAt.timeIntervalSince1970 * 1000)
        guard let relative = BearyVisibilityText.publishedRelativeString(publishedAtMs: ms) else {
            trashStaleLabel.isHidden = true
            return
        }
        let format = NSLocalizedString("snapshot.stale_data", comment: "")
        trashStaleLabel.text = String(format: format, relative)
        trashStaleLabel.isHidden = false
    }

    /// B4-3：刷新改增量（分页追加仍走 appendListRows，不动）。
    /// 仍在新列表里的行复用原视图——不重建、不重播入场、不丢进行中的按钮态；
    /// 只建新增行（新行走追加同款错峰）、只删消失行，并按新顺序重排。
    /// 回收站条目删后内容不变，复用行只重算 meta 行（日期＋剩余天数，见 A8），其余文案不动；无 identifier 的行无法按键，
    /// 每次刷新重建（服务端条目正常都有 identifier，此为兜底）。
    func updateListRowsIncrementally() {
        // 无 identifier 的旧行未登记在 rowViewsByIdentifier，先移除，随后按新行重建。
        let registeredViews = Set(rowViewsByIdentifier.values.map({ ObjectIdentifier($0) }))
        for arranged in listStack.arrangedSubviews where registeredViews.contains(ObjectIdentifier(arranged)) == false {
            listStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
            rowGIFOverlays[ObjectIdentifier(arranged)]?.clear()
            rowGIFOverlays[ObjectIdentifier(arranged)] = nil
        }
        // 未登记行只有无 identifier 的行：其按钮登记随行重建一并清掉，避免每刷攒一笔已离场按钮。
        restoreEntries.removeAll { $0.entryIdentifier.isEmpty }
        purgeEntries.removeAll { $0.entryIdentifier.isEmpty }
        let newIdentifiers = Set(trashItems.compactMap({ rowIdentifier(of: $0) }))
        for identifier in Array(rowViewsByIdentifier.keys) where newIdentifiers.contains(identifier) == false {
            if let rowView = rowViewsByIdentifier[identifier] {
                listStack.removeArrangedSubview(rowView)
                rowView.removeFromSuperview()
                rowGIFOverlays[ObjectIdentifier(rowView)]?.clear()
                rowGIFOverlays[ObjectIdentifier(rowView)] = nil
            }
            rowViewsByIdentifier[identifier] = nil
            restoreEntries.removeAll(id: identifier)
            purgeEntries.removeAll(id: identifier)
        }
        // 整页转场期／未进窗口时新行只落终值，错峰不与右滑入叠播
        // （数据在转场前到达时动画离屏起播同样会叠进滑入）。
        let staggerEnabled = UIAccessibility.isReduceMotionEnabled == false
            && view.window != nil
            && BearyMotion.isPageTransitionActive(self) == false
        var placedIdentifiers = Set<String>()
        for (index, trashValue) in trashItems.enumerated() {
            if let identifier = rowIdentifier(of: trashValue),
               placedIdentifiers.contains(identifier) == false,
               let existing = rowViewsByIdentifier[identifier] {
                placedIdentifiers.insert(identifier)
                // A8：复用行重算 meta 行（日期＋剩余天数）：建行时算好的
                // “还剩 N 天”跨过天数边界后刷新也不变，现按当前时间重算；
                // 数字变了才做 0.18s 交叉淡变，不变不动，减动效时直接改文案。
                refreshTrashMetaLabel(in: existing, trashValue: trashValue)
                trashBatchSelect?.installAccessibilityEntry(on: existing, entryID: identifier)
                // 已在正确位置不动；否则移到新位置（按新顺序从左到右处理，
                // 每次落位后前 index + 1 行即为最终顺序）。
                if let current = listStack.arrangedSubviews.firstIndex(where: { $0 === existing }),
                   current != index {
                    listStack.removeArrangedSubview(existing)
                    listStack.insertArrangedSubview(existing, at: index)
                }
                continue
            }
            // 新增行（含重复 identifier 的第二行、无 identifier 行）：新建不登记，
            // 避免同一视图被两次移位、同一 identifier 被两行共用。
            let rowView = makeRowView(trashValue: trashValue)
            if let identifier = rowIdentifier(of: trashValue),
               placedIdentifiers.contains(identifier) == false {
                rowViewsByIdentifier[identifier] = rowView
                trashBatchSelect?.installAccessibilityEntry(on: rowView, entryID: identifier)
                placedIdentifiers.insert(identifier)
            }
            listStack.insertArrangedSubview(rowView, at: index)
            if staggerEnabled {
                BearyLoadingUX.staggerIn(rowView, order: index, yOffset: 6, allowUserInteraction: false)
            }
        }
    }

    /// A8：复用行只重算 meta 行文案（TrashText.metaLine 按当前时间现算
    /// 日期与剩余天数），其余内容与按钮态不动；文案不变时不碰视图。
    func refreshTrashMetaLabel(in rowView: UIView, trashValue: TrashItem) {
        guard let metaLabel = rowView.viewWithTag(Self.trashMetaLabelTag) as? UILabel else { return }
        let newText = TrashText.metaLine(trashValue: trashValue)
        guard metaLabel.text != newText else { return }
        if UIAccessibility.isReduceMotionEnabled {
            metaLabel.text = newText
        } else {
            UIView.transition(with: metaLabel, duration: BearyMotion.micro, options: .transitionCrossDissolve, animations: {
                metaLabel.text = newText
            }, completion: nil)
        }
    }

    func appendListRows(_ rows: [TrashItem]) {
        // 分页追加取消错峰（性能口径批 24）：新行直设终值。
        for trashValue in rows {
            let rowView = makeRowView(trashValue: trashValue)
            if let identifier = rowIdentifier(of: trashValue) {
                rowViewsByIdentifier[identifier] = rowView
                trashBatchSelect?.installAccessibilityEntry(on: rowView, entryID: identifier)
            }
            listStack.addArrangedSubview(rowView)
        }
    }

    func rowIdentifier(of trashValue: TrashItem) -> String? {
        let identifier = trashValue.entryIdentifier
        if identifier.isEmpty {
            return nil
        }
        return identifier
    }

    func makeRowView(trashValue: TrashItem) -> UIView {
        // N19 左滑露出删除：登记/批量/栈移除认容器，卡片是容器内
        // 子视图，拖动只动卡片、露出容器内红色删除底（图标＋彻底
        // 删除，右对齐、不可点、读屏隐藏——恢复/删除入口仍在行内
        // 按钮与左滑菜单，松手行为不变：够距弹菜单、不直接删）。
        let containerView = UIView()
        containerView.translatesAutoresizingMaskIntoConstraints = false
        let revealView = UIView()
        revealView.backgroundColor = BearyColors.red
        revealView.layer.cornerRadius = BearyCorners.single
        revealView.isUserInteractionEnabled = false
        revealView.isAccessibilityElement = false
        revealView.accessibilityElementsHidden = true
        revealView.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(revealView)
        let revealStack = UIStackView()
        revealStack.axis = .vertical
        revealStack.alignment = .center
        revealStack.spacing = BearySpace.xs
        revealStack.translatesAutoresizingMaskIntoConstraints = false
        let revealIcon = UIImageView(image: BearyIconImages.image(named: "icon_trash", pointSize: 20))
        revealIcon.tintColor = .white
        revealIcon.contentMode = .scaleAspectFit
        let revealLabel = UILabel()
        revealLabel.text = NSLocalizedString("trash.delete_permanently", comment: "")
        revealLabel.font = BearyDynamicType.captionFont()
        revealLabel.adjustsFontForContentSizeCategory = true
        revealLabel.textColor = .white
        revealLabel.numberOfLines = 0
        revealLabel.textAlignment = .center
        revealStack.addArrangedSubview(revealIcon)
        revealStack.addArrangedSubview(revealLabel)
        revealView.addSubview(revealStack)
        NSLayoutConstraint.activate([
            revealView.topAnchor.constraint(equalTo: containerView.topAnchor),
            revealView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            revealView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            revealView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            revealStack.centerYAnchor.constraint(equalTo: revealView.centerYAnchor),
            revealStack.trailingAnchor.constraint(equalTo: revealView.trailingAnchor, constant: -BearySpace.lg),
            revealStack.widthAnchor.constraint(lessThanOrEqualToConstant: 88),
        ])
        let rowView = UIView()
        rowView.backgroundColor = BearyColors.surface1
        rowView.layer.borderWidth = 0
        rowView.layer.cornerRadius = BearyCorners.single
        rowView.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(rowView)
        NSLayoutConstraint.activate([
            rowView.topAnchor.constraint(equalTo: containerView.topAnchor),
            rowView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            rowView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            rowView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
        ])

        let innerStack = UIStackView()
        innerStack.axis = .vertical
        innerStack.spacing = 0
        innerStack.translatesAutoresizingMaskIntoConstraints = false

        let summaryLabel = BearyActivateLabel()
        summaryLabel.numberOfLines = 2
        summaryLabel.font = BearyDynamicType.diaryBodyFont()
        summaryLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.textColor = BearyColors.ink
        // P3-3：日记摘要长串按字符断行，不溢出；字号行高不动（富文本段落同步见下）。
        summaryLabel.lineBreakMode = .byWordWrapping // polish-p2-1
        // 摘要是日记正文原文，含 [mood:]/[gif:] 记号：走卡片同款渲染，
        // 行高走正文统一口径、字符断行口径与原来一致。
        // 暗格遮罩（2026-12-09 暗格）：暗格篇不传图 keys——摘要已是占位，
        // 行内 GIF 覆盖层也不得把暗格图的首帧画出来。
        let displayImageKeys: [String]? = trashValue.isContentVisible ? trashValue.imageKeys : []
        let summaryStyle = NSMutableParagraphStyle()
        summaryStyle.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
        summaryStyle.lineBreakMode = .byWordWrapping // polish-p2-1
        summaryLabel.attributedText = BearyText.inlineAttributedText(from: trashSummary(trashValue), font: BearyDynamicType.diaryBodyFont(), color: BearyColors.ink, paragraphStyle: summaryStyle, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: displayImageKeys)
        // 摘要内联 GIF 覆盖层（卡片同款）：无本层时 [gif:] 只显首帧静图。
        let gifOverlay = BearyInlineGIFOverlay()
        gifOverlay.attach(to: summaryLabel, gifKeys: displayImageKeys ?? [])
        rowGIFOverlays[ObjectIdentifier(containerView)] = gifOverlay

        summaryLabel.isAccessibilityElement = true
        summaryLabel.accessibilityLabel = trashSummary(trashValue)
        let metaLabel = UILabel()
        metaLabel.numberOfLines = 0
        metaLabel.font = BearyDynamicType.secondaryFont()
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.textColor = BearyColors.gray
        metaLabel.tag = Self.trashMetaLabelTag
        metaLabel.text = TrashText.metaLine(trashValue: trashValue)

        let buttonsRow = UIStackView()
        buttonsRow.axis = .horizontal
        buttonsRow.alignment = .center
        buttonsRow.spacing = BearySpace.sm

        let restoreButton = UIButton(type: .custom)
        restoreButton.setTitle(NSLocalizedString("trash.recheck.restore", comment: ""), for: .normal)
        // C2：恢复钮文字与图标走 ink（此前错用蓝色）；彻底删除保持红。
        // 恢复钮图标用 icon_restore_20：放大看是垃圾桶 + 右侧回旋箭头，字面即“从回收站恢复”，
        // 仅回收站恢复使用该图案的尺寸变体（重试/保存/加载/处理处一律不得用它，见 #224 回退）。
        restoreButton.setTitleColor(BearyColors.ink, for: .normal)
        if let restoreImage = BearyIconImages.image(named: "icon_restore_20", pointSize: 20) {
            restoreButton.setImage(restoreImage, for: .normal)
        }
        restoreButton.imageView?.contentMode = .scaleAspectFit
        restoreButton.tintColor = BearyColors.ink
        restoreButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 5, bottom: 0, right: 0) // beary-lint: allow
        // 扫查组：此前裸 13pt；钮钉高 44，走 cappedFont（上限 20，不撑破）。
        restoreButton.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 13)) // beary-lint: allow
        restoreButton.titleLabel?.adjustsFontForContentSizeCategory = true
        restoreButton.layer.borderWidth = 0
        restoreButton.layer.cornerRadius = BearyCorners.single
        restoreButton.backgroundColor = BearyColors.surface2
        restoreButton.contentEdgeInsets = UIEdgeInsets(top: 7, left: 14, bottom: 7, right: 14) // beary-lint: allow
        // B-G14 钮高 44 为下限（样式§5 固定高均为最小高、禁硬高）：
        // cappedFont(13) 封顶 20 内在高约 38，常态视觉仍 44 不变。
        restoreButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        restoreButton.addTarget(self, action: #selector(restoreTapped(_:)), for: .touchUpInside)
        restoreButton.accessibilityLabel = String(format: NSLocalizedString("trash.restore_accessibility", comment: ""), trashRowTitle(trashValue))
        restoreButton.bearyAddPressFeedback()
        // P2-4：照抄点赞钮修法——显式给足实测字宽，否则标题被裁：图宽 + titleEdgeInsets 左 5
        // + 实测标题宽 + contentEdgeInsets 左右各 14；取闲/忙两文案之宽的最大值，两态均不裁。
        // 扫查组：量宽字体须与钮字体同为 cappedFont，且等宽改下限（广场失败行 R8 同款）——
        // 等宽 + adjusts 会在档位变化时把变大的标题裁掉，下限则允许钮随字号向外生长。
        let restoreButtonFont = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 13)) // beary-lint: allow
        // 「重新检查」态文案更宽，一并计入下限，否则网络失败后切到该态标题被裁。
        let restoreTitleWidth = max(
            ceil((NSLocalizedString("trash.recheck.restore", comment: "") as NSString).size(withAttributes: [NSAttributedString.Key.font: restoreButtonFont]).width),
            ceil((NSLocalizedString("trash.recheck.restoring", comment: "") as NSString).size(withAttributes: [NSAttributedString.Key.font: restoreButtonFont]).width),
            ceil((NSLocalizedString("trash.recheck.recheck", comment: "") as NSString).size(withAttributes: [NSAttributedString.Key.font: restoreButtonFont]).width),
            ceil((NSLocalizedString("trash.recheck.checking", comment: "") as NSString).size(withAttributes: [NSAttributedString.Key.font: restoreButtonFont]).width)
        )
        restoreButton.widthAnchor.constraint(greaterThanOrEqualToConstant: (restoreButton.currentImage?.size.width ?? 20) + 5 + restoreTitleWidth + 28).isActive = true

        let spacerView = UIView()
        spacerView.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let purgeButton = UIButton(type: .custom)
        purgeButton.setTitle(NSLocalizedString("trash.delete_permanently", comment: ""), for: .normal)
        purgeButton.setTitleColor(BearyColors.destructiveText, for: .normal)
        // 扫查组：同恢复钮——钉高 44，走 cappedFont。
        purgeButton.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 13)) // beary-lint: allow
        purgeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        if let trashImage = BearyIconImages.image(named: "icon_trash", pointSize: 20) {
            purgeButton.setImage(trashImage, for: .normal)
        }
        purgeButton.imageView?.contentMode = .scaleAspectFit
        purgeButton.tintColor = BearyColors.destructiveText
        purgeButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 5, bottom: 0, right: 0) // beary-lint: allow
        purgeButton.layer.borderWidth = 0
        purgeButton.layer.cornerRadius = BearyCorners.single
        purgeButton.backgroundColor = BearyColors.surface2
        purgeButton.contentEdgeInsets = UIEdgeInsets(top: 7, left: 14, bottom: 7, right: 14) // beary-lint: allow
        // B-G14 钮高 44 为下限（样式§5 固定高均为最小高、禁硬高）：
        // cappedFont(13) 封顶 20 内在高约 38，常态视觉仍 44 不变。
        purgeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        purgeButton.addTarget(self, action: #selector(purgeTapped(_:)), for: .touchUpInside)
        purgeButton.accessibilityLabel = String(format: NSLocalizedString("trash.purge_accessibility", comment: ""), trashRowTitle(trashValue))
        purgeButton.bearyAddPressFeedback()
        // P2-4：同恢复钮修法——图宽 + titleEdgeInsets 左 5 + 实测标题宽 + contentEdgeInsets 左右各 14，
        // 取闲/忙两文案之宽的最大值，两态均不裁。
        // 扫查组：同恢复钮——量宽字体改 cappedFont、等宽改下限，防档位变化时裁字。
        let purgeButtonFont = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 13)) // beary-lint: allow
        let purgeTitleWidth = max(
            ceil((NSLocalizedString("trash.delete_permanently", comment: "") as NSString).size(withAttributes: [NSAttributedString.Key.font: purgeButtonFont]).width),
            ceil((NSLocalizedString("trash.deleting", comment: "") as NSString).size(withAttributes: [NSAttributedString.Key.font: purgeButtonFont]).width)
        )
        purgeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: (purgeButton.currentImage?.size.width ?? 14) + 5 + purgeTitleWidth + 28).isActive = true

        buttonsRow.addArrangedSubview(restoreButton)
        buttonsRow.addArrangedSubview(spacerView)
        buttonsRow.addArrangedSubview(purgeButton)
        innerStack.addArrangedSubview(summaryLabel)
        innerStack.addArrangedSubview(metaLabel)
        innerStack.addArrangedSubview(buttonsRow)
        innerStack.setCustomSpacing(6, after: summaryLabel)
        innerStack.setCustomSpacing(10, after: metaLabel)
        rowView.addSubview(innerStack)
        NSLayoutConstraint.activate([
            innerStack.topAnchor.constraint(equalTo: rowView.topAnchor, constant: BearySpace.cardInset),
            innerStack.bottomAnchor.constraint(equalTo: rowView.bottomAnchor, constant: -BearySpace.cardInset),
            innerStack.leadingAnchor.constraint(equalTo: rowView.leadingAnchor, constant: 16),
            innerStack.trailingAnchor.constraint(equalTo: rowView.trailingAnchor, constant: -16),
        ])
        restoreEntries.append(button: restoreButton, value: trashValue)
        purgeEntries.append(button: purgeButton, value: trashValue)
        // 行是新建的，按钮文案回到「恢复」——若该篇曾留过未确认态标记，
        // 一并清掉，否则按钮写「恢复」、点按却走「重新检查」，文案与行为对不上。
        trashRecheckIdentifiers.remove(trashValue.entryIdentifier)
        // 真跟手左滑（扫 bug 第 7 项）：回收站为 stack 卡片、无 tableView
        // 滑动 API，故不用系统侧滑，改用每行一个 UIPanGestureRecognizer
        // 做 1:1 跟手拖动——手指左移卡片即左移，松手够 60pt 出菜单、
        // 不够弹回原位。菜单与恢复/彻底删除仍复用按钮路径（见
        // presentTrashActionMenu），不新增执行逻辑；资格与按钮一致：
        // 全部回收站条目均可恢复/彻底删除，仅 busy 守卫由按钮处理内把关。
        // 与上下滚动抢手势见 gestureRecognizerShouldBegin：横滑才接管，
        // 竖滑与滚动进行中一律放行给 scrollView（另见 scrollView 的
        // pan 须等本手势失败才启动，避免滚动半途被横滑抢走）。
        let drag = UIPanGestureRecognizer(target: self, action: #selector(trashCardDragged(_:)))
        drag.delegate = self
        rowView.addGestureRecognizer(drag)
        scrollView.panGestureRecognizer.require(toFail: drag)
        return containerView
    }

    /// 手势仲裁走 BearySwipeDrag 共享口径（与草稿箱同一份）。
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        BearySwipeDrag.shouldBegin(gestureRecognizer, scrollView: scrollView, in: view)
    }

    @objc func trashCardDragged(_ sender: UIPanGestureRecognizer) {
        // 手势挂卡片、登记认容器（N19）：identifier 经卡片的容器反查。
        guard let rowView = sender.view,
              let containerView = rowView.superview,
              let identifier = rowViewsByIdentifier.first(where: { $0.value === containerView })?.key,
              trashItems.contains(where: { $0.entryIdentifier == identifier }) else { return }
        switch sender.state {
        case .began:
            if let previous = trashDraggingRow, previous !== rowView {
                previous.transform = .identity
            }
            trashDraggingRow = rowView
            // 入场错峰动画若还在跑（transform/alpha 在途），先停掉它：
            // 动画模型值本就是终值（alpha 1、transform identity），停动画
            // 不会闪回，手指接管后 transform 只由拖动写。
            rowView.layer.removeAllAnimations()
        case .changed:
            let offset = BearySwipeDrag.clampedOffset(translationX: sender.translation(in: view).x)
            rowView.transform = CGAffineTransform(translationX: offset, y: 0)
        case .ended:
            trashDraggingRow = nil
            let offset = rowView.transform.tx
            // 未过阈值弹簧复位：松手速度归一化后传弹簧（松手速度 ÷ 回程
            // 距离），慢拖速度近 0 即约等于 0，快甩则带上真实松手速度（草稿箱同款）。
            let springVelocity = BearySwipeDrag.springVelocity(offset: offset, velocityX: sender.velocity(in: view).x)
            if offset <= -BearySwipeDrag.threshold {
                resetTrashDragRow(rowView, initialSpringVelocity: springVelocity)
                presentTrashActionMenu(identifier: identifier, rowView: containerView)
            } else {
                resetTrashDragRow(rowView, initialSpringVelocity: springVelocity)
                // 审计-时间线：拖动结束（未出菜单）时应用被冻结的静默刷新。
                if trashSilentRefreshDeferred {
                    trashSilentRefreshDeferred = false
                    silentRefreshTrash()
                }
            }
        case .cancelled, .failed:
            trashDraggingRow = nil
            resetTrashDragRow(rowView)
            // 审计-时间线：拖动取消时复位 transform（resetTrashDragRow）并应用被冻结的静默刷新。
            if trashSilentRefreshDeferred {
                trashSilentRefreshDeferred = false
                silentRefreshTrash()
            }
        default:
            break
        }
    }

    /// 拖动结束/取消后卡片归位走 BearySwipeDrag.reset 共享口径。
    func resetTrashDragRow(_ rowView: UIView, initialSpringVelocity: CGFloat = 0) {
        BearySwipeDrag.reset(rowView, initialSpringVelocity: initialSpringVelocity)
    }

    /// 左滑菜单本体（原 trashCardSwiped 的弹菜单段原样抽出，触发方式
    /// 由“滑完才弹”改为“跟手拖动 + 松手够距才弹”，菜单内容与后续
    /// 按钮路径一字不动）。
    func presentTrashActionMenu(identifier: String, rowView: UIView) {
        if presentedViewController != nil { return }
        // 回收站操作菜单改走共享确认底 sheet（原 UIAlertController
        // .actionSheet，标题/选项文案与回调一字不动；iPad popover 锚点
        // 随容器走，不再单独设；rowView 参数保留以免改动调用方）。
        BearyConfirmSheet.showGrouped(
            from: self,
            title: "",
            message: nil,
            groups: [[
                BearyConfirmSheet.Action(title: NSLocalizedString("trash.recheck.restore", comment: ""), style: .default) { [weak self] in
                    guard let self = self,
                          let button = self.restoreEntries.button(forID: identifier) else { return }
                    self.restoreTapped(button)
                }],
                [BearyConfirmSheet.Action(title: NSLocalizedString("trash.delete_permanently", comment: ""), style: .destructive) { [weak self] in
                    guard let self = self,
                          let button = self.purgeEntries.button(forID: identifier) else { return }
                    self.purgeTapped(button)
                }],
            ]
        )
    }

    /// 在途切号校验：发起时捕获的账号 ID 与鉴权代际，任一对不上即旧登录态回包。
    /// 账号 ID 拦 A→B 切号；代际拦 A→退出→A 同号重登（id 不变但 SessionManager
    /// 在权威变迁时 bump 了 BearyAPI.authEpoch，见通知页 P1-21）。401 门与同行
    /// 互斥（trashBusyIdentifiers）本身不动，只在调用前加这道门：失配的 401
    /// 也不弹登录，避免旧号 401 把新号界面踢向登录页（BearyAPI 侧已压住全局
    /// onUnauthorized，本地 notifyTrashLoginOnce 是另一条需同门控的路径）。
    func isStaleTrashRequest(requestAccountId: Int?, requestAuthEpoch: Int) -> Bool {
        return BearyAPI.isStaleAccountLoad(
            requestAccountId: requestAccountId, requestEpoch: requestAuthEpoch,
            currentAccountId: SessionManager.shared.currentUser?.id, currentEpoch: BearyAPI.shared.authEpoch)
    }

    /// 审计-时间线：回收站 401 登录门本页去重；回页时复位（见 viewWillAppear），取消登录后再次 401 仍可提醒。
    func notifyTrashLoginOnce() {
        if !trashLoginNotified {
            trashLoginNotified = true
            // Retry is available in the ordinary recovery UI; no login prompt.
        }
    }

    /// 回收站摘要兜底（与草稿箱同款链）：标题优先 → 正文摘要 → 图片数量 → 无文字。
    /// 暗格遮罩（2026-12-09 暗格）：暗格日记删进回收站后，行里只显示占位，
    /// 标题正文图都不显示；彻底删除确认框里的摘要同样走这里。
    func trashSummary(_ trashValue: TrashItem) -> String {
        if trashValue.isVaulted { return NSLocalizedString("vault.deleted_placeholder", comment: "") }
        if trashValue.isFaceLocked { return NSLocalizedString("diary.locked.quote_placeholder", comment: "") }
        let title = (trashValue.title ?? "").trimmed
        if !title.isEmpty { return title }
        let body = (trashValue.content ?? "").trimmed
        if !body.isEmpty { return body }
        if let count = trashValue.imageKeys?.count, count > 0 { return NSString.localizedStringWithFormat(NSLocalizedString("trash.image_count_suffix", comment: "") as NSString, count) as String }
        return NSLocalizedString("diary.no_text", comment: "")
    }

    /// 回收站按钮无障碍 label 带条目标识——与卡片摘要同款命名顺序：
    /// 标题优先 → 净化后的正文前 20 字 →「这篇日记」；当前列表里另有
    /// 同名篇时补写作日期（标题字段服务端透传；旧缓存缺本键时按 nil 解码）。
    /// 读屏不读记号原文：[mood:]/[gif:] 记号（含尾部截断一半的）先去掉。
    func trashRowTitle(_ trashValue: TrashItem) -> String {
        let base = trashRowTitleBase(trashValue)
        guard let createdAt = trashValue.createdAt,
              trashItems.contains(where: { $0.id != trashValue.id && trashRowTitleBase($0) == base }) else {
            return base
        }
        return "\(base) · \(TrashText.createdLabel(ms: createdAt, timeZone: trashValue.diaryTimeZone))"
    }

    /// 命名顺序本体：标题 → 净化后正文前 20 字 →「这篇日记」。
    /// 暗格遮罩（2026-12-09 暗格）：恢复／彻底删除钮的读屏 label 走这里，
    /// 暗格篇的标题正文不得经读屏漏出去。
    func trashRowTitleBase(_ trashValue: TrashItem) -> String {
        if trashValue.isVaulted { return NSLocalizedString("vault.deleted_placeholder", comment: "") }
        if trashValue.isFaceLocked { return NSLocalizedString("diary.locked.quote_placeholder", comment: "") }
        let title = sanitizedTrashLabelText(trashValue.title ?? "")
        if !title.isEmpty { return title }
        let body = sanitizedTrashLabelText(trashValue.content ?? "")
        if body.isEmpty { return NSLocalizedString("trash.recheck.this_entry", comment: "") }
        return String(body.prefix(20))
    }

    /// 读屏不读记号原文：[mood:]/[gif:] 记号（含尾部截断一半的）先去掉，换行折成空格。
    func sanitizedTrashLabelText(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: "\n", with: " ").trimmedWhitespace
        return BearyText.stripTrailingPartialInlineToken(BearyText.plainTextWithoutInlineTokens(text))
            .trimmedWhitespace
    }
}
