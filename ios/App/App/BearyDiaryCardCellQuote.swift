import UIKit

// O-2 拆分：引用 lite 卡与引用缓存（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

extension BearyDiaryCardCell {
    static func currentQuoteBucket() -> String {
        if let id = SessionManager.shared.currentUser?.id { return String(id) }
        return "local"
    }
    /// 当前账号桶的引用缓存（读写均走本桶；外部 removeValue/下标写入同样经此代理）。
    static var quoteCache: [String: Entry] {
        get { quoteCacheBuckets[currentQuoteBucket()] ?? [:] }
        set { quoteCacheBuckets[currentQuoteBucket()] = newValue }
    }

    static func resetQuoteFetchState() {
        BearyQuoteLocalResolver.invalidateAll()
        quoteFetchGeneration += 1
        quoteCacheBuckets = [:]
        quoteFailedIds = []
        quoteLoadingIds = []
        quoteCacheOrder = []
    }

    /// 换桶：桶变了才清空（同桶重调不丢缓存）；Feed 切号与冷启动首桶均走这里。
    static func switchQuoteCacheOwner(to bucket: String) {
        guard bucket != quoteCacheOwnerKey else { return }
        quoteCacheOwnerKey = bucket
        resetQuoteFetchState()
    }

    /// 读缓存：命中时把键移到队尾（最新用过），保持 LRU 顺序。
    static func cachedQuote(for quoteId: String) -> Entry? {
        guard BearyQuoteLocalResolver.legacyCacheIsCurrent() else {
            quoteCacheBuckets = [:]
            quoteCacheOrder = []
            return nil
        }
        let privacy = BearyQuoteLocalResolver.localPrivacy(quoteId: quoteId)
        guard privacy == .ordinary || privacy == .unobserved else { return nil }
        guard let entry = quoteCache[quoteId] else {
            quoteCacheOrder.removeAll { $0 == quoteId }
            return nil
        }
        quoteCacheOrder.removeAll { $0 == quoteId }
        quoteCacheOrder.append(quoteId)
        return entry
    }

    /// 写缓存：定量 100，超量从队头逐出最久未用；写入失败集合里若有该 id
    /// 一并清除（成功拉到即不再是失败态）。
    static func storeQuote(_ entry: Entry, for quoteId: String) {
        _ = storeQuote(entry, for: quoteId, requestBucket: currentQuoteBucket(), generation: quoteFetchGeneration)
    }

    /// 写缓存（带请求校验）：仅当请求桶仍为当前桶且代次仍为当前代次时写入；
    /// 过期回包返回 false，且不写缓存、不动失败集与 LRU。服务端实际
    /// visibility 原样存入，绝不根据正文是否非空推断公开状态（公开判定在
    /// 落卡处走 isPublic，本处只存不判）。
    @discardableResult
    static func storeQuote(_ entry: Entry, for quoteId: String, requestBucket: String, generation: Int) -> Bool {
        guard requestBucket == currentQuoteBucket(), generation == quoteFetchGeneration else { return false }
        if !BearyQuoteLocalResolver.legacyCacheIsCurrent() {
            quoteCacheBuckets = [:]
            quoteCacheOrder = []
        }
        guard BearyQuoteLocalResolver.admitLegacyCacheWrite(quoteId: quoteId) else { return false }
        quoteCache[quoteId] = entry
        quoteFailedIds.remove(quoteId)
        quoteCacheOrder.removeAll { $0 == quoteId }
        quoteCacheOrder.append(quoteId)
        while quoteCacheOrder.count > quoteCacheLimit {
            let oldest = quoteCacheOrder.removeFirst()
            quoteCache.removeValue(forKey: oldest)
        }
        return true
    }

    /// A confirmed local lock/hidden source has no readable cached body.
    /// Rendering may discard its cache without cancelling other cells' metadata requests.
    static func discardReadableQuoteCache(id: String) {
        BearyQuoteLocalResolver.discardReadableCache(quoteId: id)
        for bucket in quoteCacheBuckets.keys {
            quoteCacheBuckets[bucket]?.removeValue(forKey: id)
        }
        quoteCacheOrder.removeAll { $0 == id }
    }

    /// 定向失效（删除/转私密/举报/拉黑清行时调）：清掉该篇作为被引源的
    /// 缓存与失败态，下次 configure 重新拉取、按现行可见性渲染占位；
    /// 在途 loading 不动——在途回包落的是服务端现态（私密占位/失败），
    /// 不会把旧正文写回，动 loading 反而会让重配重复发请求。
    static func invalidateQuote(forQuoteId quoteId: String) {
        BearyQuoteLocalResolver.invalidate(quoteId: quoteId)
        quoteCache.removeValue(forKey: quoteId)
        quoteCacheOrder.removeAll { $0 == quoteId }
        quoteFailedIds.remove(quoteId)
        quoteLoadingIds.remove(quoteId)
    }

