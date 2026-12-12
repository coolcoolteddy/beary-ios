import UIKit

// O-2 拆分：随机漫步＋标签行＋年度回顾渲染（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {

    // MARK: 批 D —— 随机漫步

    @objc func randomContentTapped() {
        // 随机漫步闪退修复：点按时不再直接传 currentWalkEntry。卡片在语料刷新、
        // 删除、可见性翻转后可能已不在当前可见池里（renderRandom 的隐藏分支
        // 旧代码不清空 currentWalkEntry，旧篇仍可被点按传进详情）；此处按 id
        // 在当前可见池里复核一次，池里没有、id 为空、占位篇一律不进详情，
        // 而是就地重抽一张（池空则藏卡 + toast），绝不把过期模型传给详情。
        guard let entry = currentWalkEntry,
              let entryId = entry.id, !entryId.isEmpty,
              entry.placeholder != true else {
            currentWalkEntry = nil
            return
        }
        let pool = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        guard let fresh = pool.first(where: { $0.id == entryId }) else {
            // 旧篇已不在池里（已删 / 翻回私密 / 语料已换目标）：不进详情，
            // 就地按现行口径重抽，池空则藏卡并明示，不静默无反应。
            if let next = BearyProfilePersonalLogic.randomEntry(pool: pool, excludingId: lastWalkId) ?? pool.first {
                currentWalkEntry = next
                lastWalkId = next.id
                renderRandom(visible: pool)
                // 随机卡内容换了高度：只重算表头脚部高度钉住旧值（与
                // thisDay 展开同款），须一并重算脚部。
                pastSelfRefreshLayout()
            } else {
                currentWalkEntry = nil
                randomCard.isHidden = true
                pastSelfRefreshLayout()
                BearyToast.show(in: view, message: NSLocalizedString("profile.random.entry_gone", comment: ""))
            }
            return
        }
        currentWalkEntry = fresh
        onOpenEntry?(fresh)
    }

    @objc func randomShuffleTapped() {
        let pool = BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
        guard !pool.isEmpty else {
            // 池空：旧代码静默返回、无任何提示；明示并藏卡，不留旧篇空壳。
            BearyToast.show(in: view, message: NSLocalizedString("profile.random.no_entries", comment: ""))
            renderRandom(visible: pool)
            // 藏卡改了脚部高度，一并重算脚部（同下换篇过渡）。
            pastSelfRefreshLayout()
            return
        }
        if pool.count <= 1 {
            // 单篇池换不出新篇：保留当前卡、明示原因，不跳空卡、不假装换了一篇。
            BearyToast.show(in: view, message: NSLocalizedString("profile.random.only_one", comment: ""))
            return
        }
        guard let next = BearyProfilePersonalLogic.randomEntry(pool: pool, excludingId: currentWalkEntry?.id) else { return }
        currentWalkEntry = next
        lastWalkId = next.id
        animateRandomSwap(to: next)
        if headerWidthValue > 0 { layoutHeaderForced(widthValue: headerWidthValue) }
    }

    /// 换篇内容过渡：新篇在原卡内 0.18 秒淡变（0.09 淡出换文 + 0.09 淡入），
    /// 按钮本身的按压反馈不动（bearyAddPressFeedback 已接在按钮上）。
    /// 以目标篇 id 为令牌：连续点按改写令牌，旧过渡完成时凭令牌丢弃，
    /// beginFromCurrentState 让新过渡从当前呈现态接手，随时可打断、不串内容。
    func animateRandomSwap(to entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty else {
            renderRandom(visible: BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend))
            pastSelfRefreshLayout()
            return
        }
        randomWalkSwapEntryId = entryId
        guard !UIAccessibility.isReduceMotionEnabled, randomContentStack.window != nil else {
            applyRandomEntryContent(entry)
            randomContentStack.alpha = 1
            // 直换路径：内容已换，脚部高度须立即重算（无淡变遮挡）。
            pastSelfRefreshLayout()
            randomWalkSwapEntryId = nil
            // polish-p1-6：换篇后播报新篇（复用整组读屏名，不抢焦点）。
            UIAccessibility.post(notification: .announcement, argument: randomContentStack.accessibilityLabel)
            return
        }
        UIView.animate(withDuration: 0.09, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: { // beary-lint: allow
            self.randomContentStack.alpha = 0
        }, completion: { [weak self] _ in
            guard let self = self, self.randomWalkSwapEntryId == entryId else { return }
            self.applyRandomEntryContent(entry)
            // 淡出间隙（卡片正不可见）：新内容已落位、旧脚部高度仍钉着
            // 上一篇的量——此时重算脚部，高度变化不露在用户眼前，
            // 再淡入新篇；否则多余高度会被最低吸附的词行区吃掉，
            // 在词汇指纹卡内留出异常空隙。
            self.pastSelfRefreshLayout()
            UIView.animate(withDuration: 0.09, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: { // beary-lint: allow
                self.randomContentStack.alpha = 1
            }, completion: { [weak self] _ in
                guard let self = self, self.randomWalkSwapEntryId == entryId else { return }
                self.randomWalkSwapEntryId = nil
                // polish-p1-6：淡入落定后播报新篇（复用整组读屏名）。
                UIAccessibility.post(notification: .announcement, argument: self.randomContentStack.accessibilityLabel)
            })
        })
    }

    /// 随机卡内容赋值（日期 / 标题 / 正文三行）：换篇过渡与直接渲染共用，
    /// 直接渲染（语料刷新、切号复位等）不走淡变，见 renderRandom。
    /// 模块卡标签行（卡片 refreshTagsRow 同款）：清旧 chips 后按 tags 重建；
    /// 无标签时隐藏整行并停用定高约束，不占位。chip 点按进标签聚合页。
    func refreshModuleTagsRow(scrollView: UIScrollView, stack: UIStackView, heightConstraint: NSLayoutConstraint, tags: [String]?) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard let tags = tags, !tags.isEmpty else {
            scrollView.isHidden = true
            heightConstraint.isActive = false
            return
        }
        for tag in tags {
            // polish-p1-16：Hit44 扩命中（行高已扩 44，见标签行定义），
            // 语义字号补 adjusts 跟随字号档。
            let chip = BearyHit44Button(type: .system)
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.setTitle("#" + tag, for: .normal)
            chip.titleLabel?.font = BearyDynamicType.secondaryFont()
            chip.titleLabel?.adjustsFontForContentSizeCategory = true
            chip.setTitleColor(BearyColors.ink, for: .normal)
            chip.backgroundColor = BearyColors.surface2
            chip.layer.cornerRadius = 14 // beary-lint: allow —— 药丸圆角＝高一半（28/2），BearyCorners 例外档
            chip.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10) // beary-lint: allow —— 与卡片标签 chip 同值（10pt 内边距），改 token 会与卡片不一致
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
            chip.addTarget(self, action: #selector(moduleTagChipTapped(_:)), for: .touchUpInside)
            chip.accessibilityLabel = String(format: NSLocalizedString("diary_card.tag_chip_a11y", comment: ""), tag)
            stack.addArrangedSubview(chip)
        }
        scrollView.isHidden = false
        heightConstraint.isActive = true
    }

    /// 模块卡标签 chip 点按（卡片 tagChipTapped 同款）：去 “#” 后进标签聚合页。
    @objc func moduleTagChipTapped(_ sender: UIButton) {
        guard let title = sender.title(for: .normal) else { return }
        let tag = title.hasPrefix("#") ? String(title.dropFirst()) : title
        onOpenTag?(tag)
    }

    func applyRandomEntryContent(_ entry: Entry) {
        var meta = personalDateString(timestampMs: entry.createdAt)
        randomMetaLabel.text = meta
        // 空标题时整行标题不渲染（同那年今日主卡；不再用摘要回退充当标题）。
        let randomTitle = (entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // 标题行距 pitch = 行高 ×1.36（与本页 personalExcerptAttributed 同款 lineHeightMultiple 机制，2026-12-10 Li 定）。
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineHeightMultiple = 1.36
        randomTitleLabel.attributedText = randomTitle.isEmpty ? nil : BearyText.inlineAttributedText(from: randomTitle, font: randomTitleLabel.font, color: BearyColors.ink, paragraphStyle: titleParagraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        randomTitleLabel.isHidden = randomTitle.isEmpty
        if randomTitle.isEmpty {
            randomTitleGIFOverlay.clear()
        } else {
            randomTitleGIFOverlay.attach(to: randomTitleLabel, gifKeys: entry.images ?? [])
        }
        let body = personalExcerptAttributed(entry: entry, limit: 120, font: randomBodyLabel.font)
        randomBodyLabel.attributedText = body
        // 读屏整组名称：卡名＋日期＋标题＋正文摘要（同那年今日口径）。
        randomContentStack.accessibilityTraits = .button
        randomContentStack.accessibilityLabel = String(format: NSLocalizedString("profile.random.accessibility_label", comment: ""), [meta, randomTitle, body.string].filter { $0.isEmpty == false }.joined(separator: "，"))
        randomBodyLabel.isHidden = body.length == 0
        randomBodyGIFOverlay.attach(to: randomBodyLabel, gifKeys: entry.images ?? [])
        refreshModuleTagsRow(scrollView: randomTagsScrollView, stack: randomTagsStack, heightConstraint: randomTagsHeightConstraint, tags: entry.tags)
    }

    func renderRandom(visible: [Entry]) {
        guard !visible.isEmpty else {
            // 卡片隐藏时必须同步清空当前条目：旧代码只藏卡不清空，
            // 隐藏后的旧篇仍留在 currentWalkEntry 里，可被点按传进详情。
            currentWalkEntry = nil
            randomCard.isHidden = true
            return
        }
        randomCard.isHidden = false
        if let current = currentWalkEntry, visible.contains(where: { $0.id == current.id }) {
            // 语料刷新后当前卡仍在池内：保留，不在用户眼皮底下换卡。
        } else if let next = BearyProfilePersonalLogic.randomEntry(pool: visible, excludingId: lastWalkId) ?? visible.first {
            currentWalkEntry = next
            lastWalkId = next.id
        } else {
            // 同上：隐藏分支必须清空当前条目，防旧篇残留后被点按。
            currentWalkEntry = nil
            randomCard.isHidden = true
            return
        }
        guard let entry = currentWalkEntry else {
            randomCard.isHidden = true
            return
        }
        // 直接渲染路径（语料刷新、切号复位、卡片点按重抽）：立即赋值、不淡变；
        // 若此前有换篇过渡在途，令牌清零使其完成回调丢弃、不再覆写此处内容，
        // alpha 归 1 防止过渡半途的淡出态残留。
        randomWalkSwapEntryId = nil
        applyRandomEntryContent(entry)
        randomContentStack.alpha = 1
    }

    // MARK: 批 D —— 年度回顾入口

    @objc func yearReviewTapped() {
        openYearReview()
    }

    func renderYear(visible: [Entry]) {
        // 只本人可见；今年 0 篇时整卡隐藏（年报入口对着空年没有意义）。
        guard isOwnProfile else {
            yearCard.isHidden = true
            return
        }
        let year = BearyBeijingDay.deviceCalendar.component(.year, from: Date())
        let yearEntries = BearyProfilePersonalLogic.yearEntries(entries: visible, year: year, calendar: BearyBeijingDay.deviceCalendar)
        guard !yearEntries.isEmpty else {
            yearCard.isHidden = true
            return
        }
        yearCard.isHidden = false
        yearSummaryLabel.text = String(format: NSLocalizedString("profile.year_summary", comment: ""), yearEntries.count)
        yearCard.accessibilityLabel = String(format: NSLocalizedString("profile.year_review.accessibility_label", comment: ""), year)
    }

    // MARK: 批 D —— 年度报告入口

    @objc func annualReportTapped() {
        openAnnualReport()
    }

    func renderReport(visible: [Entry]) {
        // 只本人可见；今年 0 篇时整卡隐藏（与年度回顾卡同口径）。
        guard isOwnProfile else {
            reportCard.isHidden = true
            return
        }
        let year = BearyBeijingDay.deviceCalendar.component(.year, from: Date())
        let yearEntries = BearyProfilePersonalLogic.yearEntries(entries: visible, year: year, calendar: BearyBeijingDay.deviceCalendar)
        guard !yearEntries.isEmpty else {
            reportCard.isHidden = true
            return
        }
        reportCard.isHidden = false
        reportSummaryLabel.text = String(format: NSLocalizedString("profile.year_summary", comment: ""), yearEntries.count)
        reportCard.accessibilityLabel = String(format: NSLocalizedString("annual_report.card_accessibility", comment: ""), year)
    }
}
