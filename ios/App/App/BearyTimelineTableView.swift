import UIKit

// Scope a row to one immutable sections snapshot. IndexPath distinguishes even
// identical IDs repeated within one day or across pinned / panel / ordinary rows.
// No Entry, ID, journal text, attributed string, image key or cell survives here.
struct BearyTimelineHeights {
    struct Scope: Equatable {
        let owner: BearyBookmarkProjection.Owner
        let publication: Int
        let rowOwner: UInt64
        let purge: Int
        let cloudClear: Int
        let localClear: BearyLocalClearDurableState.LocalMutationTicket
        let songRevision: UInt64
        let width: CGFloat
        let scale: CGFloat
        let category: UIContentSizeCategory
        let weight: UILegibilityWeight
        let style: UIUserInterfaceStyle
        let direction: UIUserInterfaceLayoutDirection
        let theme: String
        let locale: String
        let language: BearyAppLanguage.Mode
        let layout: BearyImageLayout
    }

    private(set) var revision: UInt64 = 0
    private var scope: Scope?
    // One lease per configured occurrence, even when two cells overlap at the
    // same path during reuse. A detached lease cannot alter its successor.
    final class Row {
        private let assets: BearyProfileAssetsStore.CardRevision
        private var active = true
        private var request: Int?
        private var confirmed = false
        private var fit: CGFloat?

        fileprivate init?() {
            guard let assets = BearyProfileAssetsStore.cardRevision() else { return nil }
            self.assets = assets
        }

        // A fitting pass may precede the asynchronous footer projection.
        // Neither a placeholder nor a pending/failed request is a cache hit.
        var height: CGFloat? {
            guard confirmed, let fit, BearyProfileAssetsStore.cardRevision() == assets else { return nil }
            return fit
        }

        func awaitFooter(_ generation: Int) {
            guard active else { return }
            confirmed = false
            request = generation
        }

        func confirmZero(_ generation: Int) {
            guard active, request == generation,
                  BearyProfileAssetsStore.cardRevision() == assets else { return }
            request = nil
            confirmed = true
        }

        func finish() {
            active = false
            request = nil
            if !confirmed { fit = nil }
        }

        func revoke() {
            confirmed = false
            finish()
        }

        fileprivate func accept(_ value: CGFloat) {
            if active { fit = value }
        }
    }

    private var values: [IndexPath: Row] = [:]
    private var order: [IndexPath] = []
    private var cursor = 0
    static let capacity = 256

    mutating func invalidate() {
        revision &+= 1
        scope = nil
        values.removeAll(keepingCapacity: true)
        order.removeAll(keepingCapacity: true)
        cursor = 0
    }

    mutating func bind(_ current: Scope?) -> UInt64? {
        if scope != current {
            invalidate()
            scope = current
        }
        return current == nil ? nil : revision
    }

    func contains(_ path: IndexPath) -> Bool { values[path]?.height != nil }

    func height(at path: IndexPath, revision token: UInt64) -> CGFloat? {
        guard scope != nil, token == revision else { return nil }
        return values[path]?.height
    }

    mutating func begin(at path: IndexPath, revision token: UInt64) -> Row? {
        guard scope != nil, token == revision, let row = Row() else { return nil }
        if values[path] == nil {
            if order.count < Self.capacity {
                order.append(path)
            } else {
                values.removeValue(forKey: order[cursor])
                order[cursor] = path
                cursor = (cursor + 1) % Self.capacity
            }
        }
        values[path] = row
        return row
    }

    func record(_ height: CGFloat, width: CGFloat, at path: IndexPath, revision token: UInt64, row: Row) {
        guard token == revision, scope?.width == width, values[path] === row,
              height.isFinite, height > 0 else { return }
        row.accept(height)
    }
}

extension BearyTimelineViewController {
    @objc func invalidateTimelineHeights() {
        timelineHeights.invalidate()
    }

