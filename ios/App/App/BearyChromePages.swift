import UIKit

@MainActor final class WeekInkFlight: UIView {
    weak var peer: TimelineInkNumber?
    weak var origin: TimelineInkNumber?
    weak var rail: BearyReviewWeekRail?
    var slot = 0
    var hostSize = CGSize.zero
    var end = CGPoint.zero
    var finalTransform = CGAffineTransform.identity

    struct Carry {
        let label: TimelineInkNumber
        let rail: BearyReviewWeekRail
        let position: CGPoint
        let transform: CGAffineTransform
        let color: UIColor
    }
    var finalColor = UIColor.clear
    private var link: CADisplayLink?
    private var valid: (() -> Bool)?
    func carry() -> Carry? {
        guard valid?() == true, let origin, let rail, let frame = layer.presentation(),
              let color = frame.backgroundColor else { return nil }
        return Carry(label: origin, rail: rail, position: frame.position,
                     transform: frame.affineTransform(), color: UIColor(cgColor: color))
    }
    @objc private func checkFlight() {
        if valid?() != true { finish() }
    }
    @objc private func revokeInk(_ notification: Notification) { finish() }

    func finish() {
        NotificationCenter.default.removeObserver(self)
        link?.invalidate()
        link = nil
        valid = nil
        if peer?.flight === self { peer?.flight = nil }
        if origin?.flight === self { origin?.flight = nil }
        if rail?.flight === self { rail?.flight = nil }
        removeFromSuperview()
    }

    private static func todayKey() -> String? {
        BearyBeijingDay.dayKey(for: Date(), calendar: BearyBeijingDay.deviceCalendar)
    }

    static func paper(in host: UIView, today: TimelineInkNumber?, card: BearyCalendarCardView?,
                      forward: Bool) -> WeekInkFlight? {
        guard let today, let card, let (day, digit) = card.sharedWeekDay,
              day.key == todayKey(), day.isToday, today.text == String(day.day),
              digit.text == today.text, host.window != nil,
              !UIAccessibility.isReduceMotionEnabled, !UIAccessibility.isVoiceOverRunning else { return nil }
        func center(_ v: UIView) -> CGPoint {
            v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: host)
        }
        let a = center(today), b = center(digit)
        guard host.bounds.contains(a), host.bounds.contains(b),
              today.window === host.window, digit.window === host.window,
              let h = today.fittedInkHeight(in: today.bounds),
              let k = digit.fittedInkHeight(in: digit.bounds) else { return nil }
        let flight = WeekInkFlight(frame: today.bounds)
        flight.isUserInteractionEnabled = false
        flight.accessibilityElementsHidden = true
        flight.backgroundColor = BearyColors.orange
        flight.layer.cornerRadius = min(today.bounds.height, today.bounds.width) / 2
        flight.finalColor = BearyColors.orange
        let ink = TimelineInkNumber(frame: flight.bounds)
        ink.text = today.text
        ink.textColor = BearyColors.ink
        ink.font = today.font
        ink.textAlignment = .center
        flight.addSubview(ink)
        let scale = CGAffineTransform(scaleX: k / h, y: k / h)
        flight.center = forward ? a : b
        flight.end = forward ? b : a
        flight.transform = forward ? .identity : scale
        flight.finalTransform = forward ? scale : .identity
        flight.origin = today
        flight.peer = digit
        host.addSubview(flight)
        today.flight = flight
        digit.flight = flight
        let size = host.bounds.size
        flight.valid = { [weak host, weak today, weak card, weak digit, weak flight] in
            guard let host, let today, let digit, let flight,
                  let (current, label) = card?.sharedWeekDay,
                  host.window != nil, size == host.bounds.size,
                  today.flight === flight, digit.flight === flight, current == day,
                  current.key == WeekInkFlight.todayKey(), label === digit,
                  UIApplication.shared.applicationState == .active,
                  !UIAccessibility.isReduceMotionEnabled else { return false }
            return today.convert(CGPoint(x: today.bounds.midX, y: today.bounds.midY), to: host) == a &&
                digit.convert(CGPoint(x: digit.bounds.midX, y: digit.bounds.midY), to: host) == b
        }
        let link = CADisplayLink(target: flight, selector: #selector(WeekInkFlight.checkFlight))
        flight.link = link
        link.add(to: .main, forMode: .common)
        return flight
    }

