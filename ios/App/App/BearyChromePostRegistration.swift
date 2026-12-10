import UIKit

// O-2 拆分：注册后资料页与链路收尾（自 SceneDelegate.swift 纯搬移，零行为变化）

extension BearyChromeViewController {

    // MARK: - 注册后资料页与链路收尾（2026-11-26 登录改版，ID 卡链路已删）

    /// 冷启动补触发（veil 完成后，见 viewDidAppear 与 removeLaunchVeil）：
    /// 新注册登录时立 pending，中途被杀则下次冷启动凭它恢复资料页，只弹一次。
    /// 已有 modal 在前时不弹（pending/seen 不动，下次冷启动再试）。
    func maybePresentPendingPostRegistrationOnboarding() {
        guard SessionManager.shared.isLoggedIn else { return }
        guard let userId = SessionManager.shared.currentUser?.id else { return }
        guard presentedViewController == nil else { return }
        // 登录改版（2026-11-26）：资料页优先——登录时立了 pending、中途被杀，
        // 下次冷启动凭它恢复资料页；只弹一次。
        if Self.isProfileSetupPending(userId: userId) && !Self.isProfileSetupSeen(userId: userId) {
            presentProfileSetupAfterRegistration()
            return
        }
        // 链路已走完、但邀请绑定 toast 还没弹（资料页打开时被杀）：补弹一次。
        if let text = UserDefaults.standard.string(forKey: Self.referralToastKey(userId: userId)) {
            UserDefaults.standard.removeObject(forKey: Self.referralToastKey(userId: userId))
            pendingReferralToast = nil
            showToast(message: text)
        }
    }

    /// 注册后资料页（登录改版 2026-11-26）：新注册登录完直接进简单资料页
    /// （头像＋名字＋简介），取代旧的注册后引导＋ID 卡链路。
    /// 只给新注册用户、只弹一次；存完（或未改动）后写 seen、关本页、补弹暂存的
    /// 邀请绑定 toast。冷启动补触发走 maybePresentPendingPostRegistrationOnboarding。
    func presentProfileSetupAfterRegistration() {
        guard SessionManager.shared.isLoggedIn, let userId = SessionManager.shared.currentUser?.id else { return }
        guard !Self.isProfileSetupSeen(userId: userId) else { return }
        guard presentedViewController == nil else { return }
        let vc = BearyProfileSetupViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全页视差过渡（2026-11-30 Li 定所有页都这样改）：与详情页同款
        // EdgeDismiss（进从右滑入、后页左移约 11%＋暗约 4.5%，右滑返回
        // 跟手、过半完成）；此前是系统默认上滑、无左边缘右滑。
        let profileSetupEdgeDismiss = BearyEdgeDismissController()
        profileSetupEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = profileSetupEdgeDismiss
        self.profileSetupEdgeDismiss = profileSetupEdgeDismiss
        vc.onFinished = { [weak self, weak vc] in
            guard let strongSelf = self else { return }
            Self.markProfileSetupSeen(userId: userId)
            vc?.dismiss(animated: BearyMotion.animated(true)) {
                strongSelf.finishPostRegistrationChain()
            }
        }
        topmostViewController().present(vc, animated: BearyMotion.animated(true))
    }

    /// 注册后链路收尾：表单/卡片都关了之后，把暂存的邀请绑定文案 toast 一次。
    func finishPostRegistrationChain() {
        // 内存那份优先；被杀后只剩持久化那份（链路走完才清）。
        var text = pendingReferralToast
        pendingReferralToast = nil
        if text == nil, let userId = SessionManager.shared.currentUser?.id {
            text = UserDefaults.standard.string(forKey: Self.referralToastKey(userId: userId))
        }
        if let userId = SessionManager.shared.currentUser?.id {
            UserDefaults.standard.removeObject(forKey: Self.referralToastKey(userId: userId))
        }
        if let text = text {
            showToast(message: text)
        }
    }

