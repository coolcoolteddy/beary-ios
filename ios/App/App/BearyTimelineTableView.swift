import UIKit

// O-2 拆分：时间线 UITableViewDataSource／Delegate（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

// MARK: - UITableViewDataSource / UITableViewDelegate

extension BearyTimelineViewController: UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching {
    /// 图片排版切档：重载各行，configure 按新档排版图片区（行高自动重算）。
    @objc func handleImageLayoutChanged() {
        tableView.reloadData()
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        return currentSections().count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        let sections = currentSections()
        guard section < sections.count else { return 0 }
        return sections[section].entries.count
    }

    /// 时间线行高估算（正文行距 pitch = 字号×1.41、lineSpacing 口径，不折叠，与卡片
    /// 1.6/6 行封顶不同口径，见 configure 内 2026-12-10 注释）。正文列宽按约束取：左 16 + 右 16，共 32。
    /// 引用卡/足行等可变行取固定近似值，允许几十 pt 误差。
    func estimatedTimelineRowHeight(for entry: Entry, tableWidth: CGFloat) -> CGFloat {
        let contentWidth = max(0, tableWidth - 32)
        if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            return BearyDiaryLock.maskedHeight(for: entry, contentWidth: contentWidth)
        }
        let text = entry.content ?? ""
        let bodyFont = BearyText.effectiveBodyFont(BearyDynamicType.diaryBodyFont(), for: text)
        let textHeight = BearyDiaryCardCell.estimatedTextHeight(text, width: contentWidth, lineSpacing: BearyDynamicType.bodyLineSpacing(for: bodyFont), font: bodyFont)
        let imageKeys = (entry.images ?? []).filter { !$0.isEmpty && !BearyGIF.isInlineImageKey($0, content: text, title: entry.title ?? "") }
        let hasImages = !imageKeys.isEmpty
        let hasTitle = !(entry.title ?? "").trimmed.isEmpty
        let hasQuote = entry.quote != nil || entry.quoteId != nil
        let hasLocation = !(entry.locationName ?? "").isEmpty || !(entry.locationDistrict ?? "").isEmpty
        let hasWeather = (entry.weather).flatMap { BearyText.weatherNames[$0] } != nil