    static func start(in host: UIView, card: BearyCalendarCardView?, profile: BearyProfileViewController?,
                      forward: Bool, carry: Carry?, today: TimelineInkNumber? = nil) -> WeekInkFlight? {
        let parts = BearyBeijingDay.deviceCalendar.dateComponents([.year, .month, .day], from: Date())
        let endpoint: (BearyCalendarDay, TimelineInkNumber)?
        if let today, let year = parts.year, let month = parts.month, let day = parts.day {
            guard today.window === host.window else { return nil }
            endpoint = (BearyCalendarDay(year: year, month: month, day: day, isOffMonth: false,
                isFuture: false, isToday: true, isSelected: false, published: 0, unpublished: 0,
                dataLoaded: false, dataFailed: false), today)
        } else { endpoint = card?.sharedWeekDay }
        guard !UIAccessibility.isReduceMotionEnabled, !host.traitCollection.preferredContentSizeCategory.isAccessibilityCategory,
              let (day, label) = endpoint, let profile,
              let week = profile.reviewWeek, host.window != nil,
              let clear = BearyLocalClearDurableState.captureLocalMutation(),
              let fence = BearyPeoplePublicationFence.shared.voiceClaim(),
              let rows = BearyEntrySyncStore.RowSnapshot.capture(),
              let source = profile.photoSource, let proof = profile.currentReviewExposure(),
              rows.publication == week.scope.publicationGeneration, rows.trash == week.scope.trashSequence,
              rows.tombstones == week.scope.tombstoneRevision, fence.owner == week.scope.ownerGeneration,
              fence == BearyPeoplePublicationFence.shared.voiceClaim(), rows.current(),
              BearyLocalClearDurableState.acceptsLocalMutation(clear) else { return nil }
        let rail = profile.reviewMoment.rail
        let rect = label.textRect(forBounds: label.bounds, limitedToNumberOfLines: label.numberOfLines)
        guard let (slot, point, height) = rail.landing(day, week: week),
              let id = week.days[slot].ids.first, week.resolve(id, in: proof) != nil,
              let sourceHeight = label.fittedInkHeight(in: rect), let color = label.textColor,
              label.text == String(day.day) else { return nil }
        let generation = week.generation
        let scope = week.scope
        func visible(_ v: UIView, _ p: CGPoint) -> Bool {
            var node: UIView? = v
            while let item = node {
                if item.isHidden || ((item.clipsToBounds || item === host || item === v)
                    && !item.bounds.contains(item.convert(p, from: host))) { return false }
                if item === host { return true }
                node = item.superview
            }
            return false
        }
        let a = label.convert(CGPoint(x: rect.midX, y: rect.midY), to: host)
        let b = rail.convert(point, to: host)
        guard visible(label, a), visible(rail, b) else { return nil }
        let flight = WeekInkFlight(frame: CGRect(origin: .zero, size: rect.size))
        flight.hostSize = host.bounds.size
        flight.isUserInteractionEnabled = false
        flight.accessibilityElementsHidden = true
        let ink = TimelineInkNumber(frame: flight.bounds)
        ink.text = label.text
        ink.textColor = .black
        ink.font = label.font
        flight.mask = ink
        let scale = height / sourceHeight
        let rotation = CGAffineTransform(rotationAngle: BearyReviewInk.angle[slot] * .pi / 180).scaledBy(x: scale, y: scale)
        flight.center = forward ? a : b
        flight.transform = forward ? .identity : rotation
        flight.backgroundColor = forward ? color : BearyColors.ink
        flight.finalColor = forward ? BearyColors.ink : color
        if let carry, carry.label === label, carry.rail === rail {
            flight.center = carry.position
            flight.transform = carry.transform
            flight.backgroundColor = carry.color
        }
        flight.end = forward ? b : a
        flight.finalTransform = forward ? rotation : .identity
        flight.slot = slot
        flight.origin = label
        flight.rail = rail
        host.addSubview(flight)
        label.flight = flight
        rail.flight = flight
        let traits = host.traitCollection
        let insets = host.safeAreaInsets
        let railBounds = rail.bounds
        let labelBounds = label.bounds
        // The week worker verified the archive. Recheck the full proof once above.
        // Only compare the fence snapshot here. bumpAuthEpoch retires it before
        // changing credentials, even for the same account. Never install a write.
        let request = profile.reviewWeekRequest
        let server = profile.serverPhotoSource
        let events = BearyProfilePhotoSource.invalidations + [
            .bearyPeopleExposureDidChange, UIApplication.willResignActiveNotification,
            UIAccessibility.reduceMotionStatusDidChangeNotification,
            UIContentSizeCategory.didChangeNotification
        ]
        for event in events {
            NotificationCenter.default.addObserver(flight, selector: #selector(WeekInkFlight.revokeInk(_:)),
                                                   name: event, object: nil)
        }
        flight.valid = { [weak flight, weak profile, weak card, weak rail, weak label] in
            guard let flight, let profile, let rail, let label,
                  host.window != nil, flight.superview === host, label.flight === flight, rail.flight === flight,
                  !UIAccessibility.isReduceMotionEnabled, host.traitCollection == traits, host.safeAreaInsets == insets,
                  let current = profile.reviewWeek, current.generation == generation, current.scope == scope,
                  current.days.indices.contains(slot), current.days[slot].ids.first == id,
                  UIApplication.shared.applicationState == .active, profile.isOwnProfile,
                  profile.modulesCorpusComplete, !profile.modulesCorpusPartial, !profile.modulesLoadFailed,
                  profile.reviewPhotoRevision == generation, profile.reviewWeekRequest == request,
                  profile.photoSource === source, profile.serverPhotoSource === server,
                  (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == scope.accountId,
                  SessionManager.shared.currentSessionGeneration == scope.sessionGeneration,
                  BearyLocalClearDurableState.acceptsLocalMutation(clear), rows.current(),
                  BearyPeoplePublicationFence.shared.voiceClaim() == fence,
                  current.resolve(id, in: proof) != nil,
                  (today != nil ? day.key == WeekInkFlight.todayKey() && today === label :
                    card?.sharedWeekDay?.0 == day && card?.sharedWeekDay?.1 === label),
                  label.bounds == labelBounds, rail.bounds == railBounds,
                  label.convert(CGPoint(x: rect.midX, y: rect.midY), to: host) == a,
                  rail.convert(point, to: host) == b else { return false }
            return visible(label, a) && visible(rail, b)
        }
        guard flight.valid?() == true else { flight.finish(); return nil }
        let link = CADisplayLink(target: flight, selector: #selector(WeekInkFlight.checkFlight))
        flight.link = link
        link.add(to: .main, forMode: .common)
        return flight
    }
}


// O-2 拆分：原生页接线（自 SceneDelegate.swift 纯搬移，零行为变化）

extension BearyChromeViewController {

    // MARK: - 原生页接线（批一：原生栏行为、动画、无障碍标签一律不动；页切换只在原生页之间）


    /// 同 tab 重拍统一口径（时间线／我页共用，搜索页无刷新入口不走这里）：
    /// 1. 已在顶部 → 直接刷新（旧口径不动）；
    /// 2. 不在顶部、上一拍是同 tab 回顶且在 0.35s 内又点 → 第二下直接刷新，
    ///    不等回顶动画走完：先无动画贴顶（取消在途滚动动画），再调该页已有刷新入口，
    ///    回顶动画与刷新动画不打架；
    /// 3. 其余情况 → 只回顶，不刷新（旧口径不动）。
    /// 在途锁：刷新进行中（各页 isRefreshingForRetap）再点一律不重复触发、不回顶，
    /// 各页刷新入口自身的在途守卫是第二道（见各页 isRefreshingForRetap 注释）。
    func retapCurrentPage(
        _ page: ContainerPage,
        pageVC: UIViewController?,
        isAtTop: Bool,
        isRefreshing: Bool,
        scrollToTop: () -> Void,
        refresh: () -> Void
    ) {
        let now = Date()
        if isRefreshing {
            // 刷新进行中：不更新连点记录——窗口自然过期，刷新结束后的点按按新一拍算。
            return
        }
        if isAtTop {
            refresh()
            lastRetapPage = page
            lastRetapTime = now
            lastRetapDidScrollToTop = false
            return
        }
        let isDoubleTap = lastRetapPage == page && lastRetapDidScrollToTop
            && now.timeIntervalSince(lastRetapTime) <= 0.35
        if isDoubleTap {
            // 无动画贴顶：直接置 contentOffset 会取消在途的 animated 回顶，
            // 再刷新时自定义下拉头（84pt 进场）不再与回顶动画抢 offset。
            if let scrollView = pageScrollView(pageVC) {
                scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.contentInset.top), animated: false)
            }
            refresh()
            lastRetapPage = page
            lastRetapTime = now
            lastRetapDidScrollToTop = false
            return
        }
        scrollToTop()
        lastRetapPage = page
        lastRetapTime = now
        lastRetapDidScrollToTop = true
    }

    /// 审计四轮增量 07：离场页景深停表——只有个人主页（.me/.user，
    /// 同为 BearyProfileViewController）有景深封面与节日墙纸，其余页无操作。
    /// 必须在离场页 isHidden 之后调（淡入完成回调或直接显隐分支）：
    /// updateProfileCoverVisibility 按 isHidden 算可见性，淡入中调是 no-op；
    /// 切回由 pageDidReturn() 恢复。快速反向切回时离场页现为当前页，
    /// 调用方须先守 currentPage != previousPage，本函数不再二次判断。
    func stopCoverMotionForLeavingPage(_ page: ContainerPage?) {
        if page == .me {
            profileVC?.pageDidLeave()
        }
    }