    // Do not infer an account from a stale row. Re-prove the registered source
    // and all mutable fences both at lookup and after UIKit actually fits it.
    func heightRevision(for entry: Entry, table: UITableView) -> UInt64? {
        // Media availability and expanded quotes can change outside the snapshot.
        guard !entry.isFaceLocked, !entry.isArchived, entry.quote == nil,
              entry.quoteId?.isEmpty != false, BearyVideoPlayerView.candidateKey(entry) == nil,
              !BearyVoicePlayerView.hasCandidate(entry) else { return nil }
        guard table.bounds.width > 0, batchSelect?.isActive != true, !BearyBatchSelectController.isAnyActive,
              let owner = footerCorpusOwner(for: entry),
              let publication = BearyPeoplePublicationFence.shared.current(),
              let local = BearyLocalClearDurableState.captureLocalMutation(),
              !BearyLocalClearDurableState.hasUnresolved else { return timelineHeights.bind(nil) }
        // A song may have been attached while a previously plain row was
        // offscreen. Do not wait for its store, or decode it on the estimate path.
        guard let songRevision = BearyPublishedSongStore.presentationRevision() else { return nil }
        let traits = table.traitCollection
        let scope = BearyTimelineHeights.Scope(
            owner: owner, publication: publication, rowOwner: BearyPeoplePublicationFence.shared.rowOwnerGeneration,
            purge: BearyEntrySync.shared.purgeGeneration(forAccountId: owner.accountId),
            cloudClear: BearyCloudKitCheckpointStore.currentClearEpoch, localClear: local,
            songRevision: songRevision, width: table.bounds.width, scale: traits.displayScale,
            category: traits.preferredContentSizeCategory,
            weight: traits.legibilityWeight, style: traits.userInterfaceStyle,
            direction: table.effectiveUserInterfaceLayoutDirection, theme: BearyTheme.mode,
            locale: Locale.current.identifier, language: BearyAppLanguage.mode, layout: BearyImageLayout.current)
        return timelineHeights.bind(scope)
    }

    func heightRecorder(at path: IndexPath, entry: Entry, table: UITableView) -> BearyTimelineCell.HeightRecorder? {
        guard let token = heightRevision(for: entry, table: table),
              let measurement = timelineHeights.begin(at: path, revision: token) else { return nil }
        return BearyTimelineCell.HeightRecorder(row: measurement) { [weak self, weak table] width, height in
            guard let self, let table, token == self.timelineHeights.revision,
                  let sections = self.cachedSections, sections.indices.contains(path.section),
                  let row = self.entryRow(forTableRow: path.row, section: path.section),
                  sections[path.section].entries.indices.contains(row),
                  self.heightRevision(for: sections[path.section].entries[row], table: table) == token else { return }
            self.timelineHeights.record(height, width: width, at: path, revision: token, row: measurement)
        }
    }
}

// O-2 拆分：时间线 UITableViewDataSource／Delegate（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

// MARK: - UITableViewDataSource / UITableViewDelegate

