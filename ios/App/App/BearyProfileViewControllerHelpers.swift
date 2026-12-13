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
    static func isProfileDiaryDisplayable(entry: Entry, isOwnProfile: Bool, isMutualFriend: Bool = false) -> Bool {
        if entry.isArchived { return false }
        if entry.isFaceLocked { return false }
        if entry.placeholder == true { return false }
        if isOwnProfile == false, entry.isPublic != true { return false }
        let textValue = (entry.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let titleValue = (entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasImages = (entry.images ?? []).contains(where: { !$0.isEmpty })
        let hasQuote = (entry.quoteId ?? "").isEmpty == false
        return !textValue.isEmpty || !titleValue.isEmpty || hasImages || hasQuote
    }

    /// 展示用日记：过滤后按创建时间倒序（createdAt 缺失按 0 计、排最后；
    /// 同毫秒保持服务端原顺序）。赞过/收藏 tab 不走这里，顺序一字不动。
    /// 置顶优先（2026-11-03 单槽位口径）：置顶篇（至多 1 篇）排最前、其余仍按
    /// createdAt 倒序——服务端已按置顶优先排，本处只防本地 createdAt 排序冲掉
    /// 置顶顺序，不做二次全量重排；置顶篇的 pinned 位由列表接口下发。
    static func sortedDisplayableDiaryEntries(from entries: [Entry], isOwnProfile: Bool, isMutualFriend: Bool = false) -> [Entry] {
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
    static func profilePhotoItems(from entries: [Entry], isOwnProfile: Bool, isMutualFriend: Bool = false) -> [BearyProfilePhotoItem] {
        var items: [BearyProfilePhotoItem] = []
        for entryValue in sortedDisplayableDiaryEntries(from: entries, isOwnProfile: isOwnProfile, isMutualFriend: isMutualFriend) {
            if !isOwnProfile, entryValue.isPublic != true { continue }
            for imageKey in entryValue.images ?? [] {
                if imageKey.isEmpty == false {
                    items.append(BearyProfilePhotoItem(entry: entryValue, imageKey: imageKey))
                }
            }
        }
        return items
    }

    /// 批 C 回页钩子：容器切页只改 isHidden、不触发 appearance 回调时，
    /// 容器在 showPage 切回 .me/.user 处显式调用——补 #220 的 tab 往返缺口：
    /// 切走时若封面正处下拉拉伸态，回页时强制回自然态，不留拉伸残影。
    func pageDidReturn() {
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

    /// 开发者模式变化：日期 / 假日记改动走整页重拉（模块按新假日重算）；
    /// 那年今日 / 过去的自己预览只重渲染模块；字号只重渲染模块（字号在 configure 时重算）。
    @objc func handleDevModeChanged(_ note: Notification) {
        let kind = (note.userInfo?["kind"] as? String) ?? ""
        switch kind {
        case "account", "date", "fakeEntries":
            reloadProfile()
        case "preview":
            renderThisDay(visible: modulesCorpus)
            renderPastSelf(visible: pastSelfVisibleEntries())
        case "font":
            renderModules()
            renderThisDay(visible: modulesCorpus)
            renderPastSelf(visible: pastSelfVisibleEntries())
        default:
            break
        }
    }

    /// 收尾跨页同步：详情/时间线/回收站改动后刷新本页（模块语料，与初次加载同路径）。
    func reloadProfile() {
        loadStatsSnapshot()
        scheduleModulesRefresh()
        loadIdentityProfile()
    }

    /// 身份顶栏拉取（2026-12-10 加回）：viewer 有值才拉本人资料；
    /// 同 id 已拉到不再重复发；切账号／失败时 identityProfile 为 nil，
    /// 身份块隐藏、模块组顶格（不留空行、不留占位）。
    func loadIdentityProfile() {
        guard let viewerId = viewerUserIdValue, viewerId > 0 else { return }
        if identityLoadedUserId == viewerId, identityProfile != nil {
            renderIdentity()
            return
        }
        guard !identityLoadInFlight else { return }
        identityLoadInFlight = true
        identityGeneration += 1
        let generation = identityGeneration
        BearyAPI.shared.fetchUserProfile(userIdValue: viewerId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, generation == self.identityGeneration else { return }
                self.identityLoadInFlight = false
                switch result {
                case .success(let profile):
                    self.identityLoadedUserId = viewerId
                    self.identityProfile = profile.isDeletedAccount ? nil : profile
                case .failure:
                    self.identityProfile = nil
                }
                self.renderIdentity()
            }
        }
    }

    /// 身份顶栏渲染：有资料填头像／名字／@handle／签名／加入日期，
    /// 无签名／无加入日期时对应行塌掉；无资料整块隐藏并重算模块层。
    func renderIdentity() {
        guard let profile = identityProfile, !profile.isDeletedAccount else {
            identityHeaderView.isHidden = true
            return
        }
        identityHeaderView.isHidden = false
        identityAvatarView.configure(
            displayName: profile.displayName ?? "",
            // 头像本地化：本人头像读本地哈希，未迁移才回落服务端路径。
            avatarURL: BearyAvatarLocal.ownAvatarURL(serverPath: profile.avatarUrl, accountId: profile.profileIdValue),
            ownerID: profile.profileIdValue
        )
        let fallbackName = NSLocalizedString("emote.posters.fallback_display_name", comment: "")
        var displayName = fallbackName
        if let name = profile.displayName, !name.isEmpty {
            displayName = name
        }
        identityNameLabel.text = displayName
        if let handle = profile.handle, !handle.isEmpty {
            identityHandleLabel.text = String(
                format: NSLocalizedString("user.handle_format", comment: ""),
                handle
            )
            identityHandleLabel.isHidden = false
        } else {
            identityHandleLabel.isHidden = true
        }
        if let signature = profile.signature, !signature.isEmpty {
            identitySignatureLabel.text = signature
            identitySignatureLabel.isHidden = false
        } else {
            identitySignatureLabel.isHidden = true
        }
        if let createdAt = profile.createdAt {
            let joinedDate = Date(millisecondsSince1970: createdAt)
            let joinedText = BearyLocalizedDate.yearMonthDayString(
                from: joinedDate,
                timeZone: BearyLocalizedDate.gmt8
            )
            identityJoinedLabel.text = String(
                format: NSLocalizedString("profile.joined_on", comment: ""),
                joinedText
            )
            identityJoinedLabel.isHidden = false
        } else {
            identityJoinedLabel.isHidden = true
        }
        refreshFooter()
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