    /// 回收站：全屏 modal，关闭钮由 TrashVC 自带（onClose 设置后才显示）。
    /// Plus 页（设置页 presentPlusPage 同款呈现：窄屏全屏＋左缘右滑、宽屏默认呈现）。
    func presentPlusPage() {
        guard !BearyPlusGate.hidePlusForLaunch else { return }
        let page = BearyPlusPageViewController(isPlus: BearyPlusGate.isRealPlus(user: SessionManager.shared.currentUser))
        if traitCollection.horizontalSizeClass == .compact {
            page.modalPresentationStyle = .fullScreen
            let edgeDismiss = BearyEdgeDismissController()
            edgeDismiss.attach(to: page)
            page.transitioningDelegate = edgeDismiss
            plusPageEdgeDismiss = edgeDismiss
        }
        present(page, animated: BearyMotion.animated(true))
    }

    func presentTrash() {
        let vc = BearyTrashViewController()
        vc.modalPresentationStyle = .fullScreen
        // G1：边缘返回（Li 批准的原生返回口径）：进出动画由 fadeRise 淡入上移
        // 换成 EdgeDismiss 自带的 slide 右滑入。
        let trashEdgeDismiss = BearyEdgeDismissController()
        trashEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = trashEdgeDismiss
        self.trashEdgeDismiss = trashEdgeDismiss
        vc.onClose = { [weak self] in self?.dismiss(animated: BearyMotion.animated(true)) }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        // 恢复成功 toast 的「查看日记」：详情盖在回收站 modal 之上，
        // 关详情后落回回收站（行已移除，位置与返回锚点均不记）。
        vc.onOpenEntry = { [weak self] entryId in self?.gotoEntry(entryId: entryId) }
        // TR-1（收尾）：恢复/彻底删除后刷新时间线与我页。
        vc.onRestored = { [weak self] _ in
            self?.timelineVC?.refreshAfterDetailChange()
            self?.profileVC?.reloadProfile()
        }
        vc.onPurged = { [weak self] _ in
            // B5：彻底删除只影响回收站计数（被删篇早已不在时间线/个人页），
            // 不再整页重拉时间线与个人页；计数已知时时间线本地 -1
            // （回收站钮与快照同步更新），未知时回落原有整页重拉校验。
            if self?.timelineVC?.applyTrashPurged() != true {
                self?.timelineVC?.refreshAfterDetailChange()
                self?.profileVC?.reloadProfile()
            }
        }
        present(vc, animated: BearyMotion.animated(true))
    }

    /// 暗格列表（2026-12-09 暗格；原“已归档”列表改名）：回收站同款全屏 modal +
    /// EdgeDismiss 边缘右滑；进页先走 Face ID 门（App 锁同款，失败走设备密码，
    /// 取消无跳过），验证失败／取消不进页；列表本身读本地、不发网络。
    /// 移出暗格成功后刷新时间线，让该篇重新出现（统计计数不变，不动个人页）。
    /// 行点按开详情走本地 Entry（离线可用）；详情页变化经 onVaultChanged 刷新时间线。
    func presentArchived() {
        BearyDiaryVaultGate.requestAccess { [weak self] granted in
            guard granted, let self = self else { return }
            let vc = BearyArchivedViewController()
            vc.modalPresentationStyle = .fullScreen
            let archivedEdgeDismiss = BearyEdgeDismissController()
            archivedEdgeDismiss.attach(to: vc)
            vc.transitioningDelegate = archivedEdgeDismiss
            self.archivedEdgeDismiss = archivedEdgeDismiss
            vc.onClose = { [weak self] in self?.dismiss(animated: BearyMotion.animated(true)) }
            vc.onUnarchived = { [weak self] _ in
                self?.timelineVC?.refreshAfterDetailChange()
            }
            vc.onOpenEntry = { [weak self] entry in
                _ = self?.presentDetail(entry: entry)
            }
            self.present(vc, animated: BearyMotion.animated(true))
        }
    }