    /// 定向失效：被引篇删除/转非公开时清掉该篇在全部桶里的引用缓存与失败态，
    /// 下次渲染重新拉取、不再按旧可见性出全文（只收紧，不放宽）。
    static func invalidateQuote(id: String) {
        guard !id.isEmpty else { return }
        BearyQuoteLocalResolver.invalidate(quoteId: id)
        for bucket in quoteCacheBuckets.keys {
            quoteCacheBuckets[bucket]?.removeValue(forKey: id)
        }
        quoteFailedIds.remove(id)
        quoteLoadingIds.remove(id)
    }

    /// 2026-12-06 本地优先收窄：互关验证已死（引用只引自己的、回应只贴
    /// 自己的，不再查互关）。两个失效入口只留空壳，供 BearyFriends /
    /// BearyNativeCommon 的关系变化清理调用（那两处随社交删除一并清掉后，
    /// 本空壳再删）；引用互关缓存与回应互关缓存已整段删掉。
    static func invalidateQuoteMutualAccess(forAuthorId authorId: Int? = nil) {
        _ = authorId
    }

    static func invalidateEmoteMutualAccess(forAuthorId authorId: Int? = nil) {
        _ = authorId
    }

    // MARK: - 引用 lite 卡（首页异步 / 个人主页同步，各保各的；视图共享）

