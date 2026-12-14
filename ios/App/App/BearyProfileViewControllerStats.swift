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
        let content = (entry.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return NSAttributedString(string: "") }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.36
        let rendered = BearyText.inlineAttributedText(from: content, font: font, color: BearyColors.ink, paragraphStyle: paragraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        guard rendered.string.count > limit else { return rendered }
        let prefixLength = rendered.string.prefix(limit).utf16.count
        let result = NSMutableAttributedString(attributedString: rendered.attributedSubstring(from: NSRange(location: 0, length: prefixLength)))
        result.append(NSAttributedString(string: "…", attributes: [.font: font, .foregroundColor: BearyColors.ink]))
        return result
    }

    /// 行文案回退的 attributed 版（非标题行）：那年今日展开列表行、去年的对话
    /// 原篇栏在正文为空时仍需一句行文案才可点/可读，故空标题时退正文摘要；
    /// 109：无标题又无正文时返回空串（行只剩日期/副文案可读，不编造文案）。
    func personalTitleAttributed(entry: Entry, font: UIFont) -> NSAttributedString {
        if let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return BearyText.inlineAttributedText(from: title, font: font, color: BearyColors.ink, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        }
        return personalExcerptAttributed(entry: entry, limit: 40, font: font)
    }

    // MARK: 批 D —— 写作统计

    func renderStats(visible: [Entry]) {
        // 08：统计改后台算 + 按账号＋可见语料版本缓存（writingStatsAsync，
        // 与 wordprintAsync 同款口径）；同步 writingStats() 一字不动。
        // 缓存命中时同步回调，本次渲染内回填、无闪烁；未命中时先藏卡（不留
        // 空数字卡），后台算完回主线程一次性呈现。代次号丢弃过期回调。
        statsRequest += 1
        let request = statsRequest
        let accountKey = "profile:\(viewerUserIdValue ?? -1)"
        // 未命中时先藏卡（不留空数字卡 / 旧数字卡），回填时再显；缓存命中时
        // 下方同步回填立即恢复显隐，同一调用内无可见变化。
        statsCard.isHidden = true
        // 缓存命中时 completion 在本调用内同步执行（此时 renderModules 尚未
        // 算容器显隐，容器复核须留给它）；未命中时 completion 在 renderStats
        // 返回后才执行，容器显隐由回填侧复核。callReturned 即区分二者：
        // 同步命中读到 false，异步回填读到 true。
        var callReturned = false
        BearyProfilePersonalLogic.writingStatsAsync(
            accountKey: accountKey,
            entries: visible,
            isOwn: isOwnProfile,
            // 2026-11-14：连续天数按北京时间自然日算——此前传 .current（设备时区），
            // 与服务端 /beary/api/calendar 及全站 BearyBeijingDay（GMT+8）口径不一致，
            // 设备时区≠北京时，同一天的归属会错位，统计卡数字与网页时间线对不上。
            calendar: Self.beijingCalendar
        ) { [weak self] stats in
            guard let self = self, self.statsRequest == request else { return }
            self.applyWritingStats(stats, visible: visible, syncContainerVisibility: callReturned)
        }
        callReturned = true
    }

    /// 写作统计回填：填数、心情／天气行、VoiceOver 读出文案与词汇指纹。
    /// syncContainerVisibility 只在异步回填时为真（见 renderStats 内说明）。
    func applyWritingStats(_ stats: BearyProfilePersonalLogic.WritingStats, visible: [Entry], syncContainerVisibility: Bool) {
        guard stats.total > 0 else {
            statsCard.isHidden = true
            statsWordprintYear = nil
            if syncContainerVisibility {
                syncModulesContainerVisibilityAfterAsyncStats()
            }
            return
        }
        applyStatsLabels(stats)
        // 紧凑版词汇指纹：当年 top 4；当年无词条目时取最近有词条目的年，
        // 年份由词视图标题行明示；当年有篇但无可计词时整节隐藏，不留空标题。
        // 口径与年报首屏同源：visible 已过滤，wordprint 内部再过滤一次。
        // 不在此处同步算（指纹遍历与 NLTokenizer 逐篇分词会卡住个人页渲染）：
        // 先藏旧词——旧年 / 旧号的词绝不在新年份名下多留一帧；命中与未命中
        // 一律后台算完回主线程一次性呈现。
        let currentYear = BearyBeijingDay.deviceCalendar.component(.year, from: Date())
        let availableYears = BearyProfilePersonalLogic.availableYears(entries: visible, isOwn: isOwnProfile, calendar: BearyBeijingDay.deviceCalendar)
        let resolvedYear = availableYears.contains(currentYear) ? currentYear : availableYears.first
        statsWordprintYear = resolvedYear
        statsWordprintView.isHidden = true
        if let resolvedYear = resolvedYear {
            statsWordprintRequest += 1
            let request = statsWordprintRequest
            let accountKey = "profile:\(viewerUserIdValue ?? -1)"
            BearyProfilePersonalLogic.wordprintAsync(
                accountKey: accountKey,
                entries: visible,
                year: resolvedYear,
                isOwn: isOwnProfile,
                calendar: BearyBeijingDay.deviceCalendar
            ) { [weak self] wordprintValue in
                guard let self = self,
                      self.statsWordprintRequest == request,
                      self.statsWordprintYear == wordprintValue.year else { return }
                if wordprintValue.items.isEmpty {
                    self.statsWordprintView.isHidden = true
                } else {
                    self.statsWordprintView.isHidden = false
                    self.statsWordprintView.configure(with: wordprintValue)
                    // 词行在脚部容器内：脚部高度在 renderModules 末尾已按
                    // 无词行定死，词到后须重算脚部，否则新行被裁掉。
                    // refreshFooter 不回调 renderModules，无递归。
                    self.refreshFooter()
                }
            }
        }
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
        let anyVisible = [pastSelfDeliveryCard, statsCard, thisDayCard, randomCard, yearCard].contains { !$0.isHidden }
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

    /// 写作热力图：与写作统计卡同一口径——只算可见篇；无篇时整模块隐藏。
    /// 部分语料（失败态）下按已加载部分画，重试行明示未完整，不冒充全量。
    func renderHeatmap(visible: [Entry]) {
        guard !visible.isEmpty else {
            heatmapView.isHidden = true
            return
        }
        heatmapView.isHidden = false
        heatmapView.configure(entries: visible)
    }

    /// 统计数字 label 赋值（新语料 renderStats 与快照 renderStatsFromSnapshot 共用；
    /// 词行不在内：词行须等新语料重算，快照不带词表）。
    func applyStatsLabels(_ stats: BearyProfilePersonalLogic.WritingStats) {
        statsCard.isHidden = false
        statsTotalValueLabel.text = String(format: NSLocalizedString("profile.stats.total_value", comment: ""), stats.total)
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        let charsText = formatter.string(from: NSNumber(value: stats.totalChars)) ?? "\(stats.totalChars)"
        statsCharsValueLabel.text = charsText
        if let slot = stats.bestSlotStartHour {
            statsSlotValueLabel.text = String(format: "%02d:00–%02d:00", slot, slot + 2)
        } else {
            statsSlotValueLabel.text = "—"
        }
        statsStreakValueLabel.text = String(format: NSLocalizedString("profile.stats.longest_streak_value", comment: ""), stats.longestStreakDays)
        let rhythmNumber: String
        if stats.rhythmDaysPerWeek.truncatingRemainder(dividingBy: 1) == 0 {
            rhythmNumber = "\(Int(stats.rhythmDaysPerWeek))"
        } else {
            rhythmNumber = String(format: "%.1f", stats.rhythmDaysPerWeek)
        }
        statsRhythmValueLabel.text = String(format: NSLocalizedString("profile.stats.rhythm_value", comment: ""), rhythmNumber)
        var parts: [String] = []
        if let moodKey = stats.topMoodKey, let moodName = BearyText.moodNames[moodKey] {
            parts.append(String(format: NSLocalizedString("profile.stats.top_mood", comment: ""), moodName))
        }
        if let weatherKey = stats.topWeatherKey, let weatherName = BearyText.weatherNames[weatherKey] {
            parts.append(String(format: NSLocalizedString("profile.stats.top_weather", comment: ""), weatherName))
        }
        if parts.isEmpty {
            statsMoodWeatherLabel.isHidden = true
        } else {
            statsMoodWeatherLabel.isHidden = false
            statsMoodWeatherLabel.text = parts.joined(separator: " · ")
        }
    }
}