        var height: CGFloat = 6 + 14  // 列顶 + 栈顶
        height += 28   // meta 行（⋯钮 28）
        height += 12   // meta→正文
        if hasTitle { height += BearyDynamicType.cardTitleFont().lineHeight * 1.24 * 2 + BearySpace.sm }  // 标题行（最多 2 行，G1-10；行 pitch 1.36，2026-12-10 Li 定）+ 标题→正文 12
        height += textHeight
        height += 14   // 正文→下行
        if hasImages {
            if BearyImageLayout.current == .grid && imageKeys.count > 1 {
                // 九宫格档：网格高（与内联视图同一公式，宽取内容列宽）+ 间距；单图仍走图片条。
                height += BearyInlineImageGridView.height(forWidth: contentWidth, count: imageKeys.count) + 12
            } else if BearyImageLayout.current == .carousel && imageKeys.count > 1 {
                // 轮播档：统一容器高（出血页宽＝表宽 3:4 夹 [216,340]）＋条→圆点 8
                // ＋圆点行 16＋圆点→下行 12。
                height += BearyImageStrip.carouselHeight(pageWidth: tableWidth) + BearyImageCarousel.dotsTopSpacing + BearyImageCarouselDotsView.rowHeight + BearySpace.md
            } else if BearyImageLayout.current != .row && imageKeys.count == 1 {
                // 单图跟版式：完整显示统一高（轮播出血按表宽、九宫格列宽）＋间距，无圆点行。
                height += BearyImageStrip.carouselHeight(pageWidth: BearyImageLayout.current == .carousel ? tableWidth : contentWidth) + 12
            } else {
                height += BearyImageStrip.height + 12                           // 图片条 + 间距
            }
        }
        if hasQuote { height += 72 + 12 }                             // 引用卡（近似）+ 间距
        if hasLocation || hasWeather { height += 18 + 14 }             // 底行（位置左＋天气右，G1-06）+ 间距
        if entry.isMine == true { height += 17 }                      // 编辑行
        if entry.isPinned { height += 17 + 6 }                       // 置顶标识行 + 间距
        height += 6 + 8  // 栈底 + 列底
        return height
    }

    /// 估算用表宽：布局前 bounds 仍为 0 时按 view 宽、再按窗口宽／trait 默认列宽回落。
    func estimationTableWidth(using tableView: UITableView) -> CGFloat {
        if tableView.bounds.width > 0 { return tableView.bounds.width }
        if view.bounds.width > 0 { return view.bounds.width }
        return bearyFallbackWidth(for: view)
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        // 固定 estimatedRowHeight 180 与真实行高（纯文字约 170、有图 400+）差近
        // 200pt，滚动中 contentSize 不断修正会漂移；按模型逐行估算。
        let sections = currentSections()
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else { return 180 }
        return estimatedTimelineRowHeight(for: sections[indexPath.section].entries[entryRow], tableWidth: estimationTableWidth(using: tableView))
    }

    // MARK: - E-P1-9·离屏 300px 预加载（与 BearyFeedViewController :3356 同口径）

    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        guard BearyTimelineViewController.isTimelineRowPrefetchEnabled else { return }
        let sections = currentSections()
        guard sections.isEmpty == false else { return }
        // 行图预热：只暖行顶已进入“可视底 + 300px”的行（窗口与流量口径
        // 由 BearyLoadingUX / BearyImagePrefetcher 定，与广场一致）。
        BearyLoadingUX.prefetchNearViewport(tableView: tableView, indexPaths: indexPaths, entryForRow: { path in
            guard path.section < sections.count, path.row < sections[path.section].entries.count else { return nil }
            return sections[path.section].entries[path.row]
        }, viewerId: SessionManager.shared.currentUser?.id)
        // 邻近页数据：预取行所在日 ±1 天的日数据（只写日缓存，不动面板
        // 与时间线行；去重、让路与失败静默均由 prefetchAdjacentDays 定）。
        var seenDayKeys = Set<String>()
        for path in indexPaths {
            guard path.section < sections.count else { continue }
            let key = sections[path.section].dayKey
            guard seenDayKeys.contains(key) == false else { continue }
            seenDayKeys.insert(key)
            prefetchAdjacentDays(for: key)
        }
    }

    func tableView(_ tableView: UITableView, cancelPrefetchingForRowsAt indexPaths: [IndexPath]) {
        // 预取只暖缓存、无取消语义（在途预取由 BearyImagePrefetcher 预算管理），与广场 :3366 同口径。
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let sections = currentSections()
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else {
            return UITableViewCell()
        }
        guard let cell = tableView.dequeueReusableCell(withIdentifier: BearyTimelineCell.reuseIdentifier, for: indexPath) as? BearyTimelineCell else {
            return UITableViewCell()
        }
        cell.onFooterNeedsProjection = { [weak self] in self?.scheduleCardFooterProjection() }
        cell.configure(entry: sections[indexPath.section].entries[entryRow],
                       showsPinnedDate: isPinnedSection(indexPath.section, in: sections),
                       footerSourceOwner: footerCorpusOwner(for: sections[indexPath.section].entries[entryRow]))
        cell.setTimelineRowPosition(
            isFirstInDay: entryRow == 0,
            isLastInDay: entryRow == sections[indexPath.section].entries.count - 1
        )
        cell.onEditEntry = onEditEntry
        cell.onDeleteEntry = onDeleteEntry
        cell.onQuoteEntry = onQuoteEntry
        cell.onTagTapped = { [weak self] tag in self?.onOpenTag?(tag) }
        let sectionDay = sections[indexPath.section].dayKey
        let configured = sections[indexPath.section].entries[entryRow]
        let wasLocked = configured.isFaceLocked
        let proof = BearyEntrySyncStore.LockCardProof(configured, binding: configured.cardCallbackBinding,
                                                       row: entryRow, generation: cell.lockBlurView.menuGeneration)
        cell.onMoreEntry = { [weak self, weak lockMenu, weak cell] callback, _ in
            guard let lockMenu, self?.lockMenu === lockMenu, let self, let cell else { return }
            guard cell.lockBlurView.consumeMenuPress() else {
                BearyDiaryLock.LockMenu.refreshAfterRejectedTap(in: self.tableView)
                return
            }
            let source: Entry
            if wasLocked || callback.isFaceLocked {
                let current = self.currentSections()
                guard BearyDiaryLock.LockMenu.currentCard(cell, in: self.tableView, at: indexPath),
                      current.indices.contains(indexPath.section), current[indexPath.section].dayKey == sectionDay,
                      let row = self.entryRow(forTableRow: indexPath.row, section: indexPath.section),
                      let exact = proof?.resolve(current[indexPath.section].entries, at: row,
                          generation: cell.lockBlurView.menuGeneration, callback: callback) else {
                    BearyDiaryLock.LockMenu.refreshAfterRejectedTap(in: self.tableView)
                    return
                }
                source = exact
            } else {
                source = callback
            }
            self.presentTimelineMoreMenu(entry: source, at: indexPath, sectionDay: sectionDay, row: entryRow)
        }
        cell.onResponseTapped = { [weak self] entry in self?.presentTimelineResponsePicker(entry: entry) }
        // N7：复用独立文件内的查看器，全屏模态弹出（已弹出时不叠加、减动效直显）。
        let viewerBinding = sections[indexPath.section].entries[entryRow].cardCallbackBinding
        cell.onTapImages = { [weak self, weak cell] keys, index, originFrame, thumbnail, originCornerRadius in
            guard let self, let cell, self.presentedViewController == nil,
                  let viewerEntry = self.sourceForCard(viewerBinding) else { return }
            // 日记上锁容器层双保险：cell 层已验，这里再核日文件最新锁态，
            // 防复用串篇／锁态刚变更时灯箱直达（揭示期内免验）。
            BearyDiaryLock.openAfterVerification(entry: viewerEntry, sourceView: cell.lockBlurView) { [weak self, weak cell] in
                guard let cell else { return }
                self?.presentTimelineImageViewer(entry: viewerEntry, cell: cell, keys: keys, index: index,
                                                 originFrame: originFrame, thumbnail: thumbnail,
                                                 originCornerRadius: originCornerRadius)
            }
        }
        return cell
    }

    private func sourceForCard(_ binding: Entry) -> Entry? {
        guard binding.isFaceLocked else { return binding }
        guard let id = binding.id else { return nil }
        for section in currentSections() {
            if let entry = section.entries.first(where: {
                $0.id == id && $0.isFaceLocked && $0.faceLockedAt == binding.faceLockedAt
            }) { return entry }
        }
        return nil
    }

    private func presentTimelineImageViewer(entry viewerEntry: Entry, cell: BearyTimelineCell, keys: [String], index: Int,
                                            originFrame: CGRect?, thumbnail: UIImage?,
                                            originCornerRadius: CGFloat) {
        guard presentedViewController == nil else { return }
        let binding = cell.lockBlurView.bindingGeneration
        // 默认示例日记：bundle: 图走本地图模式直显，不拼服务端 URL。
        if index >= 0, index < keys.count, let localImage = BearySampleDiaries.bundledImage(forKey: keys[index]) {
            self.presentImageViewer(startIndex: 0, localImages: [localImage], thumbnail: thumbnail, originFrame: originFrame, originCornerRadius: originCornerRadius) { viewer in
                viewer.dismissOriginProvider = { [weak cell] index in
                    guard let cell, cell.window != nil, cell.lockBlurView.bindingGeneration == binding,
                          !cell.isLockFoamActive else { return nil }
                    return cell.thumbOrigin(at: index)
                }
            }
            return
        }
        self.presentImageViewer(imageKeys: keys, liveVideos: viewerEntry.liveVideos, startIndex: index, thumbnail: thumbnail, originFrame: originFrame, originCornerRadius: originCornerRadius) { viewer in
            // 展示审计 G7-07：关场回当前图——实时取可见行缩略图的原处（按 entryId 定位行、按下标取格）；
            // 行已滚出视口或被复用时返回 nil、走淡出兜底。
            viewer.dismissOriginProvider = { [weak cell] index in
                guard let cell, cell.window != nil, cell.lockBlurView.bindingGeneration == binding,
                      !cell.isLockFoamActive else { return nil }
                return cell.thumbOrigin(at: index)
            }
        }
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let sections = currentSections()
        guard section < sections.count else { return nil }
        // 置顶区无组头（只有一篇也不加标题说明）。
        if isPinnedSection(section, in: sections) { return nil }
        let isDayPanel = isDayPanelSection(section, in: sections)
        // 真实组头与吸顶条共用 BearyTimelineDayHeaderView 同一组件、同一套
        // 指标（2026-12-17 吸顶重做，单源防漂）：日期组上 18／下 2、当日
        // 面板上 BearySpace.sm／下 4，左缩进 16，粗体 13 灰整行同款
        // （2026-12-06 Li 定当日面板头与分区头同一套字），不透明底防透字。
        let title: String
        var dayPanelFailed = false
        if isDayPanel, let dayKey = selectedDayKey {
            let parts = dayPanelTitleParts(key: dayKey)
            dayPanelFailed = parts.failed
            title = parts.head + parts.suffix
        } else {
            title = sections[section].title
        }
        let header = BearyTimelineDayHeaderView(kind: isDayPanel ? .dayPanel : .date)
        // R15-L1：当日失败时日期保留、日期旁出文字重试钮（重拉当日，
        // 不清行）；第 15 项“失败文案本身即重试入口（再点日期）”已废止。
        header.configure(title: title, showsRetry: isDayPanel && dayPanelFailed)
        if isDayPanel && dayPanelFailed {
            header.onRetry = { [weak self] in self?.retryDayPanel() }
        }
        return header
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        // 置顶区无组头、不占高度。
        if isPinnedSection(section, in: currentSections()) { return .leastNonzeroMagnitude }
        return UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        let sections = currentSections()
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        if batchSelect?.isActive == true { return }
        let sections = currentSections()
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else { return }
        guard navigationThrottle.tryFire(interval: 0.8) else { return }
        let entry = sections[indexPath.section].entries[entryRow]
        let cell = tableView.cellForRow(at: indexPath) as? BearyTimelineCell
        detailOccurrence = entry.id.map { ($0, sections[indexPath.section].dayKey) }
        BearyDiaryLock.withTappedFoam(cell?.lockBlurView) {
            onOpenEntry?(entry)
        }
    }

    /// 左滑只剩删除（公开／私密均可，容器确认流程不变）。
    /// 右滑无动作（2026-12-13 Li 定删右滑编辑与引用，编辑走 ••• 菜单）。
    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        // 多选态禁左滑删除：滑动中误触发整卡左移截断（2026-12-14 真机）。
        if batchSelect?.isActive == true { return nil }
        let sections = currentSections()
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else { return nil }
        let entry = sections[indexPath.section].entries[entryRow]
        let delete = UIContextualAction(style: .destructive, title: NSLocalizedString("diary.delete", comment: "")) { [weak self] _, _, completion in
            self?.onDeleteEntry?(entry)
            completion(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        (cell as? BearyTimelineCell)?.refreshBookmarkProjection(BearyBookmarkStore.currentProjection())
        scheduleCardFooterProjection()
        // 110：相邻项图片预取——行将上屏时，把同组下一行与下一组首行
        // 的首张正文图经 BearyImageLoader 预热（时间线无头像行，头像预取
        // 是社交期残留、逐行白发加载，已删；内存 + 磁盘命中后
        // 主图秒出；只发加载请求，不改布局、不加骨架、不碰错峰队列，
        // 放在错峰逻辑之前、且不早退，保证每行都触发）。
        do {
            let sections = currentSections()
            if indexPath.section < sections.count,
               let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
               entryRow < sections[indexPath.section].entries.count {
                var upcoming: [Entry] = []
                let sectionEntries = sections[indexPath.section].entries
                if entryRow + 1 < sectionEntries.count {
                    upcoming.append(sectionEntries[entryRow + 1])
                }
                if indexPath.section + 1 < sections.count, let first = sections[indexPath.section + 1].entries.first {
                    upcoming.append(first)
                }
                for entry in upcoming where !entry.isFaceLocked {
                    // 卡片糊同款：首图预热与时间线条同口径的全尺寸图。
                    if let firstKey = entry.images?.first, let imageURL = BearyImageURLs.imageURL(key: firstKey, thumb: false) {
                        // 112：预取与卡片展示同宽下采样（卡片 bearyStripWidth 同公式，
                        // 见 BearyTimelinePrefetchStrip）——旧口径不带宽度时内存键
                        // 与展示键不一致，预取只暖磁盘、展示仍需解码一遍
                        //（灯箱 111 同款问题）。
                        _ = BearyImageLoader.shared.load(url: imageURL, downsampleToWidth: BearyTimelinePrefetchStrip.width(for: entry) * UIScreen.main.scale) { _ in }
                    }
                }
            }
        }
        // N3：切日新行错峰滑入——cell 即将上屏时从透明 + 下偏 12 起播，
        // 按面板行序号错峰（步进 0.03s、封顶 0.24s，下偏 12pt，预览定版③；减动效时队列为空，不播）。
        // 与 M2 同机制：播过即摘、代际不符即弃；仅新日行播，已有行不重播。
        // 只动 transform/opacity，严禁逐帧改 height。
        if let dayOrder = daySwitchStagger[indexPath] {
            daySwitchStagger[indexPath] = nil
            if daySwitchGeneration == staggerGeneration {
                if let slide = daySwitchSlideDirection {
                    // 换日定向滑入：整版同向齐滑 normal 档，不逐行错峰（两种动效不打架）。
                    // 更早的日子往下翻，行自下方滑入；更晚的往上翻，行自上方滑入；
                    // 入场位移 ±12pt（预览定版③，与筛选过渡同距）。队列播完即清方向。
                    let entryY: CGFloat = slide == .earlier ? BearySpace.md : -BearySpace.md
                    cell.alpha = 0
                    cell.transform = CGAffineTransform(translationX: 0, y: entryY)
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
                        cell.alpha = 1
                        cell.transform = .identity
                    }, completion: nil)
                    if daySwitchStagger.isEmpty { daySwitchSlideDirection = nil }
                    return
                }
                // 切日错峰同走入场配置（性能口径批 24）：只前 6 行、
                // 步进递减、总封顶 0.25s；位移仍 12pt。
                guard BearyEntranceConfig.shouldStagger(for: .firstLoad, order: dayOrder) else { return }
                cell.alpha = 0
                cell.transform = CGAffineTransform(translationX: 0, y: BearySpace.md)
                UIView.animate(withDuration: BearyEntranceConfig.duration,
                               delay: BearyEntranceConfig.delay(for: .firstLoad, order: dayOrder),
                               options: [.curveEaseOut, .allowUserInteraction], animations: {
                    cell.alpha = 1
                    cell.transform = .identity
                }, completion: nil)
                return
            }
        }
        // M2：分页新增行错峰滑入——cell 即将上屏时从透明 + 下偏起播，
        // 按原始序号错峰（减动效时队列为空，不播）。
        guard let order = staggerInsertOrder[indexPath] else { return }
        staggerInsertOrder[indexPath] = nil
        // 80 包 A2-3②：队列代际不符时丢弃残留条目，不在新数据行上重播旧错峰。
        guard staggerQueueGeneration == staggerGeneration else { return }
        // 入场走 BearyEntranceConfig（性能口径批 24）：只首屏前 6 行
        // 错峰、步进递减、总封顶 0.25s；分页不排队（见分页落表），
        // 残留分页队列条目在此直接落终值不播。减动效时队列为空。
        let entranceKind: BearyEntranceConfig.Kind = staggerInsertFirstLoad ? .firstLoad : .pagination
        // 动效叠加修复（2026-12-21）：启动 veil 在场时首载行错峰
        // 落终值不播——veil 下空播、揭开再播等于播两遍；veil 退完
        // 后才到的数据不在此列，首载错峰正常播一层。
        if staggerInsertFirstLoad, SceneDelegate.chrome?.launchVeilView != nil { return }
        guard BearyEntranceConfig.shouldStagger(for: entranceKind, order: order) else { return }
        cell.alpha = 0
        cell.transform = CGAffineTransform(translationX: 0, y: BearyEntranceConfig.yOffset(for: entranceKind))
        UIView.animate(withDuration: BearyEntranceConfig.duration,
                       delay: BearyEntranceConfig.delay(for: entranceKind, order: order),
                       options: [.curveEaseOut, .allowUserInteraction], animations: {
            cell.alpha = 1
            cell.transform = .identity
        }, completion: nil)
    }

    // N3：切日组头淡入（一次性：标志消费后不再重播；减动效时标志不置位）。
    // 只动组头 holder 的 alpha，组头节点本身由 viewForHeaderInSection 新建，
    // 不重建已有行、不碰高度。
    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        guard daySwitchTitleFade, isDayPanelSection(section, in: currentSections()) else { return }
        daySwitchTitleFade = false
        view.alpha = 0
        UIView.animate(withDuration: BearyMotion.micro, animations: {
            view.alpha = 1
        })
    }

    // 滚动收栏在 BearyTimelineHeader.scrollViewDidScroll（Li 2026-12-13
    // 定恢复：上滑藏顶栏/底栏/FAB，下滑恢复），本文件不做藏栏。
}