extension BearyTimelineViewController: UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching {
    /// 图片排版切档：重载各行，configure 按新档排版图片区（行高自动重算）。
    @objc func handleImageLayoutChanged() {
        invalidateTimelineHeights()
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

    // No offscreen cells, media I/O, attributed-text cache or extra layout pass.
    // Inline attachments and unavailable media remain estimates until actual fitting.
    func estimatedTimelineRowHeight(for entry: Entry, tableWidth: CGFloat,
                                     position: BearyTimelineCell.DatePosition = .timeOnly, paper: Bool = true) -> CGFloat {
        typealias Geometry = BearyTimelineCell.Geometry
        let margin = paper ? Geometry.margin(position, traits: traitCollection, width: tableWidth) : 0
        let width = max(1, tableWidth - Geometry.inset - Geometry.trailing(margin: margin) - margin)
        let sealed = BearyDiaryLock.isLockedUnrevealed(entry: entry)
        let secondary = BearyDynamicType.secondaryFont()
        let showsDay: Bool
        switch position {
        case .timeOnly: showsDay = false
        case .panelFirst: showsDay = true
        case .pinned: showsDay = (sealed || entry.isPinned) && entry.createdAt != nil
        case .day(let day): showsDay = !day.isEmpty && entry.createdAt != nil
        }
        let dayHeight = ceil(max(secondary.lineHeight, BearyDynamicType.secondarySemiboldFont().lineHeight))
        let clock = BearyDynamicType.scaledFont(for: .monospacedDigitSystemFont(ofSize: 15, weight: .regular))
        let stamp = entry.createdAt == nil ? CGSize.zero : ("00:00" as NSString).size(withAttributes: [.font: clock])
        let insets = 1 + (sealed ? Geometry.paperTop + BearySpace.sm : PaperMarks.inset) + Geometry.paperBottom + Geometry.bottom
        let day = CGSize(width: width, height: showsDay && margin == 0 ? dayHeight : 0)
        let time = CGSize(width: stamp.width, height: ceil(stamp.height))
        if sealed {
            // configureSealedCard only installs the date, its spacing and the public seal slot.
            let date = BearyTimelineDateRow.Layout(width: width, dateSize: day, stampSize: time,
                                                   weatherSize: .zero, locked: true, marked: false)
            let slot = entry.hasSealedMediaSlot
                ? BearySealArtwork.mediaFrame(width: width).maxY : BearySealArtwork.textHeight
            return ceil(insets + date.height + BearySpace.sm + slot)
        }
        let geometry = Geometry(entry)
        var weather = ((geometry.weatherText ?? "") as NSString).size(withAttributes: [.font: secondary])
        if geometry.weatherKey != nil {
            weather.width += 14 + (weather.width > 0 ? BearySpace.xs : 0)
            weather.height = max(14, weather.height)
        }
        // A bookmark is projected at display time. Never load the bookmark store per estimate.
        let date = BearyTimelineDateRow.Layout(
            width: width, dateSize: day, stampSize: time,
            weatherSize: CGSize(width: weather.width, height: ceil(weather.height)),
            locked: entry.isFaceLocked, marked: false)
        var height = insets + date.height

        func textHeight(_ text: String, font: UIFont, spacing: CGFloat, lines: Int? = nil) -> CGFloat {
            guard !text.isEmpty else { return 0 }
            let style = NSMutableParagraphStyle()
            style.lineSpacing = spacing
            style.lineBreakMode = .byWordWrapping
            if lines == nil { style.lineBreakStrategy = .pushOut }
            let limit = lines.map { ceil(CGFloat($0) * font.lineHeight + CGFloat($0 - 1) * spacing) }
                ?? CGFloat.greatestFiniteMagnitude
            let rect = (text as NSString).boundingRect(
                with: CGSize(width: width, height: limit), options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font, .paragraphStyle: style], context: nil)
            return min(limit, ceil(rect.height))
        }
        if !geometry.title.isEmpty {
            let font = paper ? Geometry.paperTitleFont(today: false) : BearyDynamicType.cardTitleFont()
            height += textHeight(geometry.title, font: font, spacing: font.lineHeight * Geometry.titleSpacing,
                                 lines: Geometry.titleLines) + BearySpace.sm
        }
        let body = entry.content ?? ""
        let font = BearyText.effectiveBodyFont(BearyDynamicType.diaryBodyFont(), for: body)
        height += textHeight(body, font: font, spacing: BearyDynamicType.bodyLineSpacing(for: font)) + Geometry.textGap

        if BearyVideoPlayerView.candidateKey(entry) != nil {
            height += width / BearyVideoPlayerView.posterAspect(bearyPosterSize(entry: entry)) + BearySpace.md
        }
        if BearyVoicePlayerView.hasCandidate(entry) {
            let timeHeight = ceil(BearyDynamicType.tabularDigitsFont(ofSize: 13).lineHeight)
            let track = 24 + BearySpace.xs + timeHeight + 2 * BearySpace.tightGap
            height += max(BearyVoicePlayerView.minimumHeight, track) + BearySpace.md
        }
        if geometry.grid {
            height += BearyInlineImageGridView.height(forWidth: width, count: geometry.imageKeys.count) + BearySpace.md
        } else if !geometry.imageKeys.isEmpty {
            let fullWidth = geometry.carousel || geometry.bleedSingle
            // The leaf edge excludes the date rail but includes its text padding.
            let leadingLeaf: CGFloat = margin == 0 ? 6 : (margin > 55 ? 74 : 61)
            let trailingLeaf: CGFloat = margin == 0 ? 6 : (margin > 55 ? 11 : 7)
            let page = fullWidth ? max(1, tableWidth - leadingLeaf - trailingLeaf) : width
            let media = fullWidth
                ? BearyImageStrip.fullWidthHeight(forKey: geometry.imageKeys[0], dims: entry.imgDims, pageWidth: page)
                : (paper && geometry.paperPair ? Geometry.pairHeight : geometry.stripHeight(pageWidth: page))
            height += media + BearySpace.md
            if geometry.carousel {
                height += BearyImageCarousel.dotsTopSpacing + BearyImageCarouselDotsView.rowHeight
            }
        }
        if entry.quote != nil || entry.quoteId?.isEmpty == false {
            // The local lock override requires I/O. Never inspect quote text or
            // thumbnails here. Reserve a loading line or a compact source + body.
            var card = 12 + ceil(BearyDynamicType.quoteBodyFont().lineHeight)
            if entry.quote != nil {
                card += ceil(BearyDynamicType.quoteSourceFont().lineHeight) + BearySpace.sm
            }
            height += card + BearySpace.md
        }
        if BearyLocationDisplay.display(entry: entry) != nil || DiaryLocation(entry: entry).hasCoordinates {
            height += max(13, ceil(secondary.lineHeight)) + Geometry.textGap
        }
        if !geometry.tags.isEmpty {
            height += max(Geometry.tagMinimum, ceil(secondary.lineHeight) + 10) + Geometry.textGap
        }
        // Both the add control and bear chip occupy the last row; no trailing stack spacing.
        return ceil(height + BearyDiaryCardDashedAddButton.responseSide)
    }

