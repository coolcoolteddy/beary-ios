import UIKit

// O-2 拆分：静态展示层 helpers＋生命周期非 override helpers（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {


    // MARK: - 批 C：展示层（日记截断 3 篇 + 照片区；模型 diary/saved 一字不动）

    /// 单篇是否计入“最新 3 篇 / 照片区”：排除私密占位、纯心情未写字项
    /// （无正文、无标题、无图、无引用）；他人页只计公开篇（服务端已过滤，
    /// 这里再守一道，isPublic 缺失按非公开算）。
    /// 服务端 scope 口径仍需抓包核对，App 侧不依赖服务端单点过滤。
    /// 暗格篇一律排除（2026-12-09 暗格）：照片墙与最新 3 篇不得再露暗格篇。
    /// 上锁篇一律排除（2026-12-11 日记上锁）：同上两处不得露锁住的内容。
    nonisolated static func isProfileDiaryDisplayable(entry: Entry, isOwnProfile: Bool, isMutualFriend: Bool = false) -> Bool {
        if !entry.isContentVisible { return false }
        if entry.isPlaceholder { return false }
        if entry.isSample { return false }
        if isOwnProfile == false, entry.isPublic != true { return false }
        let textValue = (entry.content ?? "").trimmed
        let titleValue = (entry.title ?? "").trimmed
        let hasImages = (entry.images ?? []).contains(where: { !$0.isEmpty })
        let hasQuote = (entry.quoteId ?? "").isEmpty == false
        return !textValue.isEmpty || !titleValue.isEmpty || hasImages || hasQuote
    }

    /// 展示用日记：过滤后按创建时间倒序（createdAt 缺失按 0 计、排最后；
    /// 同毫秒保持服务端原顺序）。赞过/收藏 tab 不走这里，顺序一字不动。
    /// 置顶优先（2026-11-03 单槽位口径）：置顶篇（至多 1 篇）排最前、其余仍按
    /// createdAt 倒序——服务端已按置顶优先排，本处只防本地 createdAt 排序冲掉
    /// 置顶顺序，不做二次全量重排；置顶篇的 pinned 位由列表接口下发。
    nonisolated static func sortedDisplayableDiaryEntries(from entries: [Entry], isOwnProfile: Bool, isMutualFriend: Bool = false) -> [Entry] {
        let filtered = entries.filter { isProfileDiaryDisplayable(entry: $0, isOwnProfile: isOwnProfile, isMutualFriend: isMutualFriend) }
        return filtered.enumerated().sorted(by: { left, right in
            if left.element.isPinned != right.element.isPinned { return left.element.isPinned }
            let leftMs = left.element.createdAt ?? 0
            let rightMs = right.element.createdAt ?? 0
            if leftMs != rightMs { return leftMs > rightMs }
            return left.offset < right.offset
        }).map { $0.element }
    }

    /// 照片项：按所属日记时间倒序，同日记多图按原顺序；无图日记跳过。
    /// 他人相册按公开态过滤；本人相册按作者权限处理，不过滤。
    /// 日记筛选（isProfileDiaryDisplayable）一字不动。
    nonisolated static func profilePhotoItems(from entries: [Entry], proof: BearyProfilePhotoProof?,
                                  isOwnProfile: Bool, isMutualFriend: Bool = false) -> [BearyProfilePhotoItem] {
        guard let proof else { return [] }
        let visible = sortedDisplayableDiaryEntries(from: entries.compactMap(proof.entry),
                                                    isOwnProfile: isOwnProfile, isMutualFriend: isMutualFriend)
        return BearyProfilePhotoItem.items(in: visible, checking: entries)
    }

    /// 批 C 回页钩子：容器切页只改 isHidden、不触发 appearance 回调时，
    /// 容器在 showPage 切回 .me/.user 处显式调用——补 #220 的 tab 往返缺口：
    /// 切走时若封面正处下拉拉伸态，回页时强制回自然态，不留拉伸残影。
    func retireSproutVisit() {
        sprout.withdraw()
        reviewDayTimer?.invalidate()
        reviewDayTimer = nil
        reviewWeekRequest &+= 1
    }

    func pageDidReturn() {
        yearReviewPageActive = true
        if sprout.button.isHidden { refreshReviewWeek() }
        startPeopleRecognitionIfNeeded()
        refreshYearEntranceForCurrentDate()
        // 左滑返回收尾兜底：完成分支在切页后复位 transform；若快速反向切回
        // 时复位尚未跑到，进页即复位（此时淡入刚起、视图仍不可见，不闪）。
        if view.transform != .identity {
            view.transform = .identity
        }
        // 回页恢复卡片 GIF 播放（容器切页不触发 appearance 回调，走本钩子）。
        setCardGIFOverlaysVisible(true)
    }


    /// 审计四轮增量 07：切 tab 离页钩子，与 pageDidReturn 对称——容器在
    /// 0.26s 交叉淡入完成回调（或减动效直接显隐分支）里调。离页停卡片 GIF 播放。
    func pageDidLeave() {
        yearReviewPageActive = false
        retireSproutVisit()
        resetPeopleRecognitionVisit()
        cancelYearReviewBoundary()
        setCardGIFOverlaysVisible(false)
    }

    /// 那年今日/随机一篇卡片 GIF 可见开关（pageDidReturn/Leave 共用）。
    func setCardGIFOverlaysVisible(_ visible: Bool) {
        thisDayTitleGIFOverlay.setVisible(visible)
        thisDayBodyGIFOverlay.setVisible(visible)
        randomTitleGIFOverlay.setVisible(visible)
        randomBodyGIFOverlay.setVisible(visible)
        if visible {
            thisDayTitleGIFOverlay.update()
            thisDayBodyGIFOverlay.update()
            randomTitleGIFOverlay.update()
            randomBodyGIFOverlay.update()
        }
    }

    /// 顶栏透度批（容器调用，见 SceneDelegate.applyHeaderTopInsets）：本页
    /// 为纯模块滚动页，无吸顶头，顶距恒 0——保留签名只为容器调用点不动。
    func applyHeaderTopInset(visible: Bool) {
        // no-op
    }

    func updateColumnLayout() {
        let desktop = isDesktopColumn
        // 模块层列宽（iPad 600 居中、窄屏全宽；2026-12-10 页眉已撤）。
        moduleLeadingConstraint.isActive = !desktop
        moduleTrailingConstraint.isActive = !desktop
        moduleCenterXConstraint.isActive = desktop
        moduleWidthConstraint.isActive = desktop
    }


    /// 旧头部强制布局入口：头部已撤，现仅重算模块层（照片墙／地图行宽度跟随列宽）。
    /// 保留签名：renderModules／applyStatsSnapshot 等既有调用点不动。
    func layoutHeaderForced(widthValue: CGFloat) {
        refreshFooter()
    }


    // MARK: - 模块刷新与重载

    /// 自动重试一次的门：离线不追试（重试必败）；用户不存在（404）与已取消
    /// 也不追试；其余失败（5xx／超时／解码等）可追试一次。重试是静默的——
    /// 不新增任何加载态，只复用现有的骨架屏／下拉头／重试行加载态。
    func shouldAutoRetryLoad(error: APIError) -> Bool {
        if error.isOffline { return false }
        if case .notFound = error { return false }
        if case .cancelled = error { return false }
        return true
    }

    /// The former header is now part of the same footer layout. Keep one
    /// focus-preserving pass; an unprotected alias call would lay out twice.
    func refreshModulesLayoutPreservingInputFocus() {
        refreshFooterPreservingInputFocus()
    }

    /// 脚部容器内正在输入的文本框：递归找 firstResponder 的
    /// UITextView；没有则返回 nil。
    func firstResponderTextView(in view: UIView) -> UITextView? {
        if view.isFirstResponder, let textView = view as? UITextView {
            return textView
        }
        for subview in view.subviews {
            if let found = firstResponderTextView(in: subview) {
                return found
            }
        }
        return nil
    }

    /// 脚部重建会把模块容器摘到新容器（短暂离窗），正在输入的框会被迫
    /// resign：先记下焦点与选区，重建后恢复，键盘不断。
    func refreshFooterPreservingInputFocus() {
        let editingTextView = firstResponderTextView(in: modulesContainer)
        let editingSelection = editingTextView?.selectedRange
        refreshFooter()
        if let editingTextView = editingTextView,
           let selection = editingSelection,
           editingTextView.window != nil {
            editingTextView.becomeFirstResponder()
            let length = (editingTextView.text ?? "").utf16.count
            let location = min(selection.location, length)
            editingTextView.selectedRange = NSRange(location: location, length: min(selection.length, max(length - location, 0)))
        }
    }

    /// 开发者模式变化：日期 / 假日记改动走整页重拉（模块按新假日重算）；
    /// 那年今日预览只重渲染模块；字号只重渲染模块（字号在 configure 时重算）。
    @objc func handleDevModeChanged(_ note: Notification) {
        let kind = (note.userInfo?["kind"] as? String) ?? ""
        switch kind {
        case "account", "date", "fakeEntries":
            reloadProfile()
        case "preview":
            renderThisDay(visible: modulesCorpus)
        case "font":
            renderModules()
            renderThisDay(visible: modulesCorpus)
        default:
            break
        }
    }

    /// 收尾跨页同步：详情/时间线/回收站改动后刷新本页（模块语料，与初次加载同路径）。
    func reloadProfile() {
        loadStatsSnapshot()
        scheduleModulesRefresh()
    }

    /// 116 数据填入动效：文案／数字变化时只淡入该 label 本身（alpha 0→1、
    /// 0.26s，不动 transform、不动布局、不重建节点、不弹一下）；同值不赋值
    /// 不重播；减动效或未进窗口时直设终值。顶栏／sticky 名字为镜像同步，
    /// 不走本函数（sticky 名有自己的滚动淡入逻辑，重复动画会冲突）。

    /// 116 数据填入动效（容器版）：分区首次出现时只淡入容器本身（alpha，
    /// 不动 transform／布局）；已可见时不重播。回应墙已有自己的
    /// 入场动画，不走本函数。
    func fadeInViewIfAppearing(_ view: UIView, wasHidden: Bool) {
        guard wasHidden, !view.isHidden else { return }
        guard !UIAccessibility.isReduceMotionEnabled, view.window != nil else {
            view.alpha = 1
            return
        }
        view.alpha = 0
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            view.alpha = 1
        })
    }
}