    /// 收藏列表（2026-12-10 Li 定）：回收站同款全屏 modal＋EdgeDismiss
    /// 边缘右滑；不走 Face ID 门；列表本身读本地、不发网络。
    /// 行点按开详情走本地 Entry（离线可用）；详情页变化经
    /// refreshAfterDetailChange 刷新时间线。
    func presentFavorites() {
        let vc = BearyFavoritesViewController()
        vc.modalPresentationStyle = .fullScreen
        let favoritesEdgeDismiss = BearyEdgeDismissController()
        favoritesEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = favoritesEdgeDismiss
        self.favoritesEdgeDismiss = favoritesEdgeDismiss
        vc.onClose = { [weak self] in self?.dismiss(animated: BearyMotion.animated(true)) }
        vc.onOpenEntry = { [weak self] entry in
            _ = self?.presentDetail(entry: entry)
        }
        self.present(vc, animated: BearyMotion.animated(true))
    }

    /// 他人主页入口漏斗（审计 #4：他人主页已删）：本人走 .me，他人走 .user 占位页。
    /// P1-13：目标是本人时不建 modal，改走 .me（网页“自己 @ 链直达换址到
    /// /beary/profile”同口径）；未登录时 currentUser 为 nil，自查恒为假，不影响未登录路径。
    func presentUserProfile(userId: Int) {
        if isSelfUser(userId: userId, handle: nil) { routeToOwnProfile(); return }
        // 他人主页已删（审计 #4）：他人目标一律走 .user 占位页
        // （“用户不存在，请重试”；拉黑用户同样如此，不再单独提示）。
        showPage(.user)
    }

    func presentUserProfile(handle: String) {
        if isSelfUser(userId: nil, handle: handle) { routeToOwnProfile(); return }
        // 他人主页已删（审计 #4）：他人目标一律走 .user 占位页。
        showPage(.user)
    }

    /// P1-13 自查：id 相等即本人；handle 比较去前导 @ 后不区分大小写
    /// （服务端 handle 格式为小写，防御性容忍深链/搜索侧的大小写差异）。
    func isSelfUser(userId: Int?, handle: String?) -> Bool {
        let me = SessionManager.shared.currentUser
        if let userId = userId, let myId = me?.id, userId == myId { return true }
        if let handle = handle, !handle.isEmpty, let myHandle = me?.handle, !myHandle.isEmpty {
            let norm = handle.hasPrefix("@") ? String(handle.dropFirst()) : handle
            return norm.lowercased() == myHandle.lowercased()
        }
        return false
    }

    /// P1-13：本人路由落点——已有 modal 在前时先关再切 .me，否则直接切 .me。
    func routeToOwnProfile() {
        if presentedViewController != nil {
            dismiss(animated: BearyMotion.animated(true)) { [weak self] in self?.showPage(.me) }
        } else {
            showPage(.me)
        }
    }