    /// 估算用表宽：布局前 bounds 仍为 0 时按 view 宽、再按窗口宽／trait 默认列宽回落。
    func estimationTableWidth(using tableView: UITableView) -> CGFloat {
        if tableView.bounds.width > 0 { return tableView.bounds.width }
        if view.bounds.width > 0 { return view.bounds.width }
        return bearyFallbackWidth(for: view)
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        batchSelect?.paperHeight(indexPath) ?? UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        if let batchSelect, batchSelect.isActive { return batchSelect.paperEstimate(indexPath) }
        // 固定 estimatedRowHeight 180 与真实行高（纯文字约 170、有图 400+）差近
        // 200pt，滚动中 contentSize 不断修正会漂移；按模型逐行估算。
        let sections = currentSections()
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else { return 180 }
        let entry = sections[indexPath.section].entries[entryRow]
        if timelineHeights.contains(indexPath), let token = heightRevision(for: entry, table: tableView),
           let measured = timelineHeights.height(at: indexPath, revision: token) { return measured }
        return estimatedTimelineRowHeight(for: entry, tableWidth: estimationTableWidth(using: tableView),
                                          position: datePosition(section: indexPath.section, row: entryRow, in: sections),
                                          paper: usesDiaryPaper(section: indexPath.section, in: sections))
    }

    // MARK: - E-P1-9·离屏 300px 预加载（与 BearyFeedViewController :3356 同口径）

    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        guard batchSelect?.isActive != true else { return }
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
        if let batchSelect, batchSelect.isActive {
            guard let path = batchSelect.paperSourcePath(indexPath),
                  sections.indices.contains(path.section),
                  sections[path.section].entries.indices.contains(path.row) else { return UITableViewCell() }
            let entry = sections[path.section].entries[path.row]
            let owner = footerCorpusOwner(for: entry)
            if let face = batchSelect.paperCell(tableView, indexPath, entry: entry, owner: owner) { return face }
            guard let cell = tableView.dequeueReusableCell(withIdentifier: BearyTimelineCell.reuseIdentifier,
                                                          for: indexPath) as? BearyTimelineCell else { return UITableViewCell() }
            cell.prepareDiarySheet()
            cell.reservePaperCheck = entry.canJoinPaperSelection
            cell.configure(entry: entry, datePosition: datePosition(section: path.section, row: path.row, in: sections),
                           paper: usesDiaryPaper(section: path.section, in: sections), footerSourceOwner: owner)
            return cell
        }
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else {
            return UITableViewCell()
        }
        guard let cell = tableView.dequeueReusableCell(withIdentifier: BearyTimelineCell.reuseIdentifier, for: indexPath) as? BearyTimelineCell else {
            return UITableViewCell()
        }
        cell.onFooterNeedsProjection = { [weak self] in self?.scheduleCardFooterProjection() }
        let configured = sections[indexPath.section].entries[entryRow]
        let recorder = heightRecorder(at: indexPath, entry: configured, table: tableView)
        cell.prepareDiarySheet()
        cell.configure(entry: configured,
                       datePosition: datePosition(section: indexPath.section, row: entryRow, in: sections),
                       paper: usesDiaryPaper(section: indexPath.section, in: sections), footerSourceOwner: footerCorpusOwner(for: configured))
        cell.onMeasuredHeight = recorder
        cell.onEditEntry = onEditEntry
        cell.onDeleteEntry = onDeleteEntry
        cell.onQuoteEntry = onQuoteEntry
        cell.onTagTapped = { [weak self] tag in self?.onOpenTag?(tag) }
        let sectionDay = sections[indexPath.section].dayKey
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
        cell.responsePicker = responsePicker
        cell.onResponseTapped = { [weak self] intent in self?.presentTimelineResponsePicker(intent) }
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