extension BearyTimelineViewController {
    /// 共享转场源元素现查：只认当前可见行里同一篇的卡（滚出屏／已复用
    /// 即空，调用方降级纯视差）。
    func sharedElementSources(entryId: String) -> [BearySharedHeroSource] {
        guard let path = detailRow(for: entryId),
              let cell = tableView.cellForRow(at: path) as? BearyTimelineCell else { return [] }
        return cell.sharedElementSources(entryId: entryId)
    }

    /// 该篇卡片图片条当前位置（进详情定页／定偏移用）；卡不在可见行回 nil。
    func imageStripPosition(entryId: String) -> (page: Int, offset: CGFloat)? {
        guard let path = detailRow(for: entryId),
              let cell = tableView.cellForRow(at: path) as? BearyTimelineCell else { return nil }
        return cell.imageStripPosition(entryId: entryId)
    }

    /// 详情图片位置同步回可见卡（返回落同图）；卡已滚出／复用即无事发生。
    func syncImageStripPosition(entryId: String, page: Int, offset: CGFloat) {
        for cell in tableView.visibleCells {
            if let timelineCell = cell as? BearyTimelineCell {
                timelineCell.syncImageStripPosition(entryId: entryId, page: page, offset: offset)
            }
        }
    }

    /// 时间线小熊回应：开弹窗选一个（单贴，点已贴的取消），
    /// 先行改模型＋本地落盘，服务端失败回滚。
    func presentTimelineResponsePicker(entry: Entry) {
        guard presentedViewController == nil else { return }
        let sheet = BearyEmotePickerSheetViewController()
        sheet.selectedKey = BearyBearResponse.currentKey(entry: entry)
        sheet.onPick = { [weak self] pickedKey in
            self?.dismiss(animated: BearyMotion.animated(true)) {
                guard let self = self else { return }
                let updated = BearyBearResponse.applying(key: pickedKey, to: entry)
                self.applyTimelineResponse(entry: updated)
                BearyBearResponse.persist(entry: updated)
                // 小熊回应选定/取消 selection（2026-12-20 Li 批准）：本地落地后震，
                // 服务端失败回滚不补震，一动作一震。
                BearyHaptics.selection()
                BearyBearResponse.submit(previous: entry, updated: updated) { [weak self] rollback in
                    // rollback 非 nil 即本请求仍是最新选择且服务端没落定，
                    // 回滚到服务端确认态（见 BearyBearResponse.submit）。
                    guard let self = self, let rollback = rollback else { return }
                    self.applyTimelineResponse(entry: rollback)
                    BearyBearResponse.persist(entry: rollback)
                    BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
                }
            }
        }
        BearySystemSheet.present(sheet, from: self)
    }