    /// 第七轮审计 01：标签聚合页统一路由——标签页自成一个全屏 modal nav
    /// （与他人主页 modal 同款：系统导航栏隐藏、自有顶栏、EdgeDismiss 边缘
    /// 右滑 dismiss），详情盖在标签页之上、关闭后回到原标签列表：
    /// 详情由 topmost 弹出（即标签 nav 之上），全程不经过任何 dismiss，
    /// 标签 modal 与其下的主页／广场全程不动。
    /// 广场／「我的」是根容器直属子页、无 UINavigationController，
    /// 旧 openTagPage 的 navigationController?.push 是静默空操作，
    /// 故两处一律走这里，标签页从此处处能打开。
    /// 主页列表直接点卡片仍走主页原有的 dismiss-then-detail（6A 定版），
    /// 不受影响——只有经标签页点卡片才走这里的盖在上面。
    func presentTagPage(tag: String) {
        let page = BearyTagEntriesViewController(tag: tag)
        page.onOpenEntry = { [weak self, weak page] entry in
            self?.openTagEntry(entry, from: page)
        }
        // 卡片菜单接线（2026-12-10 Li 定：所有日记卡片菜单统一）：
        // 编辑／删除走时间线同款容器流程；删除含本页摘行（确认后退场、
        // 失败按原位插回）；置顶／归档成功后页退出时刷新时间线。
        page.onEditEntry = { [weak self] entry in
            self?.presentComposerForEdit(entry: entry)
        }
        page.onDeleteEntry = { [weak self, weak page] entry in
            self?.confirmAndDeleteEntry(entry, listPageRemoval: { page?.removeDeletedEntry(entryId: entry.id ?? "") })
        }
        page.onEntriesChanged = { [weak self] in
            self?.timelineVC?.refreshAfterDetailChange()
        }
        // 标签页内点作者头像：走 SceneDelegate presentUserProfile 漏斗
        // （本人走 .me，他人走 .user 占位页；不留未接线的裸 push）。
        page.onOpenUser = { [weak self] userId in
            // 游客本地日记：作者 id 为游客桶 −1，无个人页可进，直接忽略。
            guard userId > 0 else { return }
            self?.presentUserProfile(userId: userId)
        }
        page.onRequireLogin = { [weak self] in
            self?.presentLoginGate()
        }
        // G1：边缘返回——根页右滑关整个标签 modal；嵌套标签页（栈内第 2 层起）
        // 不走这里（shouldAllow 拦下），由系统导航 pop 手势＋自有顶栏返回钮回上一级。
        let (nav, tagEdgeDismiss) = presentFullscreenNav(root: page, from: topmostViewController()) { edgeDismiss, nav in
            edgeDismiss.shouldAllowInteractiveDismiss = { [weak nav] in
                nav?.viewControllers.count == 1
            }
        }
        page.onBack = { [weak nav] in
            nav?.dismiss(animated: BearyMotion.animated(true))
        }
        self.tagPageEdgeDismiss = tagEdgeDismiss
    }

    /// 标签页内点卡片进详情：先把本页记为详情返回锚点的来源（嵌套标签页
    /// 以点按时最上层那页为准），再走 gotoEntryImmediately（source: .tag）。
    func openTagEntry(_ entry: Entry, from page: BearyTagEntriesViewController?) {
        detailReturnTagPage = page
        gotoEntryImmediately(entry: entry, source: .tag)
    }