    // The latest diary preview has no second count row. Keep the empty
    // date, pending-sync notice and retry; a populated/loaded day starts at its paper.
    private func hasPanelHeader(_ section: Int) -> Bool {
        let sections = currentSections()
        guard isDayPanelSection(section, in: sections), let dayKey = selectedDayKey else { return false }
        return sections[section].entries.isEmpty || dayState == .failed
            || (dayState == .loaded && BearyEntrySync.shared.hasPendingRefetch(dayKey: dayKey))
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard batchSelect?.isActive != true, hasPanelHeader(section), let dayKey = selectedDayKey else { return nil }
        let empty = currentSections()[section].entries.isEmpty
        let parts = dayPanelTitleParts(key: dayKey, includeWeekday: empty)
        let notice = parts.failed ? parts.suffix : NSLocalizedString("timeline.day_panel.syncing_suffix", comment: "")
        let title = empty ? parts.head + parts.suffix
            : notice.trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
        let header = BearyTimelineDayHeaderView(kind: .dayPanel)
        header.configure(title: title, showsRetry: parts.failed)
        if parts.failed {
            header.onRetry = { [weak self] in self?.retryDayPanel() }
        }
        return header
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        batchSelect?.isActive != true && hasPanelHeader(section) ? UITableView.automaticDimension : .leastNonzeroMagnitude
    }

    func tableView(_ tableView: UITableView, estimatedHeightForHeaderInSection section: Int) -> CGFloat {
        batchSelect?.isActive != true && hasPanelHeader(section) ? 40 : .leastNonzeroMagnitude
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        guard batchSelect?.isActive != true else { return }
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
        let entry = sections[indexPath.section].entries[entryRow]
        let cell = tableView.cellForRow(at: indexPath) as? BearyTimelineCell
        if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            // Revealing is not navigation. Don't consume the next tap's throttle.
            guard cell?.lockBlurView.matches(entry) == true else { return }
        } else {
            guard navigationThrottle.tryFire(interval: 0.8) else { return }
            detailOccurrence = entry.id.map { ($0, sections[indexPath.section].dayKey) }
        }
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
        (cell as? BearyTimelineCell)?.receiveSongHost(self)
        (cell as? BearyTimelineCell)?.refreshBookmarkProjection(BearyBookmarkStore.currentProjection())
        batchSelect?.installAccessibilityEntry(on: cell, entryID: (cell as? BearyTimelineCell)?.displayedEntryId)
        guard batchSelect?.isActive != true else { return }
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
        if cell is BearyTimelineCell, tableView.isDragging || tableView.isDecelerating {
            daySwitchStagger[indexPath] = nil
            staggerInsertOrder[indexPath] = nil
            if batchSelect?.isActive != true { paperArrival.begin(cell) }
            return
        }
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

    private func presentTimelineResponsePicker(_ intent: BearyDiaryLock.ResponseIntent) {
        responsePicker.present(intent, from: self, matches: { [weak self] in
            self?.currentSections().contains(where: { section in
                section.entries.contains(where: { intent.matches($0) })
            }) == true
        }, apply: { [weak self] saved in
            guard let self else { return }
            if let owner = self.footerCorpusOwner(for: intent.entry) {
                self.registerFooterCorpus(entries: [saved], owner: owner)
            }
            self.applyTimelineResponse(original: intent.entry, entry: saved)
        })
    }

    /// 把回应结果写回时间线三处模型，只重刷该篇所在行（置顶区与
    /// 日期区可能各有一行，全刷），chip 0.14s 淡入＋0.92→1，
    /// 不再整表 reloadData（审计 1215 动效缺口：回应 chip 整表刷新）。
    private func applyTimelineResponse(original: Entry, entry: Entry) {
        guard let entryId = entry.id else { return }
        // Mutating any backing collection invalidates cachedSections.
        // Retain the rendered snapshot before its rows acquire the new revision.
        var sections = currentSections()
        for index in timelineEntries.indices where timelineEntries[index].id == entryId && BearyEntrySyncStore.sameDisplayedRow(timelineEntries[index], original) {
            timelineEntries[index] = entry
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId && BearyEntrySyncStore.sameDisplayedRow(dayEntries[index], original) {
            dayEntries[index] = entry
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var changed = false
            for index in list.indices where list[index].id == entryId && BearyEntrySyncStore.sameDisplayedRow(list[index], original) {
                list[index] = entry
                changed = true
            }
            if changed { dayEntriesCache[key] = list }
        }
        var indexPaths: [IndexPath] = []
        for sectionIndex in sections.indices {
            for row in sections[sectionIndex].entries.indices
            where sections[sectionIndex].entries[row].id == entryId && BearyEntrySyncStore.sameDisplayedRow(sections[sectionIndex].entries[row], original) {
                sections[sectionIndex].entries[row] = entry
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


extension UIViewController {
    func presentTimelineImageViewer(entry viewerEntry: Entry, cell: BearyTimelineCell, keys: [String], index: Int,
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
}