    /// 引用卡统一落点（首页模式）。服务端 attachQuotes 直传 gone/locked（Quote 模型已解码，
    /// F3 收尾）；判定走 BearyQuoteGate 共享判定表（详情／时间线同一份顺序），
    /// isPublic 入参调用方已折算为公开态：
    /// iCity viewer 实时判定：作者本人（quoteIsMine 或 quoteAuthorId == 当前用户）或被引篇当前有效公开
    /// 才显全文，否则 showGone 占位（占位不带日期与缩略图，见 BearyQuoteCardView.showGone）。
    /// - gone：gone 态 → “引用的日记已删除”（点按无动作）；
    /// - locked / 未公开：→ 引用规则简化占位文案（见 BearyQuoteGate.placeholderText；
    ///   曾公开“该日记已设为私密”＋提醒句，从未公开“该日记未公开”），点按无动作；
    /// - 正文空：未公开→未公开占位，其余→已删占位；
    /// - 正文非空但 viewer 非作者且未公开：占位（绝不凭“正文非空”推断作者身份，fail-closed）。
    /// 缩略图门控：仅被引公开或 viewer 为作者时出。
    func presentQuoteCard(authorName: String, authorAvatar: String?, content: String, images: [String], dims: [String: [Int]]?, createdAt: Int?, isPublic: Bool?, gone: Bool?, locked: Bool?, quoteId: String?, hostId: String?, quoteAuthorId: Int?, quoteIsMine: Bool?, hostIsPublic: Bool, quotePublishedAt: Int? = nil, authorHandle: String? = nil, quoteVisibility: String? = nil, quoteTimeZone: TimeZone? = nil) {
        // 同篇退后台重新上锁后，不让旧回包重新挂上引用原文和照片。
        guard !isLockFoamActive else { return }
        // 112：落卡即不再等待，回包补刷不再重复命中本卡。
        quoteAwaitingId = nil
        // A2：本卡的视图外展开键（宿主 + 引用）；终态占位分支凭它忘掉展开态。
        let expandKey = BearyQuoteExpandState.key(hostId: hostId, quoteId: quoteId)
        quoteTapId = quoteId
        quoteTapGoneOrLocked = false
        quoteTapLoadFailed = false
        let effectivelyPublic = isPublic == true
        let viewerId = SessionManager.shared.currentUser?.id
        let viewerIsAuthor = quoteIsMine == true || (quoteAuthorId != nil && viewerId != nil && quoteAuthorId == viewerId)
        // 日记上锁（2026-12-11）：被引日记在本机已上锁时不露引用正文——引用
        // 内容是发布时嵌进宿主篇的快照，锁后仍会残留；以本机锁态为准。
        // 占位卡在首页不导航（quoteViewTapped 的 quoteTapGoneOrLocked 守卫）。
        if let quoteIdValue = quoteId {
            let localPrivacy = BearyQuoteLocalResolver.localPrivacy(quoteId: quoteIdValue)
            if localPrivacy == .locked || localPrivacy == .hidden || localPrivacy == .pending {
                quoteTapGoneOrLocked = true
                BearyQuoteExpandState.forget(key: expandKey)
                BearyDiaryCardCell.discardReadableQuoteCache(id: quoteIdValue)
                quoteView.showGone(message: NSLocalizedString(localPrivacy == .locked
                    ? "diary.locked.quote_placeholder" : "common.operation_unavailable", comment: ""),
                    iconName: "icon_lock", localLockTappable: localPrivacy == .locked && gone != true)
                quoteView.isHidden = false
                return
            }
        }
        // 引用判定走 BearyQuoteGate 共享判定表（详情／时间线同一份顺序）。
        // .full 时落到下方 configure；其余态上面落卡并 return。
        switch BearyQuoteGate.quoteVisibility(gone: gone, locked: locked, content: content, isEffectivelyPublic: effectivelyPublic, viewerIsAuthor: viewerIsAuthor, visibility: quoteVisibility) {
        case .deleted:
            quoteTapGoneOrLocked = true
            // A2：已删除为终态占位，忘掉该键的展开态。
            BearyQuoteExpandState.forget(key: expandKey)
            quoteView.showGone(message: BearyRepeatedCopy.quotedEntryDeleted, iconName: "icon_quote", sourceDeleted: true)
            quoteView.isHidden = false
            return
        case .lockedPlaceholder(let locked):
            quoteTapGoneOrLocked = true
            // A2：锁定／未公开占位为终态，忘掉该键的展开态。
            BearyQuoteExpandState.forget(key: expandKey)
            let placeholder = BearyQuoteGate.placeholderTextForQuote(publishedAt: quotePublishedAt, locked: locked, visibility: quoteVisibility)
            quoteView.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail)
            quoteView.isHidden = false
            return
        case .full:
            break
        }
        quoteView.configure(
            authorName: authorName,
            authorAvatar: authorAvatar,
            content: content,
            images: images,
            dims: dims,
            createdAt: createdAt,
            allowThumbs: effectivelyPublic || viewerIsAuthor,
            authorHandle: authorHandle,
            sourceTappable: true,
            quoteId: quoteId,
            hostId: hostId,
            sourceTimeZone: quoteTimeZone
        )
        quoteView.isHidden = false
    }

    /// F2：引用卡点按分流。首页模式：gone/locked 不动作；加载失败点按重试；
    /// 其余一律传引用 id，容器先 fetchEntry 校验可见性再放行（私密时显占位，不凭渲染时快照放行）。
    /// 个人主页模式：正常与 gone 卡都透传 onQuoteTap，控制器弹提示或打开目标。
    func quoteViewTapped() {
        guard !BearyBatchSelectController.isAnyActive else { return }
        if quoteView.isLocalLockPlaceholder {
            guard let chrome = SceneDelegate.chrome, let host = currentEntry,
                  let quoteId = host.quote?.id ?? host.quoteId else { return }
            let binding = lockBlurView.bindingGeneration
            chrome.openVerifiedLockedQuote(id: quoteId) { [weak self] in
                guard let self else { return false }
                return self.window != nil && !self.isLockFoamActive && !BearyBatchSelectController.isAnyActive
                    && self.cellEntryId == host.id && self.lockBlurView.bindingGeneration == binding
                    && (self.currentEntry?.quote?.id ?? self.currentEntry?.quoteId) == quoteId
                    && self.quoteView.isLocalLockPlaceholder
            }
            return
        }
        if cardMode == .profile {
            onQuoteTap?()
            return
        }
        if quoteTapGoneOrLocked { return }
        if quoteTapLoadFailed {
            retryQuoteFetch()
            return
        }
        guard let quoteIdValue = quoteTapId, !quoteIdValue.isEmpty else { return }
        onQuoteSelected?(quoteIdValue)
    }

    func retryQuoteFetch() {
        guard let entryValue = currentEntry, let quoteIdValue = entryValue.quoteId, !quoteIdValue.isEmpty else { return }
        let oldSize = quoteView.bounds.size
        BearyDiaryCardCell.quoteFailedIds.remove(quoteIdValue)
        configureQuoteFeed(for: entryValue)
        guard cellEntryId == entryValue.id, currentEntry?.quoteId == quoteIdValue,
              !isLockFoamActive else { return }
        updateDiaryStackSpacing()
        scheduleQuoteRemeasure(from: oldSize)
    }

    /// 112：加载中占位——纯文字，不是骨架屏。复用引用卡现成的 gone 行
    /// （图标仍是原引用图标 icon_quote，不新加图标语义），点按无动作
    /// （quoteTapId 为空，quoteViewTapped 本就 return；gone 标志位保持 false，
    /// 不与真正的 gone/locked 态混淆）。
    func showQuoteLoadingPlaceholder(quoteId: String) {
        quoteAwaitingId = quoteId
        quoteTapId = nil
        quoteTapGoneOrLocked = false
        quoteTapLoadFailed = false
        quoteView.showGone(message: NSLocalizedString("diary_card.quote_loading", comment: ""))
        quoteView.isHidden = false
    }

    /// 112：回包到达时补刷同表内仍在等该 quoteId 的可见卡（第二张同引用卡）。
    /// 只命中 quoteAwaitingId == quoteId 的卡：其 configureQuoteFeed 走
    /// quoteCache / quoteFailedIds 分支落卡或失败态，不重复发请求；
    /// 已落卡的卡不重配。宿主卡由回包分支自己落卡，此处跳过 self。
    /// 找不到 UITableView（卡未挂表）时不做事——离屏卡下次 configure 命中缓存。
    func refreshWaitingQuoteCells(quoteId: String) {
        var tableView: UITableView?
        var view = superview
        while let current = view {
            if let table = current as? UITableView { tableView = table; break }
            view = current.superview
        }
        guard let table = tableView else { return }
        for case let waiter as BearyDiaryCardCell in table.visibleCells {
            guard waiter !== self, waiter.cardMode == .feed,
                  !waiter.isLockFoamActive,
                  waiter.quoteAwaitingId == quoteId,
                  let waiterEntry = waiter.currentEntry else { continue }
            let oldSize = waiter.quoteView.bounds.size
            waiter.configureQuoteFeed(for: waiterEntry)
            waiter.updateDiaryStackSpacing()
            waiter.quoteDidResolve(from: oldSize, source: quoteId)
        }
    }

    /// 引用卡高度变化后通知表格重算行高（审计第十轮第 4 项）：行高归
    /// 表格所有。用户点展开（animated）时 begin/end 与 layoutIfNeeded
    /// 收进同一次 motion.normal事务，正文随卡高逐行露出；
    /// 展开钮显隐翻转传 false、减动效时只无动画落终高。旧 A6 先无动画
    /// 结算最终高再 transform/opacity，高度先跳、动效与展开分轨，已撤。
    /// 找不到表（卡未挂表）时不做事。
    func notifyQuoteExpanded(animated: Bool) {
        var tableView: UITableView?
        var view = superview
        while let current = view {
            if let table = current as? UITableView { tableView = table; break }
            view = current.superview
        }
        guard let tableView = tableView else { return }
        if !animated, currentEntry?.isFaceLocked == true {
            BearyLockRowUpdate.remeasure(tableView, cell: self)
            return
        }
        if animated, BearyMotion.animated(true) {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                tableView.beginUpdates()
                tableView.endUpdates()
                tableView.layoutIfNeeded()
            })
        } else {
            UIView.performWithoutAnimation {
                tableView.beginUpdates()
                tableView.endUpdates()
                tableView.layoutIfNeeded()
            }
        }
    }

    private func scheduleQuoteRemeasure(from oldSize: CGSize) {
        guard let entry = currentEntry, let host = entry.id,
              let source = entry.quote?.id ?? entry.quoteId else { return }
        let binding = lockBlurView.bindingGeneration
        let locked = entry.isFaceLocked
        quoteView.scheduleQuoteResize(from: oldSize) { [weak self] in
            guard let self, let current = self.currentEntry else { return false }
            return self.cellEntryId == host && current.id == host
                && (current.quote?.id ?? current.quoteId) == source
                && self.lockBlurView.bindingGeneration == binding
                && current.isFaceLocked == locked && !self.isLockFoamActive
        }
    }

    private func quoteDidResolve(from oldSize: CGSize, source: String, allowResize: Bool = true) {
        if currentEntry?.isFaceLocked != true, let reload = onNeedsRowReload {
            reload()
        } else if allowResize, (currentEntry?.quote?.id ?? currentEntry?.quoteId) == source {
            scheduleQuoteRemeasure(from: oldSize)
        }
    }

    // Both diary-card modes use the same metadata-only admission before
    // embedded or previous cache content can reach the quote renderer.
    private func admitQuoteRender(entry: Entry, profile: Bool) -> Bool {
        guard let quoteId = entry.quote?.id ?? entry.quoteId, !quoteId.isEmpty else { return true }
        if entry.quote?.gone == true {
            quoteAwaitingId = nil
            quoteTapId = quoteId
            quoteTapGoneOrLocked = true
            BearyQuoteExpandState.forget(key: BearyQuoteExpandState.key(hostId: entry.id, quoteId: quoteId))
            quoteView.showGone(message: BearyRepeatedCopy.quotedEntryDeleted, iconName: "icon_quote", sourceDeleted: true)
            quoteView.isHidden = false
            return false
        }
        let privacy = BearyQuoteLocalResolver.localPrivacy(quoteId: quoteId)
        if privacy == .pending {
            showQuoteLoadingPlaceholder(quoteId: quoteId)
            let hostId = entry.id
            let renderIdentity = quoteView.quoteRenderIdentity
            let binding = lockBlurView.bindingGeneration
            let bucket = BearyDiaryCardCell.currentQuoteBucket()
            let generation = BearyDiaryCardCell.quoteFetchGeneration
            BearyQuoteLocalResolver.resolvePrivacy(quoteId: quoteId) { [weak self] state in
                guard let self, state != .pending, !self.isLockFoamActive,
                      self.quoteView.quoteRenderIdentity == renderIdentity,
                      self.cellEntryId == hostId, self.lockBlurView.bindingGeneration == binding,
                      (self.currentEntry?.quote?.id ?? self.currentEntry?.quoteId) == quoteId,
                      generation == BearyDiaryCardCell.quoteFetchGeneration,
                      bucket == BearyDiaryCardCell.currentQuoteBucket(),
                      let current = self.currentEntry else { return }
                let oldSize = self.quoteView.bounds.size
                if state == .retired {
                    self.quoteAwaitingId = nil
                    self.quoteTapId = quoteId
                    self.quoteTapGoneOrLocked = true
                    self.quoteView.showGone(message: NSLocalizedString("common.operation_unavailable", comment: ""))
                    self.quoteView.isHidden = false
                } else if profile { self.configureQuoteProfile(entry: current) }
                else { self.configureQuoteFeed(for: current) }
                self.updateDiaryStackSpacing()
                self.quoteDidResolve(from: oldSize, source: quoteId)
            }
            return false
        }
        if privacy == .locked || privacy == .hidden {
            quoteAwaitingId = nil
            quoteTapId = quoteId
            quoteTapGoneOrLocked = true
            BearyQuoteExpandState.forget(key: BearyQuoteExpandState.key(hostId: entry.id, quoteId: quoteId))
            BearyDiaryCardCell.discardReadableQuoteCache(id: quoteId)
            quoteView.showGone(message: NSLocalizedString(privacy == .locked
                ? "diary.locked.quote_placeholder" : "common.operation_unavailable", comment: ""),
                iconName: "icon_lock", localLockTappable: privacy == .locked && entry.quote?.gone != true)
            quoteView.isHidden = false
            return false
        }
        return true
    }

    private func observeQuoteRetirement(quoteId: String, hostId: String?, request: UUID) {
        let renderIdentity = quoteView.quoteRenderIdentity
        let binding = lockBlurView.bindingGeneration
        let bucket = BearyDiaryCardCell.currentQuoteBucket()
        let generation = BearyDiaryCardCell.quoteFetchGeneration
        BearyQuoteLocalResolver.observeLegacyRetirement(quoteId: quoteId, request: request) { [weak self] outcome in
            guard let self, !self.isLockFoamActive, self.cellEntryId == hostId,
                  self.quoteView.quoteRenderIdentity == renderIdentity,
                  self.lockBlurView.bindingGeneration == binding,
                  self.quoteAwaitingId == quoteId,
                  (self.currentEntry?.quote?.id ?? self.currentEntry?.quoteId) == quoteId,
                  BearyDiaryCardCell.currentQuoteBucket() == bucket,
                  BearyDiaryCardCell.quoteFetchGeneration == generation,
                  let current = self.currentEntry else { return }
            let oldSize = self.quoteView.bounds.size
            let privacy = BearyQuoteLocalResolver.localPrivacy(quoteId: quoteId)
            // Only an established terminal state can re-enter normal configure:
            // do not automatically re-fetch an absent/retired cache and never
            // grant a new authority from the completed request.
            let mayRender: Bool
            switch outcome {
            case .cached:
                mayRender = (privacy == .ordinary || privacy == .unobserved)
                    && BearyDiaryCardCell.cachedQuote(for: quoteId) != nil
            case .locked: mayRender = privacy == .locked
            case .retryableFailure:
                mayRender = privacy == .unobserved && BearyDiaryCardCell.quoteFailedIds.contains(quoteId)
            case .retired: mayRender = false
            }
            if mayRender && BearyQuoteLocalResolver.legacyRequestID(quoteId: quoteId) == nil {
                if case .retryableFailure = outcome {
                    // A failed request is a terminal retry affordance, never a
                    // reason to fall back to a prior readable body.
                    self.quoteAwaitingId = nil
                    self.quoteTapId = quoteId
                    self.quoteTapGoneOrLocked = false
                    self.quoteTapLoadFailed = true
                    self.quoteView.showLoadFailed(message: NSLocalizedString("diary_card.quote_load_failed_retry", comment: ""))
                    self.quoteView.isHidden = false
                } else {
                    self.configureQuoteFeed(for: current)
                }
            } else {
                self.quoteAwaitingId = nil
                self.quoteTapId = quoteId
                self.quoteTapGoneOrLocked = true
                self.quoteTapLoadFailed = false
                self.quoteView.showGone(message: NSLocalizedString("common.operation_unavailable", comment: ""))
                self.quoteView.isHidden = false
            }
            self.updateDiaryStackSpacing()
            self.quoteDidResolve(from: oldSize, source: quoteId)
        }
    }

    func configureQuoteFeed(for entry: Entry) {
        quoteView.clear()
        quoteView.isHidden = true
        quoteTapId = nil
        quoteTapGoneOrLocked = false
        quoteTapLoadFailed = false
        quoteAwaitingId = nil
        guard !isLockFoamActive, admitQuoteRender(entry: entry, profile: false) else { return }
        if let quoteValue = entry.quote {
            presentQuoteCard(
                authorName: displayAuthorName(quoteValue.authorName ?? entry.authorName),
                authorAvatar: quoteValue.authorAvatar ?? entry.authorAvatar,
                content: quoteValue.content ?? "",
                images: quoteValue.images ?? [],
                dims: quoteValue.imgDims,
                createdAt: quoteValue.createdAt,
                // 审计 2026-11-02 第十节：直传引用体同样走公开态，
                // 绝不凭正文非空反推公开；仅好友档由 presentQuoteCard 内互关通道复核。
                isPublic: quoteValue.isEffectivelyPublic,
                gone: quoteValue.gone,
                locked: quoteValue.locked,
                quoteId: quoteValue.id,
                hostId: entry.id,
                quoteAuthorId: quoteValue.authorId,
                quoteIsMine: quoteValue.isMine,
                hostIsPublic: entry.isPublic == true,
                quotePublishedAt: quoteValue.publishedAt,
                authorHandle: quoteValue.authorHandle,
                quoteVisibility: quoteValue.visibility,
                quoteTimeZone: quoteValue.diaryTimeZone
            )
            return
        }
        guard let quoteIdValue = entry.quoteId, !quoteIdValue.isEmpty else { return }
        if let cachedEntry = BearyDiaryCardCell.cachedQuote(for: quoteIdValue) {
            presentQuoteCard(
                authorName: displayAuthorName(cachedEntry.authorName),
                authorAvatar: cachedEntry.authorAvatar,
                content: cachedEntry.content ?? "",
                images: cachedEntry.images ?? [],
                dims: cachedEntry.imgDims,
                createdAt: cachedEntry.createdAt,
                // 审计 2026-11-02 第十节：缓存命中同样走 viewer 实时判定——
                // 作者本人或当前有效公开才显全文，绝不以“有正文即公开”反推；
                // 仅好友档由 presentQuoteCard 内互关通道复核。
                // 审计-广场：公开态只认服务端 isPublic，
                // 正文非空只证明服务端给了内容（仅好友篇也会给好友看正文），绝不反推公开。
                isPublic: cachedEntry.isPublic == true,
                gone: nil,
                locked: nil,
                quoteId: quoteIdValue,
                hostId: entry.id,
                quoteAuthorId: cachedEntry.authorId,
                quoteIsMine: cachedEntry.isMine,
                hostIsPublic: entry.isPublic == true,
                quotePublishedAt: cachedEntry.publishedAt,
                authorHandle: cachedEntry.authorHandle,
                quoteVisibility: cachedEntry.visibility,
                quoteTimeZone: cachedEntry.diaryTimeZone
            )
            return
        }
        // F3：拉取失败只记加载失败态，不再记“已删除”；卡片可点重试。
        if BearyDiaryCardCell.quoteFailedIds.contains(quoteIdValue) {
            quoteTapId = quoteIdValue
            quoteTapLoadFailed = true
            quoteView.showLoadFailed(message: NSLocalizedString("diary_card.quote_load_failed_retry", comment: ""))
            quoteView.isHidden = false
            return
        }
        // 112：同 quoteId 已在途时不再重复发请求，但不再直接 return 藏卡——
        // 给等待卡一个“加载中”文字占位，回包到达时由发起卡补刷（见下）。
        if BearyDiaryCardCell.quoteLoadingIds.contains(quoteIdValue),
           let request = BearyQuoteLocalResolver.legacyRequestID(quoteId: quoteIdValue) {
            showQuoteLoadingPlaceholder(quoteId: quoteIdValue)
            observeQuoteRetirement(quoteId: quoteIdValue, hostId: entry.id, request: request)
            return
        }
        BearyDiaryCardCell.quoteLoadingIds.insert(quoteIdValue)
        let sourceRequest = BearyQuoteLocalResolver.beginLegacyRequest(quoteId: quoteIdValue)
        showQuoteLoadingPlaceholder(quoteId: quoteIdValue)
        observeQuoteRetirement(quoteId: quoteIdValue, hostId: entry.id, request: sourceRequest)

        // 审计第 5 项残留：发起时捕获请求桶 + 代次；刷新清空/换桶后到达的
        // 旧回包在写缓存前即丢弃，不得写入当前（新号）桶。
        let requestBucket = BearyDiaryCardCell.currentQuoteBucket()
        let requestGeneration = BearyDiaryCardCell.quoteFetchGeneration
        // 本地先行（批2 C）：先后台查本地桶，命中（非暗格/上锁）
        // 直接呈现不拉服务器；未命中才服务器后台补，失败占位重试。
        // 查本地走三处共用的 BearyQuoteLocalResolver（2026-12-21）。
        func finish(_ outcome: BearyQuoteLocalResolver.LegacyOutcome) {
            // Only this request may retire the shared loading bit. Observers
            // own their own bound views; the initiating cell may be gone.
            guard BearyQuoteLocalResolver.isLegacyRequestCurrent(quoteId: quoteIdValue, request: sourceRequest) else { return }
            if requestBucket == BearyDiaryCardCell.currentQuoteBucket(),
               requestGeneration == BearyDiaryCardCell.quoteFetchGeneration {
                BearyDiaryCardCell.quoteLoadingIds.remove(quoteIdValue)
            }
            BearyQuoteLocalResolver.finishLegacyRequest(quoteId: quoteIdValue, request: sourceRequest, outcome: outcome)
        }
        func admitted() -> Bool {
            requestBucket == BearyDiaryCardCell.currentQuoteBucket()
                && requestGeneration == BearyDiaryCardCell.quoteFetchGeneration
                && BearyQuoteLocalResolver.legacyRequestAuthorityIsCurrent(quoteId: quoteIdValue, request: sourceRequest)
        }
        BearyQuoteLocalResolver.resolve(quoteId: quoteIdValue) { localResult in
            DispatchQueue.main.async {
                guard admitted() else { finish(.retired); return }
                switch localResult {
                case .locked:
                    BearyDiaryCardCell.discardReadableQuoteCache(id: quoteIdValue)
                    finish(.locked)
                case .hidden:
                    BearyDiaryCardCell.discardReadableQuoteCache(id: quoteIdValue)
                    finish(.retired)
                case .found(let local):
                    guard BearyQuoteLocalResolver.localPrivacy(quoteId: quoteIdValue) == .ordinary,
                          BearyDiaryCardCell.storeQuote(local, for: quoteIdValue, requestBucket: requestBucket, generation: requestGeneration) else {
                        finish(.retired); return
                    }
                    BearyDiaryCardCell.quoteFailedIds.remove(quoteIdValue)
                    finish(.cached)
                case .missing:
                    guard let owner = BearyQuoteLocalResolver.legacyNetworkOwner(host: entry, quoteId: quoteIdValue, request: sourceRequest),
                          let token = SessionManager.shared.confirmedLegacyQuoteToken(accountId: owner.accountId, epoch: owner.authEpoch),
                          admitted() else {
                        finish(.retired); return
                    }
                    // The existing isolated token request path binds the exact
                    // confirmed old credential, never the current shared cookie
                    // after an account switch; no automatic network retry.
                    BearyAPI.shared.fetchLegacyQuote(id: quoteIdValue, token: token) { result in
                        DispatchQueue.main.async {
                            guard admitted(),
                                  BearyQuoteLocalResolver.legacyNetworkOwner(host: entry, quoteId: quoteIdValue, request: sourceRequest) == owner,
                                  SessionManager.shared.confirmedLegacyQuoteToken(accountId: owner.accountId, epoch: owner.authEpoch) == token else {
                                finish(.retired); return
                            }
                            switch result {
                            case .success(let fetchedEntry):
                                guard fetchedEntry.id == quoteIdValue,
                                      BearyDiaryCardCell.storeQuote(fetchedEntry, for: quoteIdValue, requestBucket: requestBucket, generation: requestGeneration) else {
                                    finish(.retired); return
                                }
                                finish(.cached)
                            case .failure:
                                BearyDiaryCardCell.quoteFailedIds.insert(quoteIdValue)
                                finish(.retryableFailure)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 引用卡（个人主页模式，同步）：按返回形状推断
    /// （首页行同口径）：正文空 + 未公开 = 锁定；正文空 + 其他 = 已删除；正文非空 = 正常卡。
    /// 锁定占位走引用规则简化文案（见 BearyQuoteGate.placeholderText；locked 体按
    /// published_at 区分曾公开/从未公开）。缩略图门控与网页 quoteThumbsHtml 同口径：
    /// 公开或本人日记才出图。
    /// 正常卡不带“投递中”pill（个人主页原口径）；gone 卡点按透传控制器（allowGoneTap）。
    func configureQuoteProfile(entry: Entry) {
        quoteView.clear()
        quoteView.isHidden = true
        guard !isLockFoamActive, admitQuoteRender(entry: entry, profile: true) else { return }
        // A2：个人主页模式与首页共用同一份视图外展开键（宿主 + 引用）。
        let profileExpandKey = BearyQuoteExpandState.key(hostId: entry.id, quoteId: entry.quote?.id ?? entry.quoteId)
        guard let quoteValue = entry.quote else {
            if let quoteId = entry.quoteId, !quoteId.isEmpty {
                // 纯本地后引用只存 id（2026-12-21）：先按 id 查本地回填，
                // 查到走正常卡，查不到／暗格上锁才落已删除终态占位。
                if let cached = BearyQuoteLocalResolver.cachedEntry(for: quoteId),
                   let filled = Quote(localEntry: cached) {
                    var copy = entry
                    copy.quote = filled
                    configureQuoteProfile(entry: copy)
                    return
                }
                quoteView.showGone(message: NSLocalizedString("diary_card.quote_loading", comment: ""))
                quoteView.isHidden = false
                let hostId = entry.id
                let binding = lockBlurView.bindingGeneration
                let generation = BearyDiaryCardCell.quoteFetchGeneration
                let bucket = BearyDiaryCardCell.currentQuoteBucket()
                BearyQuoteLocalResolver.resolve(quoteId: quoteId) { [weak self] result in
                    guard let self = self, !self.isLockFoamActive, self.cellEntryId == hostId,
                          self.lockBlurView.bindingGeneration == binding,
                          self.currentEntry?.quoteId == quoteId,
                          generation == BearyDiaryCardCell.quoteFetchGeneration,
                          bucket == BearyDiaryCardCell.currentQuoteBucket() else { return }
                    let oldSize = self.quoteView.bounds.size
                    if case .found(let local) = result, let filled = Quote(localEntry: local) {
                        var copy = entry
                        copy.quote = filled
                        self.configureQuoteProfile(entry: copy)
                    } else if case .locked = result {
                        BearyQuoteExpandState.forget(key: profileExpandKey)
                        self.quoteView.showGone(message: NSLocalizedString("diary.locked.quote_placeholder", comment: ""),
                            iconName: "icon_lock", localLockTappable: true)
                        self.quoteView.isHidden = false
                    } else {
                        // A2：无引用体为终态占位，忘掉该键的展开态。
                        BearyQuoteExpandState.forget(key: profileExpandKey)
                        let missing: Bool
                        if case .missing = result { missing = true } else { missing = false }
                        self.quoteView.showGone(message: missing ? BearyRepeatedCopy.quotedEntryDeleted
                            : NSLocalizedString("common.operation_unavailable", comment: ""),
                            iconName: "icon_quote", sourceDeleted: missing)
                        self.quoteView.isHidden = false
                    }
                    self.updateDiaryStackSpacing()
                    self.quoteDidResolve(from: oldSize, source: quoteId,
                        allowResize: generation == BearyDiaryCardCell.quoteFetchGeneration
                            && bucket == BearyDiaryCardCell.currentQuoteBucket())
                }
            } else {
                quoteView.isHidden = true
            }
            return
        }
        if let quoteId = entry.quote?.id ?? entry.quoteId {
            let localPrivacy = BearyQuoteLocalResolver.localPrivacy(quoteId: quoteId)
            if localPrivacy == .locked || localPrivacy == .hidden || localPrivacy == .pending {
                BearyQuoteExpandState.forget(key: profileExpandKey)
                BearyDiaryCardCell.discardReadableQuoteCache(id: quoteId)
                quoteView.showGone(message: NSLocalizedString(localPrivacy == .locked
                    ? "diary.locked.quote_placeholder" : "common.operation_unavailable", comment: ""),
                    iconName: "icon_lock", localLockTappable: localPrivacy == .locked && quoteValue.gone != true)
                quoteView.isHidden = false
                return
            }
        }
        let quoteContent = quoteValue.content ?? ""
        if quoteContent.isEmpty {
            // 审计 2026-11-02 第十节：个人主页模式同样走有效态（过期即非公开）。
            // A2：正文空的占位为终态，忘掉该键的展开态。
            BearyQuoteExpandState.forget(key: profileExpandKey)
            if quoteValue.isEffectivelyPublic == false {
                let placeholder = BearyQuoteGate.placeholderTextForQuote(publishedAt: quoteValue.publishedAt, locked: quoteValue.locked == true, visibility: quoteValue.visibility)
                quoteView.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail)
            } else {
                quoteView.showGone(message: BearyRepeatedCopy.quotedEntryDeleted, iconName: "icon_quote", sourceDeleted: true)
            }
            quoteView.isHidden = false
            return
        }
        // iCity viewer 判定（个人主页模式同款）：作者本人或当前有效公开才全文，否则占位。
        // （维持现行占位 fail-closed，不放宽。）
        let viewerId = SessionManager.shared.currentUser?.id
        let viewerIsAuthor = quoteValue.isMine == true || (quoteValue.authorId != nil && viewerId != nil && quoteValue.authorId == viewerId)
        guard viewerIsAuthor || quoteValue.isEffectivelyPublic else {
            // A2：此占位为终态，忘掉该键的展开态。
            BearyQuoteExpandState.forget(key: profileExpandKey)
            let placeholder = BearyQuoteGate.placeholderTextForQuote(publishedAt: quoteValue.publishedAt, locked: false, visibility: quoteValue.visibility)
            quoteView.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail)
            quoteView.isHidden = false
            return
        }
        quoteView.configure(
            authorName: displayAuthorName(quoteValue.authorName),
            authorAvatar: quoteValue.authorAvatar,
            content: quoteContent,
            images: quoteValue.images ?? [],
            dims: quoteValue.imgDims,
            createdAt: quoteValue.createdAt,
            allowThumbs: quoteValue.isEffectivelyPublic || viewerIsAuthor,
            authorHandle: quoteValue.authorHandle,
            sourceTappable: true,
            quoteId: quoteValue.id,
            hostId: entry.id,
            sourceTimeZone: quoteValue.diaryTimeZone
        )
        quoteView.isHidden = false
    }
}
