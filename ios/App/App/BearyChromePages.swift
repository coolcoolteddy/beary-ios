import UIKit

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
    func screenshotNavigate(to page: BearyScreenshotPage, entry: Entry? = nil, tag: String? = nil) {
        // 截图测试：启动 veil（Lottie 标语＋加载圈）盖住首帧，登录页的
        // waitFor 可能在 veil 仍在时命中，导致截到闪屏而非目标页；种子
        // 导航前直接清掉 veil（只在截图测试调本方法时生效，生产不动）。
        removeLaunchVeil()
        switch page {
        case .timeline:
            showPage(.timeline)
        case .login:
            // 未登录态：showPage(.timeline) 走登录门，1.2 秒后弹出欢迎页。
            showPage(.timeline)
        case .dmList:
            break // 私信列表已随本地版删除
        case .dmChat:
            break // 私信聊天已随本地版删除
        case .detail:
            if let entry = entry { gotoEntryImmediately(entry: entry, skipSupplement: true) }
        case .tag:
            if let tag = tag { presentTagPage(tag: tag) }
        case .profile:
            showPage(.me)
        case .notif:
            break // 通知页已随本地版删除
        case .friends:
            break // 好友页已随本地版删除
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
        case .onboarding:
            presentOnboarding(mode: .replay)
        case .blindbox:
            break // 盲盒页已随本地版删除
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
        case .map:
            // 地图：presentFullscreenNav 已随本地版删除，改走截图子页同款
            // present（全屏＋EdgeDismiss）；本页无封面数据时空态。
            presentScreenshotSubpage(BearyDiaryMapViewController(
                initialEntries: BearyScreenshotSeed.makeEntries(),
                onOpenEntry: nil
            ))
        case .wishwall:
            // 许愿墙：仅截图测试 test27 经 launch 参数进（用户入口已藏，见 presentWishWall）。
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
        case .dmphotopicker:
            break // 私信相机选择器已随本地版删除
        case .profilephotos:
            presentScreenshotSubpage(BearyProfilePhotosViewController(
                authorIdValue: BearyScreenshotSeed.seedUserId,
                isOwnProfileValue: true,
                initialEntries: BearyScreenshotSeed.makeEntries(),
                diaryHasMoreValue: false,
                onOpenEntryValue: { _ in },
                isMutualFriendValue: false,
                isMutualFriendProvider: { false }
            ))
        case .profilesetup:
            break // 完善资料页已删除
        case .letter:
            break // 系统信整页已随本地版删除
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
        case .settingsLanguage:
            presentScreenshotSubpage(BearyLanguageSettingsViewController())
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

    func showPage(_ page: ContainerPage) {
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
        // 淡入复加（Li 拍板，0.26s 只做透明度）：先记下离场页视图，暂不立即隐藏，
        // 下方与入场页做交叉淡入；减动效时仍走旧的即时显隐。M4 删的是整页淡入+滑动，
        // 这里只动 alpha，不加位移、不改转场代理。
        let outgoingView: UIView?
        if let prev = currentPage {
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
        incomingView.isHidden = false
        // 入场页接管时机不变：切换开始即恢复交互。快速反向切页时，入场页可能
        // 正是上一段交叉淡入的离场页（当时被禁用）；不等上一段动画完成回调，
        // 否则反向切回的当前页在 0.26s 内点按无反应。
        incomingView.isUserInteractionEnabled = true
        // 首次切入飞入修：懒建页首亮时帧仍为 .zero（addPageVC 只加约束未布局），
        // 下方 setHeaderVisible 的 0.26s layoutIfNeeded 动画会把整页从左上零帧动画到满帧；
        // 此处先非动画布局一次定帧，动画只剩顶栏高度变化。只布局不动数据/分页/错峰滑入。
        view.layoutIfNeeded()
        // 切页入场顶距准备：只给入场页发一次顶距（首页显示态、他页收起态），在淡入
        // 开始前把布局定好；离场页保持原样直到淡出结束。100 包消息页 60pt 残态的根因
        // 是懒建初值曾按旧栏态取，现初值已是各自恒定态，不再需要切页广播。
        applyHeaderTopInsetForPage(page)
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
        // 淡入复加：主 tab 0.26s 交叉淡入、搜索页淡入、二级页（.user 等容器页）推入淡入，
        // 均走同一条 showPage 路径；只做透明度动画。减动效或首亮（无离场页）时直接显隐。
        if UIAccessibility.isReduceMotionEnabled || outgoingView == nil {
            outgoingView?.isHidden = true
            outgoingView?.alpha = 1
            incomingView.alpha = 1
            // 审计四轮增量 07：减动效/首亮无淡入，离场页已直接隐藏——
            // 在此停景深封面与节日墙纸（淡入完成回调里同款调用）。
            stopCoverMotionForLeavingPage(previousPage)
        } else if let outgoing = outgoingView, outgoing !== incomingView {
            incomingView.alpha = 0
            // 离场页交互：切换开始即禁用。动画仍带 .allowUserInteraction（入场页
            // 0.26s 内即可点按，时长与交叉淡入本身不动）；离场页在淡出过程中
            // 仍可见、未 isHidden，此前点按会落到旧页，本行起不再落到旧页。
            outgoing.isUserInteractionEnabled = false
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: {
                incomingView.alpha = 1
                outgoing.alpha = 0
            }) { _ in
                // 快速连续切页时：离场页若已被重新亮起（即当前页），不隐藏、不复位；
                // 入场页若已不是当前页，不强制拉回 alpha=1（由它自己的离场动画收尾）。
                if self.currentPage != previousPage {
                    outgoing.isHidden = true
                    outgoing.alpha = 1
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
                if self.currentPage == page {
                    incomingView.alpha = 1
                }
            }
        }
        // 2026-10-26 切 tab 滑动重播排查：M4 的整页淡入+滑动仍不恢复（见上方 0.26s
        // 纯透明度交叉淡入，Li 拍板复加）；除该透明度淡入与顶栏高度结构动画外，
        // 页本身不做位移、不重播其他入场动效。
        updateTabSelection()
        updateDesktopLayout()
        // 64 包反馈修：52 批“他页恒收起无动画”决定作废——切页时顶栏收起/展开一并走
        // setHeaderVisible 的 0.26s 高度动效（减动效时内部直达）；页的透明度淡入
        // 见上方复加段（仅 alpha，不含 M4 的滑动）。
        setHeaderVisible(page == .timeline, animated: true)
        // E 批搜索藏栏（Li 2026-10-24 拍板：搜索页打开时 bnav 藏）：
        // 容器切页只改 isHidden、不触发子页 appearance 回调，故藏/恢复只能落
        // 在唯一切页点 showPage，不走 SearchVC 生命周期（详情/登录等模态盖在
        // 搜索页上时 currentPage 不变，栏保持隐藏；模态关闭不误恢复）。
        // 只认“进搜索 / 离搜索”两次变迁：他页之间切页不碰栏（首页滚动藏栏、
        // 时间线/个人主页/消息的原口径保持原样）。setBarsVisible 内 header
        // 与上面一行同值收敛，无额外 header 变化。
        if page == .search {
            setBarsVisible(false, animated: true)
        } else if previousPage == .search {
            setBarsVisible(true, animated: true)
        }
        // A1-3：滚隐后跳页时恢复栏可见态——此前 showPage 只在离搜索时恢复底栏，
        // 其他页滚隐（setChromeHidden(true)）后跳页，底栏会一直藏着。
        // 搜索页本身仍走上方的隐藏分支；离搜索时已用 animated:false 恢复，不重复调。
        if page != .search && previousPage != .search {
            setBarsVisible(true, animated: true)
        }
    }

    /// 容器页解析：时间线/记忆/我/搜索走真实现；.user 他人主页已删（审计 #4），走占位页。
    func pageView(for page: ContainerPage) -> UIViewController {
        switch page {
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
        let colWidth = vc.view.widthAnchor.constraint(equalToConstant: 600)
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

    /// 在途删除续传成功后的界面清理（数据同步审阅 #7）：按 id 摘行＋清缓存；
    /// 时间线是内存日缓存，冷启动无残留、下次拉取即对齐，不单独处理。
    /// fileprivate：续传触发点在 SceneDelegate（同文件），清理在 Chrome 上。
    func cleanupResumedDelete(entryId: String) {
        _ = profileVC?.removeDeletedEntry(entryId: entryId)
        _ = searchVC?.removeDeletedEntry(entryId: entryId)
        BearyDetailCache.invalidate(bucket: BearyDetailCache.bucket(), entryId: entryId)
        BearyDiaryPin.notePinResult(entryId: entryId, pinned: false)
        BearyLocalNotifications.shared.refreshAll(force: true)
        BearyWidgetSnapshotWriter.refresh()
    }

    /// 删除撤销后的恢复（数据同步审阅 #9）：从回收站恢复该篇；成功重拉
    /// 各页（原位恢复的近似：行级快照不在 main 结构里，重拉即回到原位
    /// 附近的顺序）；失败 toast（条已消失，不再重弹撤销条）。
    func restoreDeletedEntryAfterUndo(entryId: String) {
        BearyAPI.shared.restoreTrashDetail(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success:
                    // 缓存优先第 15 条：撤销恢复先画快照再静默对齐，
                    // 无快照时该方法内部回落 reloadTimeline，行为不变。
                    self.timelineVC?.loadTimelineCachedOrRefresh()
                    self.profileVC?.reloadProfile()
                case .failure:
                    self.showToast(message: NSLocalizedString("trash.toast.restore_failed", comment: ""))
                }
            }
        }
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
        let viewerId = SessionManager.shared.currentUser?.id
        let isGuestLocal = entry.authorId == SessionManager.localAccountId && viewerId == nil
        // 本地独有篇（只留本机／本地发布未上服务端）服务端没有这篇：
        // 与批量删除 needsServer 同口径走本地回收站，不发注定 404 的
        // 服务端 DELETE（此前只认游客，登录态本地篇删除必失败回滚）。
        let isLocalOnlyDelete = isGuestLocal || entry.isLocalOnlyEntry
        guard isGuestLocal || entry.isMine == true || (entry.authorId != nil && viewerId != nil && entry.authorId == viewerId) else { return }
        // 离线删除与离线置顶同口径：乐观摘行＋PendingDelete 落盘排队，
        // 联网／回前台续传补发，不再直接拒绝（本地行与回收站桶在
        // removeDeletedEntry 时已同步落盘，界面与本地态一致）。
        // 审计 r16 第 16 项：删除确认改走共享确认底 sheet（原系统 UIAlertController
        // .alert，标题/正文/按钮文案一字不动；行顺序按底 sheet 口径：删除行在上、
        // 取消行单独在下）。叉叉/遮罩/下滑关闭与点“取消”同义（不发请求）。
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("diary.delete_confirm_title", comment: ""),
            message: NSLocalizedString("diary.delete_confirm_message", comment: ""),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("diary.delete", comment: ""), style: .destructive) { [weak self] in
            guard let self = self else { return }
            // 在途即丢弃：不重发、不 toast（首请求回包自带成功／失败反馈）。
            guard self.deletingEntryIds.insert(entryId).inserted else { return }
            // 在途删除落盘（数据同步审阅 #7）：确认即记一笔，收到回包再清——
            // 被杀或断网时记录留着，下次启动／回前台续传。
            if let accountId = viewerId, !isLocalOnlyDelete {
                BearyPendingDelete.record(entryId: entryId, accountId: accountId)
            }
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
            if isLocalOnlyDelete {
                self.finishLocalDelete(entry: entry, entryId: entryId, removal: removal, deleteBucket: deleteBucket,
                                       accountId: viewerId ?? SessionManager.localAccountId)
                return
            }
            if BearyConnectivity.isOffline {
                // 离线排队：记录已落盘（上方 PendingDelete.record），
                // 行已摘、本地日文件与回收站桶已同步；撤销窗内点撤销
                // 先清排队记录再本地恢复，不发服务端恢复请求。
                self.deletingEntryIds.remove(entryId)
                BearyDiaryPin.notePinResult(entryId: entryId, pinned: false)
                BearyLocalNotifications.shared.refreshAll(force: true)
                BearyWidgetSnapshotWriter.refresh()
                BearyDeleteUndoBar.show(in: self.view, message: NSLocalizedString("trash.toast.moved_to_trash", comment: ""), undoTitle: NSLocalizedString("common.undo", comment: "")) { [weak self] in
                    guard let self = self else { return }
                    if let viewerId = viewerId {
                        BearyPendingDelete.clear(entryId: entryId, accountId: viewerId)
                        // 摘行时本地日文件与回收站桶已同步落盘，撤销须
                        // 同步还原落盘，否则下次重载该篇又消失。
                        BearyEntrySync.shared.runDiaryDiskWrite(accountId: viewerId) {
                            if BearyEntrySyncStore.upsertEntry(accountId: viewerId, entry: entry) {
                                _ = BearyTrashSyncStore.removeItem(accountId: viewerId, entryId: entryId)
                            }
                        }
                    }
                    self.restoreEntryAfterDeleteFailed(entry, removal: removal)
                    if entry.isPinned {
                        BearyDiaryPin.notePinResult(entryId: entryId, pinned: true)
                    }
                    BearyWidgetSnapshotWriter.refresh()
                }
                self.showToast(message: NSLocalizedString("offline.toast.queued", comment: ""))
                return
            }
            self.requestDeleteEntry(entry: entry, entryId: entryId, removal: removal, deleteBucket: deleteBucket, accountId: viewerId, retryUsed: false)
                },
            ]
        )
    }

    /// 本地独有篇删除落点（游客 -1 桶／登录态本地篇账号桶）：本地日
    /// 文件摘篇＋进本地回收站（带完整快照，恢复走本地还原），不发
    /// 服务端、不进 PendingDelete。落盘失败行插回＋toast；成功给
    /// 撤销条（撤销即本地还原＋清桶）。
    private func finishLocalDelete(entry: Entry, entryId: String, removal: OptimisticDeleteRemoval, deleteBucket: String, accountId: Int) {
        // 游客按免费档保留天数（门控口径，currentUser 为 nil）。
        let retentionDays = BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser)
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) { [weak self] in
            let removed = BearyEntrySyncStore.removeEntry(accountId: accountId, entryId: entryId)
            let trashed = BearyTrashSyncStore.prependDeleted(
                accountId: accountId, entry: entry, retentionDays: retentionDays,
                createBucketIfMissing: true, forceLocalSnapshot: true)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.deletingEntryIds.remove(entryId)
                guard removed && trashed else {
                    self.restoreEntryAfterDeleteFailed(entry, removal: removal)
                    self.showToast(message: NSLocalizedString("trash.toast.delete_failed", comment: ""))
                    return
                }
                BearyImageLoader.shared.evictEntryImages(keys: entry.images ?? [])
                BearySoundPlayer.play(.deleteSwoosh)
                BearyDiaryCardCell.invalidateQuote(id: entryId)
                BearyDetailCache.invalidate(bucket: deleteBucket, entryId: entryId)
                BearyDiaryPin.notePinResult(entryId: entryId, pinned: false)
                BearyLocalNotifications.shared.refreshAll(force: true)
                BearyWidgetSnapshotWriter.refresh()
                BearyDeleteUndoBar.show(in: self.view, message: NSLocalizedString("trash.toast.moved_to_trash", comment: ""), undoTitle: NSLocalizedString("common.undo", comment: "")) { [weak self] in
                    guard let self = self else { return }
                    BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
                        let ok = BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry)
                        if ok {
                            _ = BearyTrashSyncStore.removeItem(accountId: accountId, entryId: entryId)
                        }
                        DispatchQueue.main.async { [weak self] in
                            guard let self = self else { return }
                            if ok {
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

    /// 乐观删除重试（本批 ① 补）：4xx 立刻回滚；5xx/超时后台重试一次
    /// （BearyRetryPolicy.publishBackoffInitialDelay，1 秒），重试成功
    /// 不再回滚，仍失败再插回原位＋toast。
    /// 在途标记只在落定时清：重试窗口内重按确认仍丢弃，不会重发 DELETE。
    func requestDeleteEntry(entry: Entry, entryId: String, removal: OptimisticDeleteRemoval, deleteBucket: String, accountId: Int?, retryUsed: Bool) {
        BearyAPI.shared.deleteEntry(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success:
                    // 成功／失败一律先清在途标记：失败后用户可再次确认重删，
                    // 不会被标记永久卡住；成功后篇目已退场，标记本就无意义。
                    self.deletingEntryIds.remove(entryId)
                    self.handleDeleteEntrySuccess(entry: entry, entryId: entryId, deleteBucket: deleteBucket, accountId: accountId)
                case .failure(let error):
                    if Self.isRetryableDeleteError(error), !retryUsed {
                        // 可重试且未试过：1 秒后重发一次，在途标记先不清，
                        // 重试窗口内重按确认仍丢弃。
                        DispatchQueue.main.asyncAfter(deadline: .now() + BearyRetryPolicy.publishBackoffInitialDelay) { [weak self] in
                            guard let self = self else { return }
                            self.requestDeleteEntry(entry: entry, entryId: entryId, removal: removal, deleteBucket: deleteBucket, accountId: accountId, retryUsed: true)
                        }
                    } else if Self.isDeleteAlreadyGone(error) {
                        // 404/409：服务端没有这篇（本地同步路篇目未标
                        // localOrigin、或首请求已执行重发撞上“已删”）。
                        // 目标态已达成，本地落定进回收站按成功处理，
                        // 不把行插回来——否则再删仍 404、永远删不掉。
                        self.finishServerMissingDelete(entry: entry, entryId: entryId, removal: removal,
                                                       deleteBucket: deleteBucket, accountId: accountId, error: error)
                    } else {
                        // 成功／失败一律先清在途标记：失败后用户可再次确认重删，
                        // 不会被标记永久卡住。
                        self.deletingEntryIds.remove(entryId)
                        self.handleDeleteEntryFailure(entry: entry, removal: removal, error: error, accountId: accountId)
                    }
                }
            }
        }
    }

    /// 服务端无此篇（404/409）时本地落定：摘本地日文件＋进本地
    /// 回收站（带快照，撤销走本地还原），与回收站彻底删除的
    /// isMissingOnServer 口径一致。落盘失败按删除失败回滚。
    private func finishServerMissingDelete(entry: Entry, entryId: String, removal: OptimisticDeleteRemoval,
                                           deleteBucket: String, accountId: Int?, error: APIError) {
        guard let accountId = accountId else {
            deletingEntryIds.remove(entryId)
            handleDeleteEntryFailure(entry: entry, removal: removal, error: error, accountId: accountId)
            return
        }
        let retentionDays = BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser)
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) { [weak self] in
            let removed = BearyEntrySyncStore.removeEntry(accountId: accountId, entryId: entryId)
            let trashed = BearyTrashSyncStore.prependDeleted(
                accountId: accountId, entry: entry, retentionDays: retentionDays,
                createBucketIfMissing: true, forceLocalSnapshot: true)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.deletingEntryIds.remove(entryId)
                if removed && trashed {
                    self.handleDeleteEntrySuccess(entry: entry, entryId: entryId, deleteBucket: deleteBucket,
                                                  accountId: accountId, removal: removal, localUndo: true)
                } else {
                    self.handleDeleteEntryFailure(entry: entry, removal: removal, error: error, accountId: accountId)
                }
            }
        }
    }

    /// 本乐观写点专用的重试判定（与许愿提交同款）：5xx 与超时／连接
    /// 丢失可重试一次；4xx、401、离线、取消、解析失败立刻回滚。
    static func isRetryableDeleteError(_ error: APIError) -> Bool {
        switch error {
        case .server(_, let status):
            return (status ?? 0) >= 500
        case .http(let status, _):
            return status >= 500
        case .network:
            return error.isTimeoutOrUnknownResult
        default:
            return false
        }
    }

    /// 重试回包“已删”：404（篇目已不在库里）或 409 changed（已在
    /// 回收站）都说明首请求已执行，篇目已删，按成功处理。
    static func isDeleteAlreadyGone(_ error: APIError) -> Bool {
        switch error {
        case .notFound:
            return true
        case .server(let code, _):
            return code == "changed"
        case .http(let status, _):
            return status == 409
        default:
            return false
        }
    }

    /// 乐观删除成功分支（本批 ① 原样抽出）：图片逐出、引用失效、
    /// 详情快照失效、广场快照过滤、重拉对齐、通知刷新。
    func handleDeleteEntrySuccess(entry: Entry, entryId: String, deleteBucket: String, accountId: Int?,
                                  removal: OptimisticDeleteRemoval? = nil, localUndo: Bool = false) {
        // 在途删除落盘（数据同步审阅 #7）：回包即落定，清记录。
        if let accountId = accountId {
            BearyPendingDelete.clear(entryId: entryId, accountId: accountId)
        }
        // 静态性能修复：删帖成功即逐出该篇图片的本机缓存（此前只靠
        // 24 小时 TTL 自然过期，TTL 内旧图仍可读）。只清本机缓存，
        // 服务端数据不动；软删除进回收站，恢复后从网络重下。
        BearyImageLoader.shared.evictEntryImages(keys: entry.images ?? [])
        BearySoundPlayer.play(.deleteSwoosh)
        // 乐观删除（本批 ①）：行已在确认时摘掉，此处不再调
        // removeDeletedEntry；成功分支只做成功才做的事（图片
        // 逐出、引用失效、详情快照失效、广场快照过滤、重拉对齐）。
        // 审计 2026-11-02 第十节：被引篇删除时定向失效引用缓存，
        // 旧引用卡不再按删除前拉到的全文渲染。
        BearyDiaryCardCell.invalidateQuote(id: entryId)
        // R22-B2：删除成功即失效该篇详情快照（发起时账号桶＋
        // 日记 ID），代次＋1 同时拦住删除前已排队的写盘；断网
        // 再点原链接不再读回旧正文，恢复后新回包重建快照。
        BearyDetailCache.invalidate(bucket: deleteBucket, entryId: entryId)
        // 置顶记忆同步清：删掉的置顶篇不再占名额（本次启动内）。
        BearyDiaryPin.notePinResult(entryId: entryId, pinned: false)
        // 本地通知：删篇可能影响今晚提醒（删了当天唯一一篇）。
        BearyLocalNotifications.shared.refreshAll(force: true)
        BearyWidgetSnapshotWriter.refresh()
        // 删除撤销（数据同步审阅 #9）：删除成功后 5 秒内可撤销——
        // 点撤销即从回收站恢复；5 秒内再删一篇时旧条被新条顶掉（单槽）。
        BearyDeleteUndoBar.show(in: self.view, message: NSLocalizedString("trash.toast.moved_to_trash", comment: ""), undoTitle: NSLocalizedString("common.undo", comment: "")) { [weak self] in
            guard let self = self else { return }
            // 服务端无此篇的本地落定：撤销走本地还原，不发服务端恢复。
            if localUndo, let accountId = accountId, let removal = removal {
                BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
                    let ok = BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry)
                    if ok { _ = BearyTrashSyncStore.removeItem(accountId: accountId, entryId: entryId) }
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self else { return }
                        if ok {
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
                return
            }
            self.restoreDeletedEntryAfterUndo(entryId: entryId)
        }
    }

    /// 乐观删除失败分支（本批 ① 原样抽出）：按原位插回四处行＋
    /// 原有口径 toast；401 走统一登录入口，不在此处另弹登录页。
    func handleDeleteEntryFailure(entry: Entry, removal: OptimisticDeleteRemoval, error: APIError, accountId: Int?) {
        // 在途删除落盘（数据同步审阅 #7）：传输层失败（断网）保留
        // 记录，下次启动续传；其余失败已落定、清记录（行已回滚，
        // 用户在界面可再次确认重删）。
        if case .network = error {
            // 保留记录，等下次启动／回前台续传。
        } else if let accountId = accountId, let entryId = entry.id {
            BearyPendingDelete.clear(entryId: entryId, accountId: accountId)
        }
        // 乐观删除失败回滚（本批 ①）：DELETE 没成功，服务端
        // 没删——把该篇按原位插回四处行（行已不在时才插），
        // 再按原有口径 toast；用户可再次确认重试（在途标记已清）。
        self.restoreEntryAfterDeleteFailed(entry, removal: removal)
        if case .unauthorized = error {
            // 401 走统一登录入口，不在此处另弹登录页、不自动重删：
            // BearyAPI 回包时已触发全局 onUnauthorized（SessionManager
            // 清态 → 容器 toast“请先登录”+ 1.2s 后统一弹登录）；
            // 重新登录后用户须再次确认删除（在途标记已清，确认框可重开）。
            // 例外：回包时仍是登录态（旧账号在途请求的 401 被 epoch
            // 压住全局回调、或用户已重登），全局入口不会再弹，
            // 才落本地 toast 提示重试。
            if SessionManager.shared.isLoggedIn {
                self.showToast(message: NSLocalizedString("trash.toast.delete_failed", comment: ""))
            }
        } else {
            self.showToast(message: NSLocalizedString("trash.toast.delete_failed", comment: ""))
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
        vc.onOpenTag = { [weak self] tag in
            self?.presentTagPage(tag: tag)
        }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        addPageVC(vc, page: .timeline)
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
        ensureProfileVC().view.isHidden = (currentPage != .me)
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
            } else if self.currentPage == .search {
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


    /// 许愿墙页（休眠入口：2026-12-09 Li 定 1.0 不带许愿墙，挪到以后独立模块；
    /// 用户入口已藏——顶栏星星钮与设置页行均已撤；本方法仅供截图测试 test27 与独立模块回来时复用）。
    /// 原生页（2026-12-08 Li 定按 App 干净风做，功能与网页版 1:1；匿名、不走 Plus 门）。
    func presentWishWall() {
        // 远程开关（2026-11-19）：wishwall 关掉时点按只 toast、不跳转。
        if BearyForceUpdateCenter.shared.isFeatureDisabled(.wishwall) {
            showToast(message: NSLocalizedString("common.feature_maintenance", comment: ""))
            return
        }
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
        let colWidth = vc.view.widthAnchor.constraint(equalToConstant: 600)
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
