import UIKit

// O-2 拆分：update＋快照＋可见性刷新（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController {

    func update(with fetched: Entry, baseline: SupplementBaseline? = nil) {
        guard fetched.id == entry.id else { return }
        let old = entry
        if fetched.placeholder == true {
            // 本地有权威时占位回包不撤全文：服务端没有／看不到这篇
            // 不等于本地日记被删（本地独有／同步篇，2026-12-13）。
            if restoreLocalContentIfAvailable() { return }
            // 占位优先：只立占位旗，不整体覆盖模型（在途先行态不受占位回包冲掉；
            // 内容栈已整藏，占位期间模型其余字段不可见；后续内容回包再按合并恢复）。
            // B1：曾有内容在屏时，回包明确不可见即撤下全文并显过渡占位
            // “这篇日记现在看不到了”；已是占位时仍走 visibility 文案。
            if entry.placeholder != true {
                showBecameInvisible()
            } else {
                entry.placeholder = true
                showPlaceholder(visibility: fetched.visibility)
            }
            // 展示审计 G4-14：回包明确不可见，重试态一并清掉（toast 只留给弱网旧内容）。
            clearStaleRetryState()
            return
        }
        // 第 22 轮 C3：记住屏上可见块再合并——上方内容高度变化时，补齐后按锚点恢复位置。
        let readingAnchor = captureReadingAnchor()
        // 按字段合并：先取服务端全量，再把在途字段写回本地值。
        var merged = fetched
        // 及时性口径：代次未确认（有在途请求）时护乐观字段；在途请求全部
        // 落定（代次已确认）时，合并后的服务端值即新确认态。
        // B3：基线在补拉发出时记下（见 captureSupplementBaseline）；字段在
        // 补拉期间变化过（当前值 ≠ 发出时值）即视为已确认的新态，不取回包
        // 旧值——操作先成功、旧回包后到时，确认值不再被覆盖。
        let emotesChangedDuringFetch = baseline.map { $0.emotesSignature != BearyEmoteOrder.signature(old.emotes) } ?? false
        if isEmoteBusy || emotesChangedDuringFetch {
            merged.emotes = old.emotes
        }
        let visibilityChangedDuringFetch = baseline.map { $0.isPublic != old.isPublic || $0.visibility != old.visibility || $0.publishedAt != old.publishedAt } ?? false
        if visibilityChangedDuringFetch {
            merged.isPublic = old.isPublic
            merged.visibility = old.visibility
            merged.publishedAt = old.publishedAt
        }
        let wasAuthor = isAuthor
        entry = merged
        // 单桶口径：补拉整体替换可能把 isMine 冲回旧会话 false，
        // 作者判定须按本地桶重查；变了就刷 ⋯ 与评论区，不等
        // visibility 变化才刷（2026-12-22 评论／⋯ 消失同根）。
        localBucketAuthorCache.removeAll()
        if wasAuthor != isAuthor {
            refreshAuthorActions()
            updateCommentsSection()
        }
        // 补拉到的服务端回应即新确认态（在途时 sync 不生效，确认态不动）。
        emoteSubmitter.sync(baseline: entry.emotes ?? [])
        // 单篇快照：后台补齐的新鲜数据即写盘（占位/拉黑态不写，见 saveDetailSnapshot）。
        saveDetailSnapshot()
        // 内容页本身被占位过时（本路径不会发生：卡片数据恒为内容态），先恢复内容区。
        setContentVisible(true)
        placeholderStateView.isHidden = true
        // 审计 4/11：头部按元素判定。天气/气温单独成支——只变气温时不
        // 再因缺 temperatureC 的分支条件漏刷，也不再整段重走头部；
        // 正文里的心情独立刷新，避免重启天气动画。
        let timeChanged = old.createdAt != merged.createdAt
        let recipientChanged = old.mentionedName != merged.mentionedName
        let weatherChanged = old.weather != merged.weather || old.temperatureC != merged.temperatureC
        let headerMetaChanged = timeChanged || recipientChanged || old.mentionedUserId != merged.mentionedUserId
        if headerMetaChanged {
            renderHeaderMeta()
            // 116：头信息文案变化时只淡入真正变化的元素（天气图标为图片，
            // 到达即显，不在此淡入；气温是文字，变了才淡入）。
            // 日期行已删、顶栏小字 alpha 由滚动定，时间变化不淡入
            // （renderHeaderMeta 已按滚动位重算 alpha）。
            if recipientChanged { fadeLabel(recipientLabel) }
            if weatherChanged && !weatherTempLabel.isHidden { fadeLabel(weatherTempLabel) }
        } else if weatherChanged {
            renderWeatherTemp()
            if !weatherTempLabel.isHidden { fadeLabel(weatherTempLabel) }
        }
        if old.title != merged.title {
            let trimmedTitle = (merged.title ?? "").trimmed
            // 标题行距 pitch = 行高 ×1.36（正文同款口径，2026-12-10 Li 定）；段落须自带换行模式，否则默认换行会盖掉 label 的按字换行。
            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.lineSpacing = BearyDynamicType.cardTitleFont().lineHeight * 0.24
            titleParagraph.lineBreakMode = .byCharWrapping
            titleLabel.attributedText = trimmedTitle.isEmpty ? nil : BearyText.inlineAttributedText(from: trimmedTitle, font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, paragraphStyle: titleParagraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: merged.images)
            titleLabel.isHidden = trimmedTitle.isEmpty
            if !trimmedTitle.isEmpty { fadeLabel(titleLabel) }
        }
        let bodyChanged = !BearyAnnotationInputs.sameText(old.content, merged.content)
        let gifMappingChanged = old.images != merged.images && merged.content?.contains("[gif:") == true
        if bodyChanged && !headerMetaChanged { renderReadingMood() }
        if bodyChanged || gifMappingChanged {
            // 必须走 detailBodyAttributedText（内联记号转图），
            // 不能退回纯文本，否则记号原串会直接露出来。
            // Re-resolve placement in both body and footer. An annotation
            // with a lost anchor must move to the footer, not disappear.
            renderComments()
            // 116：后台补齐文案变化时只淡入文案元素。
            if bodyChanged, !bodyLabel.isHidden { fadeView(bodyLabel) }
        }
        // 审计 8：图片条按 key、尺寸、实况映射分别比对。只变尺寸或实况
        // 时不重走 renderImages（它会重下全部图片），只更新变化槽位的
        // 宽约束与实况覆盖层；key 变了（增删换图）才整条重建。
        let oldImageKeys = Array((old.images ?? []).filter { !$0.isEmpty }.prefix(9))
        let newImageKeys = Array((merged.images ?? []).filter { !$0.isEmpty }.prefix(9))
        let imageKeysChanged = oldImageKeys != newImageKeys
        let imageDimsChanged = (old.imgDims ?? [:]) != (merged.imgDims ?? [:])
        let liveMapChanged = (old.liveVideos ?? [:]) != (merged.liveVideos ?? [:])
        if imageKeysChanged || imageSlots.isEmpty {
            renderImages()
        } else if imageDimsChanged || liveMapChanged {
            for (slotIndex, imageKey) in newImageKeys.enumerated() {
                guard slotIndex < imageSlots.count, slotIndex < imageSlotWidthConstraints.count else { continue }
                if imageDimsChanged && !imageStripFullBleed {
                    // 撑满档槽宽恒为页宽，尺寸变化不纠宽（完整显示靠 fit）。
                    imageSlotWidthConstraints[slotIndex].constant = bearyStripWidth(forKey: imageKey, dims: merged.imgDims, height: BearyImageStrip.height)
                }
                if liveMapChanged {
                    setLiveOverlay(index: slotIndex, staticKey: imageKey, liveKey: merged.liveVideos?[imageKey])
                }
            }
        }
        // 批 E：位置字段或可见性变化时位置行重算（公开翻私密恢复精确，反之脱敏）。
        if old.locationName != merged.locationName || old.locationDistrict != merged.locationDistrict || old.locationLatitude != merged.locationLatitude || old.locationLongitude != merged.locationLongitude || old.isPublic != merged.isPublic {
            renderLocation()
        }
        let oldQuote = old.quote
        let newQuote = merged.quote
        // 引用卡更新判定：覆盖 renderQuote 实际使用的全部字段。只比 id/正文/
        // 删除/锁定/公开时会漏掉图片、作者信息与占位字段，导致后台补齐后
        // 旧卡仍停留在界面上。imgDims 目前服务端不下发（恒 nil），仍纳入
        // 判定，服务端透传后直接生效，不必再改条件。
        let quoteChanged = oldQuote?.id != newQuote?.id
            || oldQuote?.content != newQuote?.content
            || oldQuote?.gone != newQuote?.gone
            || oldQuote?.locked != newQuote?.locked
            || oldQuote?.isPublic != newQuote?.isPublic
            || (oldQuote?.images ?? []) != (newQuote?.images ?? [])
            || (oldQuote?.imgDims ?? [:]) != (newQuote?.imgDims ?? [:])
            || oldQuote?.authorName != newQuote?.authorName
            || oldQuote?.authorAvatar != newQuote?.authorAvatar
            || oldQuote?.authorHandle != newQuote?.authorHandle
            || oldQuote?.createdAt != newQuote?.createdAt
            || oldQuote?.visibility != newQuote?.visibility
            || oldQuote?.authorId != newQuote?.authorId
            || oldQuote?.isMine != newQuote?.isMine
            || oldQuote?.publishedAt != newQuote?.publishedAt
        if quoteChanged {
            renderQuote()
            // 116：引用卡内容变化时只淡入卡片本身。
            if !quoteView.isHidden { fadeView(quoteView) }
        }
        // 元组数组无 Equatable，逐项比对（nil 与空均视作无回应，渲染同态，不多刷）。
        // 在途字段已在合并时保留本地值，故此处比对天然跳过在途区，无需另设 busy 门控。
        let oldEmoteList = old.emotes ?? []
        let newEmoteList = merged.emotes ?? []
        let emotesChanged = oldEmoteList.count != newEmoteList.count || zip(oldEmoteList, newEmoteList).contains { $0.emote != $1.emote || $0.count != $1.count || $0.mine != $1.mine }
        if emotesChanged {
            renderEmotes()
        }
        // B3：可见性档位直接比对——私密与仅好友都可能是 isPublic == false，
        // 只比 isPublic 会漏掉私密↔仅好友的翻转，操作行/引用卡/小地球停在旧态。
        if old.isPublic != merged.isPublic || old.visibility != merged.visibility || old.publishedAt != merged.publishedAt {
            refreshVisibilityViews()
            refreshAuthorActions()
            // 有效公开态同时决定分享显隐与引用卡占位态，
            // 可见性变化时一并刷这两处，否则小地球文案已变、私密门控仍停在旧态。
            renderQuote()
        }
        // 标题／@ 行显隐变化时重算头行／正文栈间距与顶距（标题隐藏时其后间距置 0、
        // @ 行显隐改顶距 22/23），其余字段变化不影响间距。
        updateDiaryStackSpacing()
        // 第 22 轮 C3：布局落定后按锚点恢复阅读位置（只动 offset，不重播已有淡入）。
        restoreReadingAnchor(readingAnchor)
        // 展示审计 G4-14：补齐成功，重试态清掉（toast 自带消失）。
        clearStaleRetryState()
    }

    /// 单篇磁盘快照写盘：占位/拉黑态与无 id 的篇不写（快照只存看过的内容态），
    /// 桶用进页时钉住的 snapshotBucket，不按写盘时当前账号取桶。
    /// 确认态写盘：只在后台补齐的新鲜数据到达时调（见 update(with:)）。
    func saveDetailSnapshot() {
        BearyDetailCache.save(bucket: snapshotBucket, entry: entry)
    }

    /// 浏览记次：进页只刷新快照的上次浏览，确认时间与正文不动；
    /// 回看旧快照不再换成新的保存时间。
    /// 桶用进页时钉住的 snapshotBucket；进页后已切号时拒绝这次写入，
    /// 不把浏览记到切换后的账号桶里。
    func markDetailSnapshotViewed() {
        guard BearyDetailCache.bucket() == snapshotBucket else { return }
        BearyDetailCache.markViewed(bucket: snapshotBucket, entry: entry)
    }

    /// 2026-10-31：⋯ 钮图标恒为三点。
    /// 注意：旧详情的锁／地球双图标 + 盒装 pill 已随本批删除，私密态在视觉上
    /// 不再有锁图标可认——与首页卡片一致，属有意对齐（待真机验确认 Li 接受）。
    func refreshVisibilityViews() {
        // 2026-10-31：⋯ 钮图标恒为三点，不再按公开态换文案；
        // 2026-12-06 本地优先收窄：可见性切换（菜单“修改权限”）已删。
        moreButton.accessibilityLabel = NSLocalizedString("detail.more_actions", comment: "")
    }

    func refreshAuthorActions() {
        // 2026-10-31：⋯ 显隐——本人卡（编辑／快照／删除）显；
        // 2026-12-06 本地优先收窄：他人公开卡的举报／拉黑菜单已删，⋯ 只给本人显；
        // 占位态无菜单项，藏。
        // 2026-11-12：⋯ 已在顶栏，显隐只改 moreButton，作者行不再缩进。
        let showMore = isAuthor
        BearyMotion.setHidden(!showMore, on: moreButton)
    }
}