    /// 原生页切换：各页均为常驻子 VC（hide/show 保留滚动位置）。
    /// 重拍当前 tab：时间线先回顶再刷新（与网页 topThen 同口径）。
    /// 截图测试专用导航（仅 BearyScreenshotSeed 在 -BearyScreenshotPage 启动参数下调用）。
    /// 生产代码不调它；各分支直接复用现有内部导航入口，不新增页面逻辑。
#if DEBUG
    func screenshotNavigate(to page: BearyScreenshotPage, entry: Entry? = nil, tag: String? = nil) {
        // 截图测试：启动 veil（Lottie 标语＋加载圈）盖住首帧，登录页的
        // waitFor 可能在 veil 仍在时命中，导致截到闪屏而非目标页；种子
        // 导航前直接清掉 veil（只在截图测试调本方法时生效，生产不动）。
        removeLaunchVeil()
        switch page {
        case .timeline:
            #if targetEnvironment(simulator)
            if BearyScreenshotSeed.isSeedEnabled && ProcessInfo.processInfo.arguments.contains("-BearyPileToday") {
                showPage(.today)
                return
            }
            #endif
            showPage(.timeline)
        case .login:
            // 未登录态：showPage(.timeline) 走登录门，1.2 秒后弹出欢迎页。
            showPage(.timeline)
        case .detail:
            if let entry = entry { gotoEntryImmediately(entry: entry, skipSupplement: true) }
        case .tag:
            if let tag = tag { presentTagPage(tag: tag) }
        case .profile:
            showPage(.me)
        case .search:
            showPage(.search)
        case .settings:
            presentSettings()
        case .plus:
            presentPlusPage()
        case .trash:
            presentTrash()
        case .composer:
            presentComposer()
        case .draftbox:
            presentDraftBoxFromChrome()
        case .editprofile:
            presentEditProfile()
        case .userprofile:
            presentUserProfile(userId: BearyScreenshotSeed.peerUserId)
        case .yearreview:
            // 年度回顾：种子篇当今年全量。真实入口走 presentPageSheet
            // 整页，本路径走 present 的 custom detent（读
            // preferredContentSize），不补高会回退到约 44% 容器高、
            // 截图只剩半页；补满容器高，detent 封顶 88% 落位。
            // 只影响截图测试，真实入口不动。
            let year = Calendar.current.component(.year, from: Date())
            let review = BearyYearReviewFancyViewController(year: year, allEntries: BearyScreenshotSeed.makeEntries(), isOwn: true)
            review.preferredContentSize = CGSize(width: view.bounds.width, height: view.bounds.height)
            BearySystemSheet.present(review, from: self)
        case .annualreport:
            // 年度报告：种子篇当今年全量，真实入口同款全屏 present。
            // 金句页几何断言在截图测试 test58（列宽塌窄一字一行防复发）。
            let year = Calendar.current.component(.year, from: Date())
            let report = BearyAnnualReportViewController(
                data: AnnualReportData(entries: BearyScreenshotSeed.makeEntries(), year: year),
                entries: BearyScreenshotSeed.makeEntries(),
                accountKey: "own:\(BearyScreenshotSeed.seedUserId)")
            report.modalPresentationStyle = .fullScreen
            present(report, animated: BearyMotion.animated(true), completion: nil)
        case .map:
            // 地图：presentFullscreenNav 已随本地版删除，改走截图子页同款
            // present（全屏＋EdgeDismiss）；本页无封面数据时空态。
            presentScreenshotSubpage(BearyDiaryMapViewController(
                initialEntries: BearyScreenshotSeed.makeEntries(),
                onOpenEntry: nil
            ))
        case .wishwall:
            // 许愿墙：截图测试 test27 经 launch 参数进；用户入口在设置帮助与反馈组（openWishWallPage）。
            presentWishWall()
        case .feedback:
            let feedbackVC = BearyFeedbackViewController()
            feedbackVC.modalPresentationStyle = .fullScreen
            feedbackVC.transitioningDelegate = fadeRiseTransitionDelegate
            present(feedbackVC, animated: BearyMotion.animated(true))
        case .plusbenefits:
            presentScreenshotSubpage(BearyPlusBenefitsViewController())
        case .snapshotlist:
            // 快照列表：详情页 ••• 菜单同款（sheet，入口 entry 用详情那篇）。
            BearySnapshotListViewController.show(
                from: self,
                entry: entry ?? BearyScreenshotSeed.makeDetailEntry(),
                onRestoreSnapshotToEditor: nil
            )
        case .profilephotos:
            let photoSeed = BearyScreenshotSeed.makeEntries()
            presentScreenshotSubpage(BearyProfilePhotosViewController(
                authorIdValue: BearyScreenshotSeed.seedUserId,
                isOwnProfileValue: true,
                source: .screenshot(photoSeed),
                initialEntries: photoSeed,
                diaryHasMoreValue: false,
                onOpenEntryValue: { _ in },
                isMutualFriendValue: false,
                isMutualFriendProvider: { false }
            ))
        case .people:
            let nav = UINavigationController(rootViewController: BearyPeopleListViewController())
            nav.modalPresentationStyle = .fullScreen
            present(nav, animated: BearyMotion.animated(true))
        case .tagpicker:
            BearyTagPicker.show(from: self, selected: [], onConfirm: { _ in })
        case .devmode:
            // 开发者模式页：dev banner 入口同款（全屏＋EdgeDismiss）。
            let devVC = BearyDeveloperModeViewController()
            devVC.modalPresentationStyle = .fullScreen
            let devDismiss = BearyEdgeDismissController()
            devDismiss.attach(to: devVC)
            devVC.transitioningDelegate = devDismiss
            self.developerModeEdgeDismiss = devDismiss
            present(devVC, animated: BearyMotion.animated(true))
        case .settingsDevices:
            presentScreenshotSubpage(BearyDevicesViewController(sessions: nil, failed: false, countText: nil))
        case .settingsSync:
            presentScreenshotSubpage(BearySyncSettingsViewController())
        case .settingsStorage:
            presentScreenshotSubpage(BearyStorageSettingsViewController())
        case .settingsDataUsage:
            // 数据用量页已并入存储空间页（设置整合），截图路由指向合并后的页。
            presentScreenshotSubpage(BearyStorageSettingsViewController())
        case .settingsPrivacy:
            presentScreenshotSubpage(BearyPrivacySettingsViewController())
        case .settingsSecurity:
            presentScreenshotSubpage(BearySecuritySettingsViewController())
        case .settingsNotif:
            presentScreenshotSubpage(BearyNotificationSettingsViewController())
        case .settingsEditor:
            BearySystemSheet.present(BearyEditorSettingsViewController(), from: self)
        case .settingsSyncDeleteData:
            // 同步页＋删除数据三选弹窗同框：先全屏呈现同步页，
            // 入场落定后走行点按同款入口弹三选（只弹不删，默认不选）。
            let syncVC = BearySyncSettingsViewController()
            presentScreenshotSubpage(syncVC)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak syncVC] in
                syncVC?.deleteDataRowTapped()
            }
        case .songpicker:
            BearyScreenshotSeed.seedRecentSongs()
            let picker = BearySongPickerViewController()
            BearySystemSheet.present(picker, from: self)
        case .plantonboarding:
            let plant = BearyPlantOnboardingViewController(host: self)
            present(plant, animated: false)
        case .christmas:
            // 圣诞活动币 0 态（2026-12-23 真机按钮不可见复现态）：
            // 预置已开 1 款、币 0、今日已给币，进页不再给币，
            // 主钮应为禁用态「今日没有币了」且可见，关闭玻璃圆可点。
            var state = BearyChristmasActivityLogic.State()
            state.opened = ["jinglereindeer"]
            state.coins = 0
            if let t = BearyChristmasActivityStore.todayBeijing() {
                state.grantedDays = [BearyBeijingDay.dayKey(year: t.year, month: t.month, day: t.day)]
            }
            BearyChristmasActivityStore.save(state)
            presentScreenshotSubpage(BearyChristmasActivityViewController())
        }
    }

    /// 截图测试专用：全屏 modal 子页（那年今日／Plus 权益／全量照片／
    /// 设置子页）统一用 EdgeDismiss present；生产代码不调它。
    func presentScreenshotSubpage(_ vc: UIViewController) {
        vc.modalPresentationStyle = .fullScreen
        let edgeDismiss = BearyEdgeDismissController()
        edgeDismiss.attach(to: vc)
        vc.transitioningDelegate = edgeDismiss
        screenshotEdgeDismissHolders.append(edgeDismiss)
        present(vc, animated: BearyMotion.animated(true))
    }