    /// 把回应结果写回时间线三处模型，只重刷该篇所在行（置顶区与
    /// 日期区可能各有一行，全刷），chip 0.14s 淡入＋0.92→1，
    /// 不再整表 reloadData（审计 1215 动效缺口：回应 chip 整表刷新）。
    private func applyTimelineResponse(entry: Entry) {
        guard let entryId = entry.id else { return }
        for index in timelineEntries.indices where timelineEntries[index].id == entryId {
            timelineEntries[index].emotes = entry.emotes
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId {
            dayEntries[index].emotes = entry.emotes
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var changed = false
            for index in list.indices where list[index].id == entryId {
                list[index].emotes = entry.emotes
                changed = true
            }
            if changed { dayEntriesCache[key] = list }
        }
        // 分区快照就地补丁 emotes（标签筛选态的分区来自盘上数据，
        // 落盘未到时重建会读回旧回应）；行位不因回应变化而变。
        var sections = currentSections()
        var indexPaths: [IndexPath] = []
        for sectionIndex in sections.indices {
            for row in sections[sectionIndex].entries.indices
            where sections[sectionIndex].entries[row].id == entryId {
                sections[sectionIndex].entries[row].emotes = entry.emotes
                indexPaths.append(IndexPath(row: row, section: sectionIndex))
            }
        }
        cachedSections = sections
        guard !indexPaths.isEmpty else { return }
        // 表内已渲染行数与分区快照对不上（数据刚变未刷）时单行 reload
        // 会越界，退回整表刷新保正确。
        let rendered = indexPaths.allSatisfy {
            $0.section < tableView.numberOfSections
                && $0.row < tableView.numberOfRows(inSection: $0.section)
        }
        if rendered {
            tableView.reloadRows(at: indexPaths, with: .none)
        } else {
            tableView.reloadData()
        }
        for indexPath in indexPaths {
            (tableView.cellForRow(at: indexPath) as? BearyTimelineCell)?.popInResponseChip(entryId: entryId)
        }
    }
}
