import UIKit

// O-2 拆分：写作统计／热力／文案 helpers（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {

    /// 2026-11-21 日期完全本地化：中文沿用既有插值，非中文走共享 helper。
    func personalDateString(timestampMs: Int?) -> String {
        guard let timestampMs = timestampMs else { return "" }
        let date = Date(millisecondsSince1970: timestampMs)
        if !BearyLocalizedDate.isChinese {
            return BearyLocalizedDate.yearMonthDayString(from: date)
        }
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return "" }
        return String(format: NSLocalizedString("date.year_month_day_int", comment: ""), year, month, day)
    }

    /// 正文摘要的 attributed 版：先全文渲染成 attributed（记号变单个附件格），
    /// 再按字素簇取前 limit 字——不要先对原文截断再渲染，记号会被切一半。
    /// 超限补 "…"，与原 personalExcerpt 口径一致。
    func personalExcerptAttributed(entry: Entry, limit: Int, font: UIFont) -> NSAttributedString {
        let content = (entry.content ?? "").trimmed
        guard !content.isEmpty else { return NSAttributedString(string: "") }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
        let rendered = BearyText.inlineAttributedText(from: content, font: font, color: BearyColors.ink, paragraphStyle: paragraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        guard rendered.string.count > limit else { return rendered }
        let prefixLength = rendered.string.prefix(limit).utf16.count
        let result = NSMutableAttributedString(attributedString: rendered.attributedSubstring(from: NSRange(location: 0, length: prefixLength)))
        result.append(NSAttributedString(string: "…", attributes: [.font: font, .foregroundColor: BearyColors.ink]))
        return result
    }

    /// 行文案回退的 attributed 版（非标题行）：那年今日展开列表行
    /// 原篇栏在正文为空时仍需一句行文案才可点/可读，故空标题时退正文摘要；
    /// 109：无标题又无正文时返回空串（行只剩日期/副文案可读，不编造文案）。
    func personalTitleAttributed(entry: Entry, font: UIFont) -> NSAttributedString {
        if let title = entry.title?.trimmed, !title.isEmpty {
            return BearyText.inlineAttributedText(from: title, font: font, color: BearyColors.ink, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        }
        return personalExcerptAttributed(entry: entry, limit: 40, font: font)
    }

    // MARK: 批 D —— 写作统计

    /// 在完整本地化数值上只放大数字，单位与读屏文案保持原样。
    func styleReviewMetrics() {
        for (label, primary) in [(statsTotalValueLabel, true), (statsStreakValueLabel, false)] {
            guard let text = label.text, !text.isEmpty else { continue }
            let value = NSMutableAttributedString(string: text, attributes: [
                .font: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? BearyDynamicType.reviewMetricFont(primary: primary)
                    : BearyDynamicType.secondaryFont(),
                .foregroundColor: BearyColors.ink,
            ])
            if let range = text.range(of: "[\\p{Nd}]+", options: .regularExpression) {
                value.addAttribute(.font, value: BearyDynamicType.reviewMetricFont(primary: primary), range: NSRange(range, in: text))
            }
            label.numberOfLines = 0
            label.attributedText = value
        }
    }

    func renderStats(visible: [Entry]) {
        // 08：统计改后台算 + 按账号＋可见语料版本缓存（writingStatsAsync，
        // 与 wordprintAsync 同款口径）；同步 writingStats() 一字不动。
        // 缓存查询和指纹一起在后台跑；保留占位并一次性回填，代次号丢弃过期回调。
        statsRequest += 1
        let request = statsRequest
        let sessionGeneration = SessionManager.shared.currentSessionGeneration
        let authEpoch = BearyAPI.shared.authEpoch // local-first: allow local authentication epoch read; no request
        let generation = modulesGeneration
        let profileId = modulesProfileId
        let accountKey = "profile:\(viewerUserIdValue ?? -1)"
        // 布局跳动批 14＋补修：有可见篇时统计卡恒占位——未命中不藏卡，旧数字
        // 原地保留、算完原地更新，不异步出现顶走下方模块。首帧无旧数字时
        // 空 label 不占行高（标签行定不了值行高），五处数值先空格占位一行，
        // 数字填入同高换字、整卡不变高。无可见篇才藏卡。
        statsCard.isHidden = visible.isEmpty
        for label in [statsTotalValueLabel, statsCharsValueLabel, statsMonthValueLabel, statsStreakValueLabel, statsRhythmValueLabel] where label.text?.isEmpty ?? true {
            label.text = " "
        }
        BearyProfilePersonalLogic.writingStatsAsync(
            accountKey: accountKey,
            entries: visible,
            isOwn: isOwnProfile,
            // 回顾口径：本月/连续/节奏按最新一篇时区（无日记用设备时区）。
            calendar: BearyProfilePersonalLogic.reviewCalendar(entries: visible)
        ) { [weak self] stats in
            guard let self = self, self.statsRequest == request,
                  self.modulesGeneration == generation, self.modulesProfileId == profileId,
                  SessionManager.shared.currentSessionGeneration == sessionGeneration,
                  BearyAPI.shared.authEpoch == authEpoch else { return } // local-first: allow local authentication epoch read; no request
            self.applyWritingStats(stats, visible: visible, syncContainerVisibility: true)
        }
    }

    /// A different principal or cleared store cannot reuse the old presentation.
    func clearStatsForSourceChange() {
        yearReviewLocalOwner = nil
        yearReviewServerOwner = nil
        cancelYearReviewBoundary()
        applyYearEntrance(nil, owner: nil, animated: false)
        reviewBookmarkCorpusOwner = nil
        randomBookmarkEntrySourceOwner = nil
        resetRandomPersonMemoryPresentation(privacyInvalidation: true)
        thisDayBookmarkMarker.clearBinding()
        thisDayBookmarkMarker.updateAccessibilityValue(on: thisDayContentStack)
        randomBookmarkMarker.clearBinding()
        randomBookmarkMarker.updateAccessibilityValue(on: randomContentStack)
        statsRequest += 1
        cachedStatsSnapshot = nil
        showingCachedStats = false
        statsCard.isHidden = true
        for label in [statsTotalValueLabel, statsCharsValueLabel, statsMonthValueLabel,
                      statsStreakValueLabel, statsRhythmValueLabel] {
            label.text = nil
        }
    }

    /// 写作统计回填：填数（总篇数／总字数／本月篇数／当前连续／四周节奏）。
    /// syncContainerVisibility 只在异步回填时为真（见 renderStats 内说明）。
    func applyWritingStats(_ stats: BearyProfilePersonalLogic.WritingStats, visible: [Entry], syncContainerVisibility: Bool) {
        guard stats.total > 0 else {
            statsCard.isHidden = true
            if syncContainerVisibility {
                syncModulesContainerVisibilityAfterAsyncStats()
            }
            return
        }
        applyStatsLabels(stats)
        if syncContainerVisibility {
            syncModulesContainerVisibilityAfterAsyncStats()
        }
    }

    /// 异步统计回填后复核脚部容器显隐：回填可能翻转统计卡显隐（未命中时
    /// 先藏卡、算完再显；语料清空时反向塌掉），而 renderModules 只在同步
    /// 渲染时算过一次容器显隐。失败态容器恒显（重试行所在），不动。
    /// 同步回填（缓存命中）不走本函数，容器由 renderModules 统一算。
    func syncModulesContainerVisibilityAfterAsyncStats() {
        guard !modulesLoadFailed else { return }
        let anyVisible = [statsCard, thisDayCard, randomCard, yearCard].contains { !$0.isHidden }
        if anyVisible, modulesContainer.isHidden {
            modulesContainer.isHidden = false
            modulesHeightConstraint.isActive = false
            if headerWidthValue > 0 {
                layoutHeaderForced(widthValue: headerWidthValue)
            }
            refreshFooter()
            fadeInViewIfAppearing(modulesContainer, wasHidden: true)
        } else if !anyVisible, !modulesContainer.isHidden {
            modulesContainer.isHidden = true
            modulesHeightConstraint.isActive = true
            refreshFooter()
        } else {
            // 卡内行显隐可能变（心情／天气行出现／消失），脚部高度重算一次。
            refreshFooter()
        }
    }

    /// 写作热力图：与写作统计卡同一口径——只算可见篇；零篇出静水涟漪
    /// 全图（2026-12-14 Li 定，不藏卡）。部分语料（失败态）下按已加载
    /// 部分画，重试行明示未完整，不冒充全量。
    func renderHeatmap(visible: [Entry]) {
        // 无可计篇整卡藏（整页空态接管，不留涟漪空卡＋地图行，2026-12-19 Li 定）。
        heatmapView.isHidden = visible.isEmpty
        heatmapView.reviewRead = photoSource?.ticketOnly
        heatmapView.configure(entries: visible)
    }

    /// 统计数字 label 赋值（新语料 renderStats 与快照 renderStatsFromSnapshot 共用；
    /// 词行不在内：词行须等新语料重算，快照不带词表）。
    func applyStatsLabels(_ stats: BearyProfilePersonalLogic.WritingStats) {
        statsCard.isHidden = false
        statsTotalValueLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("profile.stats.total_value", comment: "") as NSString, stats.total) as String
        let charsText = BearyFormatters.decimalString(stats.totalChars) ?? "\(stats.totalChars)"
        statsCharsValueLabel.text = charsText
        statsMonthValueLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("profile.stats.total_value", comment: "") as NSString, stats.thisMonthCount) as String
        statsStreakValueLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("profile.stats.longest_streak_value", comment: "") as NSString, stats.currentStreakDays) as String
        styleReviewMetrics()
        let rhythmNumber: String
        if stats.rhythmDaysPerWeek.truncatingRemainder(dividingBy: 1) == 0 {
            rhythmNumber = "\(Int(stats.rhythmDaysPerWeek))"
        } else {
            rhythmNumber = String(format: "%.1f", stats.rhythmDaysPerWeek)
        }
        statsRhythmValueLabel.text = String(format: NSLocalizedString("profile.stats.rhythm_value", comment: ""), rhythmNumber)
    }
}