#endif

    /// P1-7：两栏编辑器内嵌中切页被拦的反馈——此前静默 return，
    /// 点底栏像没反应。拒绝震动＋编辑器轻抖（additive 叠在抽屉
    /// 位移上，同 syncSeamView.shake 口径；减动效只震不抖）。
    /// 不新造文案 key（xcstrings 不在本支范围）。
    private func rejectSplitComposerPageSwitch() {
        BearyHaptics.rejectionWarning()
        guard let composer = splitComposerVC,
              !UIAccessibility.isReduceMotionEnabled else { return }
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.values = [0.0, -6.0, 6.0, 0.0]
        anim.keyTimes = [0.0, 0.25, 0.75, 1.0]
        anim.duration = 0.4 // beary-lint: allow
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        anim.isAdditive = true
        composer.view.layer.add(anim, forKey: "splitComposerRejectShake")
    }

    func showPage(_ page: ContainerPage) {
        // 两栏编辑器内嵌中不切页（2026-12-18）：等同 modal 编辑器
        // 在场时底栏不可达，先关编辑器再切，防未保存内容被切页埋掉。
        // P1-7：拦截不再静默，给震动＋轻抖反馈（见上）。
        if splitComposerVC != nil && page != currentPage {
            rejectSplitComposerPageSwitch()
            return
        }
        // 本地免登（2026-12-07 Li 定）：时间线／我页不对未登录设门，直接进页；
        // 我页未登录不设墙：游客读本地 -1 桶语料（回顾模块照常）。
        if page == currentPage {
            // 再点当前 tab（Li 新口径，覆盖旧“回顶再刷新”无条件一起做）：
            // 不在顶部只回顶，已在顶部（offset 在顶部容差内）才触发该页已有刷新入口；
            // 同 tab 0.35s 内连点两下，第二下直接刷新（见 retapCurrentPage）。
            // 切别的 tab 仍走下方正常切换，不触发任何刷新、不重拉缓存。
            if page == .timeline {
                if let timeline = timelineVC {
                    // 账号隔离 9 号：刷新分支保留选中日与旧内容（与下拉刷新同口径），
                    // 不再先清空闪白；登录翻转等其他调用点仍走默认清表路径。
                    retapCurrentPage(.timeline, pageVC: timeline, isAtTop: timeline.isAtTop, isRefreshing: timeline.isRefreshingForRetap, scrollToTop: { timeline.scrollToTop() }, refresh: { timeline.reloadTimeline(keepSelectedDay: true) })
                }
            } else if page == .me {
                // F5：回顶走 scrollPageToTop，见该函数注释。
                retapCurrentPage(.me, pageVC: profileVC, isAtTop: isPageAtTop(profileVC), isRefreshing: profileVC?.isRefreshingForRetap ?? false, scrollToTop: { [weak self] in self?.scrollPageToTop(profileVC) }, refresh: { profileVC?.reloadProfile() })
            } else if page == .search {
                // F5：重拍搜索页回顶——搜索页无下拉刷新入口，不硬加刷新。
                scrollPageToTop(searchVC)
            } else if page == .memory {
                retapCurrentPage(.memory, pageVC: memoryVC, isAtTop: memoryVC?.isAtTop ?? false, isRefreshing: memoryVC?.isRefreshingForRetap ?? false, scrollToTop: { [weak self] in self?.memoryVC?.scrollToTop() }, refresh: { [weak self] in self?.memoryVC?.reloadMemory() })
            }
            return
        }
        // 切到别的 tab：连点记录作废——回原 tab 后是新一拍，不沿用上一拍的回顶窗口。
        lastRetapPage = nil
        lastRetapDidScrollToTop = false
        let previousPage = currentPage
        searchPull?.interrupt()
        if previousPage == .today { todayVC?.leave() }
        if previousPage != page { BearyDiaryLock.cancelPendingOpen() }
        // P1-7：切离时间线先藏右栏保活（不销毁），免得交叉淡入
        // 期间右栏详情还压在入场页上；回时间线在下方
        // updateDesktopLayout 后 restore。编辑器切页已在入口拦截，
        // 这里实际藏的是详情（编辑器为兜底）。
        if page != splitPaneOriginPage {
            parkSplitPane()
        }
        // 淡入复加（Li 拍板）：先记下离场页视图，暂不立即隐藏，下方与入场页做
        // 交叉淡入；减动效时仍走旧的即时显隐。M4 删的是整页滑动，2026-12-15
        // 预览④在此基础上加方向性轻位移（见下方 tabShift），不恢复整页滑。
        // 分栏下时间线是左栏常驻页：切到搜索/回顾（右栏）
        // 不隐藏、不淡出时间线；其余切页口径不变。
        let splitKeepsTimeline = BearyDesktop.isSplitLayout(view.bounds.width)
            && previousPage == .timeline
            && (page == .search || page == .me)
        let outgoingView: UIView?
        if splitKeepsTimeline {
            outgoingView = nil
        } else if let prev = currentPage {
            outgoingView = pageView(for: prev).view
        } else {
            outgoingView = nil
        }
        // 切离时间线页时清掉未播的错峰队列（见 Timeline.clearStaggerEntries）：
        // 分页追加后未显示的行若带着 stagger 条目切走，切回时 willDisplay 会补播
        // 滑入——行已是既有内容，不得重播。容器切页只改 isHidden，不触发子页
        // appearance 回调，故清队列只能落在这里。
        if previousPage == .timeline {
            timelineVC?.clearStaggerEntries()
        }
        // 切页生命周期 7 号（最小化）：容器只改 isHidden，子页 appearance 回调
        // 不触发；以下三项是核实确认丢失的，在唯一切页点显式转发（已有补偿
        // 的收键盘、清错峰队列、消息显式刷新不在此重复）。
        if previousPage == .timeline {
            timelineVC?.pageDidLeave()
        } else if previousPage == .search {
            searchVC?.pageDidLeave()
        }
        // 动画批 11 号离屏停播：切 tab 只改 isHidden，不触发 didEndDisplaying、
        // 不离窗，离页表情必须在这里显式停掉，否则切走的页在后台继续播。
        if previousPage == .timeline {
            timelineVC?.stopVisibleEmotes()
        }
        // 64 包反馈修：切 tab 离开旧页时统一收键盘——容器切页只改 isHidden，不触发
        // 子页 appearance 回调，搜索页 viewWillDisappear 里的收键盘走不到这里；
        // 非搜索页无第一响应者，本行是无害 no-op；返回/切 tab/其他入口离开全覆盖。
        // 注意：此处是 BearyChromeViewController，没有 window 属性，用 view.endEditing
        // 覆盖整棵子树（含搜索框），与 window?.endEditing 等效；裸 window 在此作用域编不过。
        view.endEditing(true)
        // 时间线抽屉是时间线页的导航，换页即收；未开时 no-op（duration 0、无动画）。
        timelineDrawerVC?.close(animated: false)
        currentPage = page
        let incomingView: UIView = pageView(for: page).view
        // 快速反向切回时入场页可能正淡出中（未隐藏、transform 在途），
        // 记下是否真隐藏：真隐藏才预置位移起点，在途的靠
        // beginFromCurrentState 从当前帧接续，不 snap。
        let incomingWasHidden = incomingView.isHidden
        incomingView.isHidden = false
        // 入场页接管时机不变：切换开始即恢复交互。快速反向切页时，入场页可能
        // 正是上一段交叉淡入的离场页（当时被禁用）；不等上一段动画完成回调，
        // 否则反向切回的当前页在 0.26s 内点按无反应。
        incomingView.isUserInteractionEnabled = true
        // 首次切入飞入修：懒建页首亮时帧仍为 .zero（addPageVC 只加约束未布局），
        // 下方 setHeaderVisible 的 0.26s layoutIfNeeded 动画会把整页从左上零帧动画到满帧；
        // 此处先非动画布局一次定帧，动画只剩顶栏高度变化。只布局不动数据/分页/错峰滑入。
        // 搜索打开卡修：帧已定（常驻页再开）时跳过全容器强制布局——
        // 它会把离场时间线卡片树一起过一遍，堵在淡入第一帧前；
        // 只有首亮零帧才需要定帧。
        if incomingView.frame.isEmpty {
            view.layoutIfNeeded()
        }
        // 切页入场顶距准备：只给入场页发一次顶距（首页显示态、他页收起态），在淡入
        // 开始前把布局定好；离场页保持原样直到淡出结束。100 包消息页 60pt 残态的根因
        // 是懒建初值曾按旧栏态取，现初值已是各自恒定态，不再需要切页广播。
        applyHeaderTopInsetForPage(page)
        if page == .today {
            timelineVC?.view.isHidden = true
            todayVC?.enter()
        }
        // 切页生命周期 7 号（最小化）：进时间线页时显式启动倒计时
        //（离页钩子在上方切离分支；其他页进页逻辑已有 showPage 各分支兜底）。
        if page == .timeline {
            timelineVC?.pageDidEnter()
            // 截图测试种子：导航进时间线页时补发快照——首载可能在种子文件
            // 落盘前读了空快照，导航时文件已落盘；只在启动参数下生效。
            timelineVC?.screenshotSeedRetrySnapshotIfNeeded()
        }
        // 记忆页进页重算聚合＋今天天气（缓存命中不发网络；聚合是后台读盘，
        // 切走又切回时数据保持新鲜）。
        if page == .memory {
            memoryVC?.pageDidEnter()
        }
        // A5 返页表情恢复（容器侧）：每页只留一个恢复入口，不双调。
        // 时间线只调上方已有的 pageDidEnter（其内含 resumeVisibleEmotes），
        // 这里不再另调一次（pageDidReturn 是封面复位，不是表情恢复，与恢复不重复）。
        if page == .me {
            // 批 C（#220 补口）：容器切页只改 isHidden，viewWillAppear 不触发，
            // 封面下拉拉伸态须在这里显式复位（页内 pageDidReturn）。
            profileVC?.pageDidReturn()
        } else if page == .search {
            // T3：切回搜索结果页——搜索词与结果行离页时原样保留，这里只恢复
            // 离页时记下的阅读位置（个人页 pageDidReturn 同口径）。
            searchVC?.pageDidReturn()
        }
        // 淡入＋轻位移（预览④，2026-12-15）：时间线↔回顾（底栏两段）交叉淡入
        // 的同时带 ±12pt 方向位移——去回顾（右段）内容向左移：入场页自右
        // +12 落位、离场页向左 -12 退出；回时间线反之。与分段器选中格移动
        // 方向一致，给方向感但不整页滑。只移页视图本身：顶栏、同步缝线、
        // 底栏、抽屉钮都是容器层兄弟视图，不在页视图内，不跟着移。
        // 搜索／记忆／他人页不在底栏两段内，无段序方向，保持纯淡入（shift 0，
        // 同时把上一段在途位移收回 identity）。RTL 下段序镜像，符号随之翻。
        // 减动效或首亮（无离场页，含首次启动／登录后首进）直接显隐、不位移。
        // Keep the paper still for the two week routes. Month and unknown
        // scopes retain the original signed travel and the same animator.
        let carry = weekFlight?.carry()
        weekFlight?.finish()
        let travel: CGFloat = timelineVC?.calendarMode == .week ? 0 : BearySpace.md
        let tabShift: CGFloat
        switch (previousPage, page) {
        case (.some(.timeline), .me): tabShift = travel
        case (.some(.me), .timeline): tabShift = -travel
        default: tabShift = 0
        }
        let shift = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -tabShift : tabShift
        if UIAccessibility.isReduceMotionEnabled || outgoingView == nil || page == .search || previousPage == .search {
            outgoingView?.isHidden = true
            outgoingView?.alpha = 1
            outgoingView?.transform = .identity
            incomingView.alpha = 1
            incomingView.transform = .identity
            // 审计四轮增量 07：减动效/首亮无淡入，离场页已直接隐藏——
            // 在此停景深封面与节日墙纸（淡入完成回调里同款调用）。
            stopCoverMotionForLeavingPage(previousPage)
        } else if let outgoing = outgoingView, outgoing !== incomingView {
            // 离搜索不交叉淡出（148 真机反馈）：搜索页在目标页上淡出
            // 0.25s 会闪过一层淡淡的搜索内容残影（返回钮与左滑返回
            // 完成同路）；搜索页立即隐藏，只淡入目标页。
            if previousPage == .search {
                outgoing.isHidden = true
                outgoing.alpha = 1
                outgoing.transform = .identity
                stopCoverMotionForLeavingPage(previousPage)
            }
            // alpha／位移起点只给真隐藏的入场页预置；在途反向切回的页
            // 保持当前呈现帧（动画外改 alpha／transform 会 snap），
            // 动画块内回 alpha 1／identity 即沿返回方向继续移动。
            if incomingWasHidden {
                incomingView.alpha = 0
                incomingView.transform = CGAffineTransform(translationX: shift, y: 0)
            }
            // 离场页交互：切换开始即禁用。动画仍带 .allowUserInteraction（入场页
            // 0.25s 内即可点按，时长与交叉淡入本身不动）；离场页在淡出过程中
            // 仍可见、未 isHidden，此前点按会落到旧页，本行起不再落到旧页。
            outgoing.isUserInteractionEnabled = false
            // 切回顾窗口打标：语料在交叉淡入窗口内到齐时模块卡只落
            // 终值，错峰不与横移淡入叠播（见 playModulesEntranceIfNeeded）。
            if page == .me {
                BearyMotion.markPageSwitch()
            }
            let flight: WeekInkFlight?
            switch (previousPage, page) {
            case (.some(.today), .timeline), (.some(.timeline), .today):
                flight = WeekInkFlight.paper(in: view, today: todayVC?.sharedDate,
                    card: timelineVC?.calendarCard, forward: page == .timeline)
            case (.some(.today), .me), (.some(.me), .today):
                flight = todayVC.flatMap { today in
                    WeekInkFlight.start(in: view, card: nil, profile: profileVC,
                        forward: page == .me, carry: carry, today: today.sharedDate)
                }
            case (.some(.timeline), .me), (.some(.me), .timeline):
                flight = travel == 0 ? WeekInkFlight.start(in: view, card: timelineVC?.calendarCard,
                    profile: profileVC, forward: page == .me, carry: carry) : nil
            default: flight = nil
            }
            weekFlight = flight
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: {
                if let flight {
                    flight.center = flight.end
                    flight.transform = flight.finalTransform
                    flight.backgroundColor = flight.finalColor
                }
                incomingView.alpha = 1
                incomingView.transform = .identity
                if previousPage != .search {
                    outgoing.alpha = 0
                    outgoing.transform = CGAffineTransform(translationX: -shift, y: 0)
                }
            }) { finished in
                flight?.finish()
                // 快速连续切页时：离场页若已被重新亮起（即当前页），不隐藏、不复位；
                // 入场页若已不是当前页，不强制拉回 alpha=1（由它自己的离场动画收尾）。
                if self.currentPage != previousPage {
                    outgoing.isHidden = true
                    outgoing.alpha = 1
                    // 位移终态复位：隐藏页不留 ±12 残移，下次入场由
                    // incomingWasHidden 分支重新预置起点。
                    outgoing.transform = .identity
                    // 审计四轮增量 07：淡入结束、离场页已隐藏才停景深封面与
                    // 节日墙纸——淡入中途冻结会让淡出的封面定住；切回由
                    // pageDidReturn() 恢复。快速反向切回时本分支不进，
                    // 离场页现为当前页，不停。
                    self.stopCoverMotionForLeavingPage(previousPage)
                    // 交互不复位：已隐藏的页收不到点按；它下次作为入场页时，
                    // 上方切换开始处统一恢复交互。刻意不在此复位——否则三连切
                    //（A→B→A→B）时旧动画完成回调会把新一段离场动画中的 A 提前
                    // 重新启用，淡出窗口内点按又落到旧页。
                } else {
                    // 离场页被快速反向切回、现为当前页：恢复交互，否则当前页
                    // 在动画结束后仍保持禁用（上方入场恢复已先行，属双保险）。
                    outgoing.isUserInteractionEnabled = true
                }
                // 只在本段播完时复位入场页；被打断时新动画已接管，
                // 动画外复位会 snap 呈现帧。
                if finished, self.currentPage == page {
                    incomingView.alpha = 1
                    incomingView.transform = .identity
                }
            }
        }
        // 2026-10-26 切 tab 滑动重播排查：M4 的整页滑动仍不恢复；2026-12-15
        // 预览④只加 ±12pt 轻位移（见上方 tabShift），除交叉淡入、该轻位移与
        // 顶栏高度结构动画外，页本身不重播其他入场动效、滚动位置不重置
        // （transform 不动 contentOffset）。
        updateTabSelection()
        updateDesktopLayout()
        // P1-7：回时间线恢复保活的右栏（分栏亮回／已变窄升
        // modal）；非时间线页本函数自守卫不动作。须在
        // updateDesktopLayout 定版 splitActive 之后调。
        restoreSplitPaneOnTimelineReturn()
        // 64 包反馈修：52 批“他页恒收起无动画”决定作废——切页时顶栏收起/展开一并走
        // setHeaderVisible 的高度动效（减动效时内部直达）；页的淡入＋轻位移
        // 见上方段（不含 M4 的整页滑动）。顶栏／底栏显隐动画与页位移同为
        // normal 档、并行不叠加：栏本身不移，抽屉钮淡入在 updateTabSelection。
        // 分栏时顶栏归左栏，搜索/回顾进右栏也保留。
        // 搜索打开卡修：此处原先先调 setHeaderVisible、紧接着下方
        // 三分支必调 setBarsVisible，两者都落 applyChromeHideProgress
        // 把同一组栏 transform/alpha（含模糊垫）同步写两遍、动画重开
        // 一次。setBarsVisible 的 headerTarget 与原 setHeaderVisible
        // 入参逐路径同值（时间线/分栏 true、他页 false、进搜索 false），
        // 故只留下方一次，终态与视觉不变。
        // E 批搜索藏栏（Li 2026-10-24 拍板：搜索页打开时 bnav 藏）：
        // 容器切页只改 isHidden、不触发子页 appearance 回调，故藏/恢复只能落
        // 在唯一切页点 showPage，不走 SearchVC 生命周期（详情/登录等模态盖在
        // 搜索页上时 currentPage 不变，栏保持隐藏；模态关闭不误恢复）。
        // 只认“进搜索 / 离搜索”两次变迁：他页之间切页不碰栏（首页滚动藏栏、
        // 时间线/个人主页/消息的原口径保持原样）。setBarsVisible 内 header
        // 与上面一行同值收敛，无额外 header 变化。
        if page == .search && !splitActive {
            setBarsVisible(true, animated: false)
        } else if previousPage == .search {
            setBarsVisible(true, animated: true)
        }
        // A1-3：滚隐后跳页时恢复栏可见态——此前 showPage 只在离搜索时恢复底栏，
        // 其他页滚隐（setChromeHidden(true)）后跳页，底栏会一直藏着。
        // 搜索页本身仍走上方的隐藏分支；离搜索时已用 animated:false 恢复，不重复调。
        if (page != .search || splitActive) && previousPage != .search {
            setBarsVisible(true, animated: true)
        }
    }

    /// 容器页解析：时间线/记忆/我/搜索走真实现；.user 他人主页已删（审计 #4），走占位页。
    func pageView(for page: ContainerPage) -> UIViewController {
        switch page {
        case .today: return ensureToday()
        case .timeline: return ensureTimelineVC()
        case .memory: return ensureMemoryVC()
        case .me: return ensureProfileVC()
        case .search: return ensureSearchVC()
        case .user: return ensurePlaceholder(.user)
        default: return ensurePlaceholder(page)
        }
    }

    /// 新页通用挂载：页顶恒 view.top（常量 0），全宽列；桌面式列约束由 updateDesktopLayout 开关。
    func addPageVC(_ vc: UIViewController, page: ContainerPage) {
        addChild(vc)
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(vc.view)
        // 首建即按当前桌面态定列约束（旋转后再首开某页时也一样居中，不等下次布局回调）。
        let desktopNow = isDesktopLayout()
        let leading = vc.view.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        leading.isActive = !desktopNow
        let trailing = vc.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        trailing.isActive = !desktopNow
        let colWidth = vc.view.widthAnchor.constraint(equalToConstant: BearyDesktop.columnWidth)
        colWidth.isActive = desktopNow
        let centerX = vc.view.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        centerX.isActive = desktopNow
        pageColumns[page] = PageColumn(leading: leading, trailing: trailing, colWidth: colWidth, centerX: centerX)
        // 顶栏透度批：页顶恒 view.top（常量 0），首屏视觉顶距改由页内边距承担（见 applyHeaderTopInset）。
        let pageTop = vc.view.topAnchor.constraint(equalTo: view.topAnchor, constant: 0)
        pageTopConstraints[page] = pageTop
        NSLayoutConstraint.activate([
            pageTop,
            vc.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        vc.didMove(toParent: self)
        vc.view.isHidden = true
        bringChromeToFront()
    }

    /// 旧 PendingDelete 迁移写完墓碑后的界面清理：按 id 摘行＋清缓存；
    /// 时间线是内存日缓存，冷启动无残留、下次拉取即对齐，不单独处理。
    /// fileprivate：续传触发点在 SceneDelegate（同文件），清理在 Chrome 上。
    func cleanupResumedDelete(entryId: String) {
        _ = profileVC?.removeDeletedEntry(entryId: entryId, alreadyPersisted: true)
        _ = searchVC?.removeDeletedEntry(entryId: entryId)
        BearyDetailCache.invalidate(bucket: BearyDetailCache.bucket(), entryId: entryId)
        BearyDiaryPin.notePinResult(entryId: entryId, pinned: false)
        BearyLocalNotifications.shared.refreshAll(force: true)
        BearyWidgetSnapshotWriter.refresh()
    }

    /// 删除确认——日记上锁门（2026-12-11）：已上锁的篇删除前先过 Face ID
    /// （确认 sheet 之前验，免得点了删除才被拦）；取消／失败不弹确认。
    /// listPageRemoval 由日记本／标签列表页的接线传入（C6/C7 共用路径），
    /// 验锁通过后原样转交本体。
    func confirmAndDeleteEntry(_ entry: Entry, listPageRemoval: (() -> ListPageDeleteRemoval?)? = nil) {
        BearyDiaryLock.requestAccessIfLocked(entry: entry) { [weak self] granted in
            guard let self = self, granted else { return }
            self.confirmAndDeleteEntryVerified(entry, listPageRemoval: listPageRemoval)
        }
    }

    /// confirmAndDeleteEntry 本体（验锁后的落点）：点确认后行立即退场，
    /// 失败时按原位插回；不传 listPageRemoval 时只处理时间线／个人页／
    /// 搜索（原有调用方一字不动）。
    private func confirmAndDeleteEntryVerified(_ entry: Entry, listPageRemoval: (() -> ListPageDeleteRemoval?)? = nil) {
        guard let entryId = entry.id else { return }
        // 审计 P2-23：删除是作者动作——非作者不弹确认（服务端同样校验作者，客户端先拦）。
        // 游客本地篇同为本人（置顶 isOwn 同口径）：走本地回收站，不发服务端。
        // 传播口径：仅只留本机不传播；待同步篇可能已有远端副本，其余
        // （含游客局域网篇）删后登记墓碑传播到各条同步路。
        let propagateDelete = entry.isSyncable
        // 删除统一本地先行（批1止血支3）：确认即乐观摘行＋写本地
        // 墓碑（回收站桶＋日文件摘篇，唯一真相），传播随后走同步
        // 路；离线／在线／已同步／本地篇同一条路，不发服务端
        // DELETE、不进旧 PendingDelete。落盘失败界面与落盘一起
        // 回滚（见 finishLocalDelete）。
        // 审计 r16 第 16 项：删除确认改走共享确认底 sheet（原系统 UIAlertController
        // .alert，标题/正文/按钮文案一字不动；行顺序按底 sheet 口径：删除行在上、
        // 取消行单独在下）。叉叉/遮罩/下滑关闭与点“取消”同义（不发请求）。
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("diary.delete_confirm_title", comment: ""),
            message: NSString.localizedStringWithFormat(NSLocalizedString("diary.delete_confirm_message", comment: "") as NSString, BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser)) as String,
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("diary.delete", comment: ""), style: .destructive) { [weak self] in
            guard let self = self else { return }
            // 在途即丢弃：不重发、不 toast（首请求回包自带成功／失败反馈）。
            guard self.deletingEntryIds.insert(entryId).inserted else { return }
            // R22-B2：删除发起时钉住账号桶——快照住在删除者桶里，成功时按
            // 该桶失效，不按回包时当前账号取桶（其间切号也不错桶）。
            let deleteBucket = BearyDetailCache.bucket()
            // 乐观删除（本批 ①）：点确认后行立即退场——先调各页现成的
            // removeDeletedEntry 摘行（时间线行级退场、首页／个人页／搜索
            // 按 id 摘篇，日记本／标签列表页由接线传入摘行）；行已不在时
            // 各 helper 自行 no-op。删帖复活修口径不变：模型与广场快照
            // 在此处同步清掉，重拉只是后续对齐。
            let removal = OptimisticDeleteRemoval(
                timeline: self.timelineVC?.removeDeletedEntry(entry),
                profile: self.profileVC?.removeDeletedEntry(entryId: entryId),
                search: self.searchVC?.removeDeletedEntry(entryId: entryId),
                listPage: listPageRemoval?()
            )
            self.finishLocalDelete(entry: entry, entryId: entryId, removal: removal, deleteBucket: deleteBucket,
                                   accountId: SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId,
                                   propagate: propagateDelete)
                },
            ]
        )
    }

    /// 删除落点（批1止血支3，全部篇目统一）：写本地墓碑
    /// （回收站入桶带快照＋日文件摘篇，不依赖时间线模型是否
    /// 命中该行），成功登记传播＋撤销条（撤销即本地恢复＋
    /// 登记恢复传播）；落盘失败墓碑写已整笔回滚，此处只把
    /// 界面行按原位插回＋toast，界面与落盘一致。
    private func finishLocalDelete(entry: Entry, entryId: String, removal: OptimisticDeleteRemoval, deleteBucket: String, accountId: Int, propagate: Bool) {
        // 游客按免费档保留天数（门控口径，currentUser 为 nil）。
        let retentionDays = BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser)
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) { [weak self] in
            let ok = BearyTombstonePropagation.writeDeleteTombstone(
                accountId: accountId, entry: entry, retentionDays: retentionDays)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.deletingEntryIds.remove(entryId)
                guard ok else {
                    self.restoreEntryAfterDeleteFailed(entry, removal: removal)
                    self.showToast(message: NSLocalizedString("trash.toast.delete_failed", comment: ""))
                    return
                }
                if let ticket = removal.profile?.mapRemoval {
                    self.profileVC?.mapSource.didPersistDelete(entryId, accountId: accountId, ticket: ticket)
                }
                BearyTombstonePropagation.noteDeleted(entryId: entryId, accountId: accountId, propagate: propagate)
                BearyImageLoader.shared.evictEntryImages(keys: entry.images ?? [], videoKey: entry.videoKey, posterKey: entry.videoPosterKey)
                BearySoundPlayer.play(.deleteSwoosh)
                // 菜单删除确认落地 light（2026-12-20 Li 批准，不用 success 档）：
                // 墓碑落盘成功才震，失败回滚只 toast 不震。
                BearyHaptics.press()
                BearyDiaryCardCell.invalidateQuote(id: entryId)
                BearyDetailCache.invalidate(bucket: deleteBucket, entryId: entryId)
                BearyDiaryPin.notePinResult(entryId: entryId, pinned: false)
                BearyLocalNotifications.shared.refreshAll(force: true)
                BearyWidgetSnapshotWriter.refresh()
                BearyDeleteUndoBar.show(in: self.view, message: NSLocalizedString("trash.toast.moved_to_trash", comment: ""), undoTitle: NSLocalizedString("common.undo", comment: "")) { [weak self] in
                    guard let self = self else { return }
                    BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
                        let restored = BearyTombstonePropagation.writeRestore(accountId: accountId, entry: entry)
                        DispatchQueue.main.async { [weak self] in
                            guard let self = self else { return }
                            if restored {
                                BearyTombstonePropagation.noteRestored(entryId: entryId, accountId: accountId, propagate: propagate)
                                self.restoreEntryAfterDeleteFailed(entry, removal: removal)
                                if entry.isPinned {
                                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: true)
                                }
                                BearyLocalNotifications.shared.refreshAll(force: true)
                                BearyWidgetSnapshotWriter.refresh()
                            } else {
                                self.showToast(message: NSLocalizedString("trash.toast.restore_failed", comment: ""))
                            }
                        }
                    }
                }
            }
        }
    }

    /// 乐观删除失败回滚（本批 ①）：把该篇按原位插回时间线／个人页／
    /// 搜索／日记本或标签列表页（各页 restore 内含“已在则不动”守卫，
    /// 重复回滚不插重）。
    func restoreEntryAfterDeleteFailed(_ entry: Entry, removal: OptimisticDeleteRemoval) {
        // 撤销／失败恢复后小组件摘要同步回来（删除时已刷过）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            BearyWidgetSnapshotWriter.refresh()
        }
        if let timelineRemoval = removal.timeline {
            timelineVC?.restoreDeletedEntry(entry, removal: timelineRemoval)
        }
        if let profileRemoval = removal.profile {
            profileVC?.restoreDeletedEntry(entry, removal: profileRemoval)
        }
        if let searchRemoval = removal.search {
            searchVC?.restoreDeletedEntry(entry, removal: searchRemoval)
        }
        removal.listPage?.restore()
    }

    func ensureTimelineVC() -> BearyTimelineViewController {
        if let vc = timelineVC { return vc }
        let vc = BearyTimelineViewController()
        // Q5 空态 CTA 接线：时间线空态“写一篇”与底栏中间“＋”段同去向（未登录时 presentComposer 内弹原生登录页）。
        vc.onCompose = { [weak self] in self?.presentComposer() }
        vc.onOpenEntry = { [weak self] entry in
            self?.gotoEntryImmediately(entry: entry, source: .timeline)
        }
        // 收尾接线：编辑（无详情宿主）、删除（网页确认流程）、引用定位。
        vc.onEditEntry = { [weak self] entry in
            self?.presentComposerForEdit(entry: entry)
        }
        // 快照恢复（时间线卡片 ⋯ 菜单快照行）：先关快照列表再开编辑器
        // （快照文字预填、手动保存；详情页 onRestoreSnapshotToEditor 同款）。
        // 关闭列表由时间线 presentSnapshotList 在回调前做，这里只开编辑器。
        vc.onRestoreSnapshotToEditor = { [weak self] entry, snapshot in
            self?.presentComposerForEdit(entry: entry, restoredSnapshot: snapshot)
        }
        // 隐私页变化（时间线卡片 ⋯ 菜单隐私行）：时间线按新态刷新（放进暗格即
        // 从时间线拿走、移出即回来；只留本机开关只改标记不离时间线）、
        // 个人页重刷（统计与照片墙不再含暗格篇）；详情页 onVaultChanged 同款。
        vc.onVaultChanged = { [weak self] updated in
            self?.timelineVC?.applyVaultChanged(updated)
            self?.profileVC?.reloadProfile()
        }
        vc.onDeleteEntry = { [weak self] entry in
            self?.confirmAndDeleteEntry(entry)
        }
        vc.onQuoteEntry = { [weak self] quoteId in
            self?.gotoEntry(entryId: quoteId)
        }
        // 标签 chip 点按走容器统一标签路由（见 presentTagPage）。
        vc.onOpenTag = { [weak vc] tag in
            guard vc?.batchSelect?.isActive != true else { return }
            vc?.setTagFilter(tag)
        }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        // 游客备份卡直达同步页（不用登录 Beary 账号即可开 iCloud）。
        vc.onOpenSyncSettings = { [weak self] in self?.presentSyncSettings() }
        addPageVC(vc, page: .timeline)
        vc.onPaperPinCommitted = { [weak self] receipt in self?.todayVC?.acceptPin(receipt) }
        searchPull = BearySearchPull(host: self, table: vc.tableView)
        timelineVC = vc
        vc.applyHeaderTopInset(visible: true)
        return vc
    }

    func ensureProfileVC() -> BearyProfileViewController {
        if let vc = profileVC { return vc }
        let loggedIn = SessionManager.shared.isLoggedIn
        let vc: BearyProfileViewController
        if loggedIn {
            vc = BearyProfileViewController(ownProfileViewerUserIdValue: SessionManager.shared.currentUser?.id)
            profileGated = false
        } else {
            // 回顾页去登录墙：游客按本地 -1 桶建页，语料只读本地（见
            // scheduleModulesRefresh 游客分支，不发网络）。profileGated
            // 保持 true：登录翻转重建口径不变。
            vc = BearyProfileViewController(ownProfileViewerUserIdValue: BearySampleDiaries.guestAccountId)
            profileGated = true
        }
        profileBuiltForUserId = SessionManager.shared.currentUser?.id
        vc.onOpenEntry = { [weak self] entry in
            self?.gotoEntryImmediately(entry: entry, source: .profile)
        }
        // 照片墙进详情走独立来源（锚点问照片墙要该篇首张照片的视口位置，
        // 而非个人页列表行），见 photosDetailReturnAnchor。
        vc.onOpenEntryFromPhotos = { [weak self] entry in
            self?.gotoEntryImmediately(entry: entry, source: .photos)
        }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        // 审查 G16：地图空态「写一篇带定位的日记」开编辑器（经个人页转发）。
        vc.onCompose = { [weak self] in self?.presentComposer() }
        // 收尾接线：标签／时间线某日／设置（见 wireProfileVC）。
        wireProfileVC(vc)
        addPageVC(vc, page: .me)
        profileVC = vc
        vc.applyHeaderTopInset(visible: false)
        return vc
    }

    /// 登录态翻转时重建我页（未登录 gated 视图 ↔ 已登录本人主页；账号变化时亦重建）。
    /// 账号隔离 2 号：账号变化时也可能在非我页调用——此时新页必须保持隐藏，
    /// 否则会盖住当前页；只有当前页是我页时才亮出。
    func rebuildProfileVC() {
        if let old = profileVC {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
            pageColumns.removeValue(forKey: .me)
        }
        profileVC = nil
        guard let newView = ensureProfileVC().view else { updateDesktopLayout(); return }
        newView.isHidden = (currentPage != .me)
        // 硬蹦补：登录态翻转整页替换，当前在我页时新页整级淡入一次
        // （子控件不加；非我页保持隐藏直设；减动效/未进窗口直达终值）。
        if currentPage == .me, BearyMotion.animated(true), newView.window != nil {
            newView.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: { newView.alpha = 1 })
        } else {
            newView.alpha = 1
        }
        updateDesktopLayout()
    }

    func ensureSearchVC() -> BearySearchViewController {
        if let vc = searchVC { return vc }
        let vc = BearySearchViewController(onOpenEntry: { [weak self] entry in
            // 搜索行手头已有整条 Entry，直接即时开页、后台补齐（缓存优先，
            // 与卡片入口同款）；返回锚点照旧记（关键词＋行 id＋视口偏移），
            // 关闭时回原行原位，见 presentDetail / restoreDetailReturnPosition。
            self?.gotoEntryImmediately(entry: entry, source: .search)
        })
        // 收尾接线：搜索返回回首页（S4 返回行）。
        // 好友第一期（关注/回关模型）：搜索行回关直接调 follow 接口，不再经通知页。
        vc.onBack = { [weak self] in self?.showPage(.timeline) }
        // 审查 G16：搜索空态「去写一篇」开编辑器。
        vc.onCompose = { [weak self] in self?.presentComposer() }
        // 左边缘右滑返回：手势开拖时亮出时间线作底层画面（滑开处露时间线而非空底），
        // 取消时藏回；完成走 onBack → showPage(.timeline) 接管显隐。
        vc.onEdgeSwipeUnderlyingVisibility = { [weak self] reveal in
            guard let self = self else { return }
            if reveal {
                self.timelineVC?.view.isHidden = false
            } else if self.currentPage == .search && !self.splitActive {
                self.timelineVC?.view.isHidden = true
            }
        }
        // 搜索行标签 chip 点按走容器统一标签路由（与卡片／时间线／详情同路）。
        vc.onOpenTag = { [weak self] tag in
            self?.presentTagPage(tag: tag)
        }
        addPageVC(vc, page: .search)
        searchVC = vc
        vc.applyHeaderTopInset(visible: false)
        return vc
    }

    /// 记忆页懒建（2026-12-09 底栏中间段）：行手头已有整条 Entry，直接即时开页、
    /// 后台补齐（缓存优先，与卡片入口同款）；返回锚点照旧记（行 id＋视口偏移），
    /// 关闭时回原行原位，见 presentDetail / restoreDetailReturnPosition。
    func ensureMemoryVC() -> BearyMemoryViewController {
        if let vc = memoryVC { return vc }
        let vc = BearyMemoryViewController()
        vc.onOpenEntry = { [weak self] entry in
            self?.gotoEntryImmediately(entry: entry, source: .memory)
        }
        // 记忆页真空态「写一篇」与时间线空态同去向（polish-p1-11）。
        vc.onCompose = { [weak self] in self?.presentComposer() }
        addPageVC(vc, page: .memory)
        memoryVC = vc
        vc.applyHeaderTopInset(visible: false)
        return vc
    }


    /// 许愿墙页（用户入口已恢复到设置帮助与反馈组，见
    /// openWishWallPage；本方法供截图测试 test27 复用，远程开关同查）。
    /// 原生页（2026-12-08 Li 定按 App 干净风做，功能与网页版 1:1；匿名、不走 Plus 门）。
    func presentWishWall() {
        BearySystemSheet.present(BearyWishWallViewController(), from: topmostViewController())
    }


    /// 占位页懒建：页顶恒 view.top，居中一行说明文案。
    /// L4：占位页复用真页的列约束登记（首建即按桌面态定列，updateDesktopLayout 随真页一起开关）。
    /// W11/U25：他人主页已删（审计 #4），.user 一律走“用户不存在，请重试”空态；
    /// 标题与说明由占位页同时画出（见 BearyPlaceholderViewController）。
    func ensurePlaceholder(_ page: ContainerPage) -> UIViewController {
        if let vc = placeholderVCs[page] { return vc }
        let title: String
        let message: String
        switch page {
        case .today: title = NSLocalizedString("date.relative.today", comment: ""); message = ""
        case .timeline: title = NSLocalizedString("memory.tab.timeline", comment: ""); message = NSLocalizedString("common.empty_message", comment: "")
        case .memory: title = NSLocalizedString("memory.tab.memory", comment: ""); message = NSLocalizedString("memory.empty", comment: "")
        case .me: title = NSLocalizedString("profile.me_title", comment: ""); message = NSLocalizedString("common.empty_message", comment: "")
        case .search: title = NSLocalizedString("search.placeholder.diary_or_user", comment: ""); message = NSLocalizedString("common.empty_message", comment: "")
        case .user: title = NSLocalizedString("profile.page_title", comment: ""); message = NSLocalizedString("profile.user_not_found_retry", comment: "")
        }
        let vc = BearyPlaceholderViewController(title: title, message: message)
        addChild(vc)
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(vc.view)
        let desktopNow = isDesktopLayout()
        let leading = vc.view.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        leading.isActive = !desktopNow
        let trailing = vc.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        trailing.isActive = !desktopNow
        let colWidth = vc.view.widthAnchor.constraint(equalToConstant: BearyDesktop.columnWidth)
        colWidth.isActive = desktopNow
        let centerX = vc.view.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        centerX.isActive = desktopNow
        pageColumns[page] = PageColumn(leading: leading, trailing: trailing, colWidth: colWidth, centerX: centerX)
        // 顶栏透度批：占位页顶亦恒 view.top（常量 0）；其居中偏移已按新页高重算（见占位页 viewDidLayoutSubviews）。
        let placeholderTop = vc.view.topAnchor.constraint(equalTo: view.topAnchor, constant: 0)
        pageTopConstraints[page] = placeholderTop
        NSLayoutConstraint.activate([
            placeholderTop,
            vc.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        vc.didMove(toParent: self)
        vc.view.isHidden = true
        // L3：占位页出现时原生栏保持在最上层（分段器在页之上）。
        bringChromeToFront()
        placeholderVCs[page] = vc
        return vc
    }

    /// 原生登录页：底 sheet 弹窗（Li 2026-11-02 批准：整页改弹窗），登录页自带关闭钮（onCancelled）；登录成功后刷新登录态，
    /// 若当前在 gated 我页，onUserChanged 会把 gated 视图重建为本人主页。
    /// D7（收尾）：登录页一律从最上层 present，关闭只关登录页自身——详情/编辑器
    /// 等下层 modal 不会被连带关掉（旧 self.dismiss 会关掉整条 present 链）。
    func presentLogin() {
        // U22：先算原始最上层——已有登录页时不再叠加；顶层是 alert 时先关掉它再弹登录，
        // 避免登录页以 alert 为 presenting 方、关闭层级错乱（关 alert 后递归重进本函数）。
        var rawTop: UIViewController = self
        while let next = rawTop.presentedViewController { rawTop = next }
        if rawTop is BearyWelcomeViewController || rawTop is BearyEmailLoginViewController { return }
        if rawTop is UIAlertController {
            rawTop.dismiss(animated: false) { [weak self] in self?.presentLogin() }
            return
        }
        let vc = BearyLoginSheet.make()
        vc.onCancelled = { [weak self, weak vc] in
            // 取消登录：关登录页自身，不动当前会话。
            BearyLoginFinish.cancel(loginVC: vc)
        }
        vc.onLoggedIn = { [weak self, weak vc] referralText in
            BearyLoginFinish.finish(loginVC: vc, referralText: referralText, refreshAfterDismiss: true) { [weak self] _, toastText in
                guard let self = self else { return }
                // 登录成功：邀请绑定 toast（新注册同口径，完善资料页已删）。
                if let text = toastText {
                    self.showToast(message: text)
                }
            }
        }
        // Sheet 弹窗帧由 BearyLoginSheetPresentationController 定（跟内容高走），
        // 不再是全屏 bounds，117 全屏帧复位兜底不再适用、删除。
        topmostViewController().present(vc, animated: BearyMotion.animated(true))
    }
}