    /// 合集页（标签页同款全屏 nav modal）：根页是合集（日记本＋日常笺），
    /// 点本在同 nav 内 push 本内日记列表，点标签行 push 标签聚合页、再 push
    /// 单标签页；本内卡片进详情不记返回锚点（source nil）——列表本身不重拉，
    /// 关详情后原位不动。
    func presentCollections() {
        let page = BearyCollectionsViewController()
        let (nav, collectionsEdgeDismiss) = presentFullscreenNav(root: page, from: topmostViewController()) { edgeDismiss, nav in
            edgeDismiss.shouldAllowInteractiveDismiss = { [weak nav] in
                nav?.viewControllers.count == 1
            }
        }
        page.onBack = { [weak nav] in
            nav?.dismiss(animated: BearyMotion.animated(true))
        }
        page.onOpenBook = { [weak self, weak nav] filter in
            guard let self = self, let nav = nav else { return }
            let entriesPage = BearyDiaryBookEntriesViewController(filter: filter)
            entriesPage.onOpenEntry = { [weak self] entry in
                self?.gotoEntryImmediately(entry: entry)
            }
            entriesPage.onOpenEntryById = { [weak self] entryId in
                self?.gotoEntry(entryId: entryId)
            }
            // 卡片菜单接线（2026-12-10 Li 定：所有日记卡片菜单统一）：
            // 编辑／删除走时间线同款容器流程；删除含本页摘行；置顶／归档
            // 成功后页退出时刷新时间线。
            entriesPage.onEditEntry = { [weak self] entry in
                self?.presentComposerForEdit(entry: entry)
            }
            entriesPage.onDeleteEntry = { [weak self, weak entriesPage] entry in
                self?.confirmAndDeleteEntry(entry, listPageRemoval: { entriesPage?.removeDeletedEntry(entryId: entry.id ?? "") })
            }
            entriesPage.onEntriesChanged = { [weak self] in
                self?.timelineVC?.refreshAfterDetailChange()
            }
            entriesPage.onBack = { [weak nav] in
                nav?.popViewController(animated: true)
            }
            nav.pushViewController(entriesPage, animated: BearyMotion.animated(true))
        }
        page.onOpenTagList = { [weak self, weak nav] in
            guard let self = self, let nav = nav else { return }
            let listPage = BearyTagListViewController()
            listPage.onBack = { [weak nav] in
                nav?.popViewController(animated: true)
            }
            listPage.onOpenTag = { [weak self, weak nav] tag in
                guard let self = self, let nav = nav else { return }
                let tagPage = BearyTagEntriesViewController(tag: tag)
                tagPage.onOpenEntry = { [weak self, weak tagPage] entry in
                    self?.openTagEntry(entry, from: tagPage)
                }
                // 卡片菜单接线（2026-12-10 Li 定：所有日记卡片菜单统一）：
                // 编辑／删除走时间线同款容器流程；删除含本页摘行；置顶／归档
                // 成功后页退出时刷新时间线。
                tagPage.onEditEntry = { [weak self] entry in
                    self?.presentComposerForEdit(entry: entry)
                }
                tagPage.onDeleteEntry = { [weak self, weak tagPage] entry in
                    self?.confirmAndDeleteEntry(entry, listPageRemoval: { tagPage?.removeDeletedEntry(entryId: entry.id ?? "") })
                }
                tagPage.onEntriesChanged = { [weak self] in
                    self?.timelineVC?.refreshAfterDetailChange()
                }
                // 标签页内点作者头像：走 SceneDelegate presentUserProfile 漏斗
                // （本人走 .me，他人走 .user 占位页；不留未接线的裸 push）。
                tagPage.onOpenUser = { [weak self] userId in
                    // 游客本地日记：作者 id 为游客桶 −1，无个人页可进，直接忽略。
                    guard userId > 0 else { return }
                    self?.presentUserProfile(userId: userId)
                }
                tagPage.onRequireLogin = { [weak self] in
                    self?.presentLoginGate()
                }
                tagPage.onBack = { [weak nav] in
                    nav?.popViewController(animated: true)
                }
                nav.pushViewController(tagPage, animated: BearyMotion.animated(true))
            }
            nav.pushViewController(listPage, animated: BearyMotion.animated(true))
        }
        self.collectionsEdgeDismiss = collectionsEdgeDismiss
    }

    func captureDetailFetchRequest(entryId: String) -> DetailFetchRequest {
        DetailFetchRequest(
            entryId: entryId,
            accountId: BearyAPI.shared.authAccountId,
            epoch: BearyAPI.shared.authEpoch,
            bucket: BearyDetailCache.bucket()
        )
    }

    /// 发起会话仍是当前会话：代次与账号均未变，且与 SessionManager 当前
    /// 用户一致（未登录时 nil == nil；快照恢复的账号同样经 authAccountId 对齐）。
    func isStillSameDetailSession(_ request: DetailFetchRequest) -> Bool {
        request.epoch == BearyAPI.shared.authEpoch
            && request.accountId == BearyAPI.shared.authAccountId
            && request.accountId == SessionManager.shared.currentUser?.id
    }

    /// 作者判定：authorId 在时以它为准；isMine 只在同一已验证会话且缺
    /// 作者 ID 时兜底——旧会话的 isMine=true 绝不能给新账号放行私密篇。
    /// 调用方须先验过 isStillSameDetailSession，viewerId 传发起时账号。
    func isAuthorOfEntry(_ entry: Entry, viewerId: Int?) -> Bool {
        if let authorId = entry.authorId {
            return viewerId != nil && authorId == viewerId
        }
        return entry.isMine == true
    }
}
