import UIKit

@MainActor
final class BearyTodayPaperMotion: NSObject {
    typealias Source = @MainActor (UIWindow, Bool) -> CGRect?
    private weak var composer: BearyComposerViewController?
    private let source: Source
    private weak var sheet: UIView?
    private weak var flightWindow: UIWindow?
    private var cover: UIView?
    private var link: CADisplayLink?
    private var started: CFTimeInterval = 0
    private var originalBounds = CGRect.zero
    private var originalCenter = CGPoint.zero
    private var originalWindowBounds = CGRect.zero
    private var origin = CGRect.zero
    private var folded = CGAffineTransform.identity
    private var closing = false
    private var published = false
    private var completion: ((Bool) -> Void)?

    init(composer: BearyComposerViewController, source: @escaping Source) {
        self.composer = composer
        self.source = source
        super.init()
    }

    func open() {
        begin(closing: false, published: false, completion: nil)
    }

    func close(published: Bool, completion: @escaping (Bool) -> Void) {
        if link != nil {
            if closing { return }
            finish(false)
        }
        begin(closing: true, published: published, completion: completion)
    }

    private func begin(closing: Bool, published: Bool, completion: ((Bool) -> Void)?) {
        guard let composer, composer.presentingViewController != nil,
              !composer.isBeingDismissed, !composer.isBeingPresented,
              composer.presentedViewController == nil,
              composer.modalPresentationStyle == .pageSheet,
              let view = composer.presentationController?.presentedView,
              let parent = view.superview, let window = view.window,
              view.transform.isIdentity, !view.isHidden, view.alpha == 1,
              view.bounds.width > 0, view.bounds.height > 0,
              let frame = source(window, published) else { completion?(false); return }
        let rect = parent.convert(frame, from: nil)
        let angle = -CGFloat.pi * 1.2 / 180
        let cosine = cos(angle), sine = abs(sin(angle))
        let determinant = cosine * cosine - sine * sine
        let width = (rect.width * cosine - rect.height * sine) / determinant
        let height = (rect.height * cosine - rect.width * sine) / determinant
        guard width > 0, height > 0, width <= view.bounds.width,
              height < view.bounds.height, window.bounds.contains(frame) else { completion?(false); return }
        self.sheet = view
        self.flightWindow = window
        self.originalBounds = view.bounds
        self.originalCenter = view.center
        self.originalWindowBounds = window.bounds
        self.origin = frame
        self.closing = closing
        self.published = published
        self.completion = completion
        folded = CGAffineTransform(translationX: rect.midX - view.center.x, y: rect.midY - view.center.y)
            .rotated(by: angle).scaledBy(x: width / view.bounds.width, y: height / view.bounds.height)
        let surface = UIView(frame: view.bounds)
        surface.backgroundColor = composer.view.backgroundColor ?? BearyColors.bg
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        surface.accessibilityElementsHidden = true
        view.addSubview(surface)
        cover = surface
        started = CACurrentMediaTime()
        apply(0)
        NotificationCenter.default.addObserver(self, selector: #selector(interrupt), name: UIApplication.willResignActiveNotification, object: nil)
        let ticker = CADisplayLink(target: self, selector: #selector(tick))
        link = ticker
        ticker.add(to: .main, forMode: .common)
    }

    @objc private func interrupt() { finish(false) }

    @objc private func tick() {
        guard let composer, let sheet, let window = flightWindow,
              sheet.window === window, sheet.bounds == originalBounds,
              sheet.center == originalCenter, window.bounds == originalWindowBounds,
              composer.presentingViewController != nil, composer.presentedViewController == nil,
              !composer.isBeingDismissed, source(window, published) == origin else { finish(false); return }
        let progress = min(1, max(0, (CACurrentMediaTime() - started) / (closing ? 0.590 : 0.465)))
        apply(CGFloat(progress))
        if progress >= 1 { finish(true) }
    }

    private func apply(_ progress: CGFloat) {
        let eased = progress * progress * (3 - 2 * progress)
        let amount = closing ? eased : 1 - eased
        let t = folded
        UIView.performWithoutAnimation {
            sheet?.transform = CGAffineTransform(a: 1 + (t.a - 1) * amount, b: t.b * amount,
                c: t.c * amount, d: 1 + (t.d - 1) * amount, tx: t.tx * amount, ty: t.ty * amount)
            cover?.alpha = closing ? 1 : min(1, amount * 4)
        }
    }

    private func finish(_ completed: Bool) {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        NotificationCenter.default.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        let callback = completion
        completion = nil
        let didFold = completed && closing
        if didFold { callback?(true) }
        UIView.performWithoutAnimation {
            sheet?.transform = .identity
            cover?.removeFromSuperview()
        }
        cover = nil
        sheet = nil
        flightWindow = nil
        closing = false
        if !didFold { callback?(false) }
    }
}

// O-2 拆分：6A gotoEntry（自 SceneDelegate.swift 纯搬移，零行为变化）

extension BearyChromeViewController {

    // MARK: - 6A gotoEntry（卡片点开的唯一落点）
    /// 2026-10-29 第 17 项：卡片点按即时呈现——用卡片已有数据（作者、正文、
    /// 图片、计数）先渲染详情页，后台静默拉取最新数据补齐（回应、计数对齐），
    /// 数据到了只更新变化处（detail.update(with:)）、不重播已有元素动效、
    /// 不闪 skeleton；2026-11-05 Li 定推翻 2026-10-29 失败口径：弱网/失败时
    /// 保留卡片旧内容＋轻提示（showFetchFailed）。
    /// 后台可见性门（与 routeFetchedEntry 同口径）：回包为私密非作者时切详情
    /// 私密占位（不带标题/封面/时间/作者名）；公开但定不出作者时保持卡片页
    /// （不比旧“不存在”toast 更差，且不丢用户刚点开的内容）。
    /// id-only 入口（消息/深链/引用卡）无卡片数据，走缓存优先的
    /// gotoEntry(entryId:)（有快照先开页、无快照才 fetch-first）；搜索结果行
    /// 手头已有整条 Entry，直接走本函数；旧 fetch-first 的 gotoEntry(entry:)
    /// 已随本项退役。
    /// 卡片点开的唯一落点——日记上锁门（2026-12-11）：已上锁的篇先过 Face ID，
    /// 通过才进详情；取消／失败留在原页、不跳页。每次点开都验，不做会话内免验。
    /// 锁态以本机日文件为准（BearyDiaryLock.isLocked），不只信传入的 flag。
    func gotoEntryImmediately(entry: Entry, skipSupplement: Bool = false, source: DetailReturnSource? = nil, todaySource: BearyToday.DetailSource? = nil) {
        // 隐私 c（2026-12-20）：暗格篇直达先过暗格门（深链／引用／
        // 搜索等一切经此入口的落点），验证前不建详情、不预载计数／
        // 缩略图；失败／取消回首页。已解锁宽限内免验，与手动进暗格
        // 同口径（BearyDiaryVaultGate 共用）。暗格列表行点按走
        // presentDetail 直达、不经此处，不二次验证。暗格＋上锁同篇
        // 只验一次（与手动进列表再点详情同口径），验过直进本体。
        if BearyDiaryVaultGate.isArchived(entry: entry) {
            BearyDiaryVaultGate.requestAccess { [weak self] granted in
                guard let self = self else { return }
                guard granted else {
                    self.showPage(.timeline)
                    return
                }
                self.gotoEntryImmediatelyVerified(entry: entry, skipSupplement: skipSupplement, source: source, todaySource: todaySource)
            }
            return
        }
        // 点上锁卡片首次只验锁并原地揭示；再次点按才开详情。
        // 深链和引用没有可供再次点按的来源，仍在验证成功后直接打开。
        BearyDiaryLock.openAfterVerification(entry: entry) { [weak self] in
            self?.gotoEntryImmediatelyVerified(entry: entry, skipSupplement: skipSupplement, source: source, todaySource: todaySource)
        }
    }

    /// gotoEntryImmediately 本体（验锁后的落点；原函数体一字不动）。
    private func gotoEntryImmediatelyVerified(entry: Entry, skipSupplement: Bool = false, source: DetailReturnSource? = nil, todaySource: BearyToday.DetailSource? = nil) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // R22-A1：发起时固定账号、会话代次与日记 ID，回包逐一复核。
        let request = captureDetailFetchRequest(entryId: entryId)
        if skipSupplement {
            // 提速：调用方刚为可见性校验拉过同一单篇，详情直接用这份新鲜数据渲染，
            // 不再后台补拉一次（计数 / 回应无需再等一次往返对齐）。
            guard presentDetail(entry: entry, source: source, todaySource: todaySource) != nil else { return }
            return
        }
        // 本地优先（2026-12-13 紧急修复）：本机日文件有这篇即以本地
        // 为准，不发服务端补拉——本地独有／同步篇服务端可能没有此
        // id，补拉 404 此前会把全文撤成「这篇日记现在看不到了」。
        // 传入的是占位摘要时换日文件全文渲染；传入全文时原样渲染，
        // 不丢在途乐观态（回应／置顶等内存新值）。
        if BearyDetailViewController.hasLocalAuthority(entry) {
            var localEntry = entry
            if entry.placeholder == true,
               let stored = BearyDetailViewController.localStoredEntry(id: entryId, createdAt: entry.createdAt, tzName: entry.tzName, authorId: entry.authorId) {
                localEntry = stored
                localEntry.placeholder = false
            }
            _ = presentDetail(entry: localEntry, source: source, todaySource: todaySource)
            return
        }
        guard let detail = presentDetail(entry: entry, source: source, todaySource: todaySource) else { return }
        // B3：发补拉时记下各互动字段当前值；回包合并时只合并期间没有变化的字段。
        let supplementBaseline = detail.captureSupplementBaseline()
        BearyAPI.shared.fetchEntry(id: entryId) { [weak self, weak detail] result in
            DispatchQueue.main.async {
                guard let self = self, let detail = detail else { return }
                // R22-A1：慢网切号后旧账号回包直接丢弃——失败态也不 toast，
                // 不更新、不写快照，卡片旧内容原样保留。
                guard self.isStillSameDetailSession(request) else { return }
                switch result {
                case .failure(let error):
                    // B1：明确无权限/找不到即撤下全文；弱网等失败保留卡片旧内容＋轻提示。
                    if BearyDetailViewController.isExplicitlyGone(error) {
                        detail.showBecameInvisible()
                    } else {
                        detail.showFetchFailed()
                    }
                    return
                case .success(let fetched):
                    guard fetched.id == request.entryId else { return }
                    // B1：与手动重试同一裁决（见 BearyDetailViewController.decideFetchedDetail）。
                    BearyDetailViewController.decideFetchedDetail(fetched) { [weak self, weak detail] decision in
                        guard let self = self, let detail = detail else { return }
                        // R22-A1：互关校验回包同样复核会话与日记 ID，旧会话的
                        // 互关结论不得把旧篇放进新账号页面。
                        guard fetched.id == request.entryId, self.isStillSameDetailSession(request) else { return }
                        switch decision {
                        case .show(let updatedEntry, let isMutualFriend):
                            detail.noteMutualFriend(isMutualFriend, forEntryId: updatedEntry.id)
                            detail.update(with: updatedEntry, baseline: supplementBaseline)
                        case .showPlaceholder(let placeholderEntry):
                            detail.update(with: placeholderEntry, baseline: supplementBaseline)
                        case .keepContent:
                            // 公开但定不出作者：保持卡片页（不更新、不 toast）。
                            break
                        }
                    }
                }
            }
        }
    }

    /// The only new action is a known local locked quote. Use the existing
    /// diary lock gate and re-read the primary after verification; no detail
    /// cache, server fallback or placeholder text is ever opened.
    func openVerifiedLockedQuote(id: String, detail: BearyDetailViewController? = nil,
                                 stillCurrent: @escaping () -> Bool) {
        guard !id.isEmpty, SceneDelegate.chrome === self, stillCurrent(),
              !BearyAppLockManager.shared.isLocked, view.window != nil else { return }
        let owner = BearyBookmarkStore.currentOwner()
        let page = currentPage
        let originRowOwner = BearyPeoplePublicationFence.shared.rowOwnerGeneration
        let originPresenter = topmostViewController()
        let splitSource = detail != nil && splitDetailVC === detail
        let modalSource = detail?.presentingViewController
        guard let clear = BearyLocalClearDurableState.captureLocalMutation(),
              let originProof = BearyEntrySyncStore.RowSnapshot.capture() else { return }
        let valid = { [weak self] in
            guard let self else { return false }
            return SceneDelegate.chrome === self && self.currentPage == page
                && self.view.window != nil && owner == BearyBookmarkStore.currentOwner()
                && originRowOwner == BearyPeoplePublicationFence.shared.rowOwnerGeneration
                && originProof.current()
                && BearyLocalClearDurableState.acceptsLocalMutation(clear)
                && !BearyAppLockManager.shared.isLocked
        }
        BearyQuoteLocalResolver.resolveLockedForOpen(quoteId: id) { [weak self, weak detail] row, authority in
            guard let self, valid(), stillCurrent(), self.topmostViewController() === originPresenter,
                  let row, authority?.current() == true else { return }
            // Do not dismiss the source or render a target on cancellation.
            BearyDiaryLock.openAfterVerification(entry: row) { [weak self, weak detail] in
                guard let self, valid(), stillCurrent(), self.topmostViewController() === originPresenter,
                      BearyDiaryLock.isRevealed(entry: row) else { return }
                BearyQuoteLocalResolver.resolveLockedForOpen(quoteId: id) { [weak self, weak detail] fresh, freshAuthority in
                    guard let self, valid(), stillCurrent(), self.topmostViewController() === originPresenter,
                          let fresh, let freshAuthority, freshAuthority.current(), fresh.faceLockedAt == row.faceLockedAt,
                          BearyDiaryLock.isRevealed(entry: fresh) else { return }
                    let open = { [weak self] in
                        guard let self, valid(), freshAuthority.current(),
                              BearyDiaryLock.isRevealed(entry: fresh) else { return }
                        let currentPresenter = self.topmostViewController()
                        guard currentPresenter === (splitSource ? self : (modalSource ?? originPresenter)) else { return }
                        // Original entry path rechecks the existing diary-lock
                        // gate. skipSupplement forbids a remote replacement.
                        self.gotoEntryImmediately(entry: fresh, skipSupplement: true)
                    }
                    if let detail {
                        if self.splitDetailVC === detail {
                            self.closeSplitDetail()
                            open()
                        } else {
                            guard self.topmostViewController() === detail else { return }
                            detail.dismiss(animated: BearyMotion.animated(true), completion: open)
                        }
                    } else {
                        open()
                    }
                }
            }
        }
    }

    /// 只有 id 时（消息/深链/引用卡等无整条 Entry 的入口）：先读磁盘快照，
    /// 有快照即走 gotoEntryImmediately 同款链路先开页、后台补齐；无快照才
    /// 走 fetch-first（先拉单篇，再走同一可见性门；拉不到时 toast，不跳页）。
    /// 快照读盘回调已在主线程（见 BearyDetailCache.load），命中时不弹「正在打开…」。
    func gotoEntry(entryId: String, source: DetailReturnSource? = nil) {
        guard !entryId.isEmpty else { return }
        // R22-A1：发起时固定账号、会话代次、日记 ID 与快照桶，回包逐一复核。
        let request = captureDetailFetchRequest(entryId: entryId)
        // 本地优先（2026-12-13）：本机日文件有这篇直接开详情（仍走
        // 上锁门），不问服务端——本地独有／同步篇服务端可能没有此
        // id，fetch-first 只会 404 报不存在。查不到才走快照／服务端。
        if let stored = BearyDetailViewController.localStoredEntry(id: entryId) {
            gotoEntryImmediately(entry: stored, source: source)
            return
        }
        // 缓存优先：磁盘快照先开页、后台补齐；无快照才 fetch-first。
        BearyDetailCache.load(bucket: request.bucket, entryId: entryId) { [weak self] snap in
            guard let self = self else { return }
            // R22-A1：读盘回包展示前同样复核会话——慢网切号后旧桶快照不得进新账号页面。
            guard self.isStillSameDetailSession(request) else { return }
            if let cached = snap?.entry, cached.id == entryId {
                self.gotoEntryImmediately(entry: cached, source: source)
                return
            }
            self.fetchFirstEntry(entryId: entryId, request: request, source: source)
        }
    }

    /// fetch-first 兜底（无快照时）：先拉单篇，再走同一可见性门；
    /// 拉不到时按错分流：已删/无权报不存在 toast，临时故障（5xx 等）报网络不顺 toast，
    /// 不跳页；网络失败时再试一次快照。
    func fetchFirstEntry(entryId: String, request: DetailFetchRequest, source: DetailReturnSource? = nil) {
        showToast(message: NSLocalizedString("common.opening", comment: ""))
        BearyAPI.shared.fetchEntry(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // R22-A1：切号后旧请求整单丢弃——不路由、不读快照、不 toast。
                guard self.isStillSameDetailSession(request) else { return }
                switch result {
                case .success(let fetched):
                    self.routeFetchedEntry(fetched, request: request, source: source)
                case .failure(let apiError):
                    if case .network = apiError {
                        // 网络失败：先试磁盘快照（看过的旧正文先显），无快照才 toast。
                        // 桶用发起时钉住的桶，不按回包时当前账号取桶。
                        BearyDetailCache.load(bucket: request.bucket, entryId: entryId) { [weak self] snap in
                            guard let self = self else { return }
                            // R22-A1：磁盘回包展示前同样复核会话——慢网切号后
                            // 旧桶快照不得进新账号页面。
                            guard isStillSameDetailSession(request) else { return }
                            if let cached = snap?.entry {
                                self.routeFetchedEntry(cached, request: request, source: source)
                            } else {
                                self.showToast(message: NSLocalizedString("common.network_unstable", comment: ""))
                            }
                        }
                    } else if BearyDetailViewController.isExplicitlyGone(apiError) {
                        // 服务端明确确认内容不存在（404／无权限）才报删除——与
                        // gotoEntryImmediately 补拉／retryFetchDetail 同一分流。
                        self.showToast(message: NSLocalizedString("diary.not_found_or_deleted", comment: ""))
                    } else {
                        // 临时故障（5xx 等）：服务端未确认内容不存在，不报"不存在"；
                        // 该入口无行可标重试，给中性提示、用户可再点一次。
                        self.showToast(message: NSLocalizedString("common.network_unstable", comment: ""))
                    }
                }
            }
        }
    }

    /// fetch 后的统一路由（可见性门）：作者判定优先 authorId，缺失时回退 isMine。
    /// 2026-10-28 详情页批：全部入口进详情（替代现行定位＋高亮）；私密非作者进
    /// 详情私密占位（原 presentPrivatePlaceholder 子页随之停用）。
    /// R22-A1：request 为发起时钉住的身份——日记 ID 与会话任一失配即静默丢弃
    /// （不 toast：用户可能已切号，旧请求的“不存在”提示不属于新账号）；
    /// authorId 在时以它为准，isMine 只在同一已验证会话且缺作者 ID 时兜底。
    /// fetch 后的统一路由——日记上锁门（2026-12-11）：服务端回包没有 faceLocked
    /// 列，锁态只看本机日文件；已上锁先过 Face ID，通过才走可见性门进详情。
    func routeFetchedEntry(_ fetched: Entry, request: DetailFetchRequest, source: DetailReturnSource? = nil) {
        // 隐私 c：fetch-first 回包为暗格篇（本机标记或回包标记）先过
        // 暗格门，失败／取消回首页，不进可见性门、不渲染计数／缩略图。
        if BearyDiaryVaultGate.isArchived(entry: fetched) {
            BearyDiaryVaultGate.requestAccess { [weak self] granted in
                guard let self = self else { return }
                guard granted else {
                    self.showPage(.timeline)
                    return
                }
                self.routeFetchedEntryVerified(fetched, request: request, source: source)
            }
            return
        }
        BearyDiaryLock.openAfterVerification(entry: fetched) { [weak self] in
            self?.routeFetchedEntryVerified(fetched, request: request, source: source)
        }
    }

    /// routeFetchedEntry 本体（验锁后的落点；原函数体一字不动）。
    private func routeFetchedEntryVerified(_ fetched: Entry, request: DetailFetchRequest, source: DetailReturnSource? = nil) {
        guard let entryId = fetched.id, !entryId.isEmpty else {
            showToast(message: NSLocalizedString("diary.not_found_or_deleted", comment: ""))
            return
        }
        guard fetched.id == request.entryId, isStillSameDetailSession(request) else { return }
        let viewerIsAuthor = isAuthorOfEntry(fetched, viewerId: request.accountId)
        if viewerIsAuthor {
            presentDetail(entry: fetched, source: source)
            return
        }
        // 审计 2026-11-02 第十节：详情门判定——作者本人全见、有效公开全见、
        // 私密占位；服务端视角改写口径须抓包核对（见 PR 未做项）。
        if fetched.isPublic == true, fetched.authorId != nil {
            presentDetail(entry: fetched, source: source)
            return
        }
        // 服务端已占位化的 payload 直接进占位（不再为仅好友占位体多拉一次 state）。
        if fetched.placeholder == true {
            presentDetail(entry: fetched, source: source)
            return
        }
        if fetched.isPublic == true {
            // 公开但定不出作者：无法署名作者行，按不存在处理（不递归）。
            // （含 stored 公开但已过期且定不出作者的篇：有效态为私密，同样不存在处理。）
            showToast(message: NSLocalizedString("diary.not_found_or_deleted", comment: ""))
            return
        }
        // 非占位 payload 的私密非作者篇：同样进详情占位（详情只认 placeholder 显占位；
        // 正常私密 payload 在此分支外已由服务端占位化，此处为防御性兜底）。
        var placeholderEntry = fetched
        placeholderEntry.placeholder = true
        presentDetail(entry: placeholderEntry, source: source)
    }

    /// 日记详情页（2026-10-28 v5 mock 定版）：全屏 EdgeDismiss 模态；回调接线：
    /// 关闭后只恢复来源列表在打开时记下的视口位置（其余列表不动、已可见的行不动）；
    /// 编辑／删除先关详情再走既有流程；作者／引用点按先关详情再路由（防 modal 叠 modal）；
    /// 可见性与互动变化同步各列表。

    // MARK: - iPad/Duo 两栏右栏（2026-12-20 Li 定左 380）

    /// 右栏内嵌：child 贴左栏右缘吃余宽通高；详情/编辑器自身的
    /// 600 内容列逻辑按右栏宽（≥821）自动居中，不另定宽。
    /// 栏层（顶栏/底栏/＋/分界线）保持在上，右栏内容不盖左栏 chrome。
    func embedInSplitPane(_ vc: UIViewController) {
        splitPaneOriginPage = currentPage
        addChild(vc)
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(vc.view)
        NSLayoutConstraint.activate([
            vc.view.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearyDesktop.splitListWidth),
            vc.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            vc.view.topAnchor.constraint(equalTo: view.topAnchor),
            vc.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        vc.didMove(toParent: self)
        bringChromeToFront()
        if let divider = splitDividerView { view.bringSubviewToFront(divider) }
    }

    func removeFromSplitPane(_ vc: UIViewController) {
        vc.willMove(toParent: nil)
        vc.view.removeFromSuperview()
        vc.removeFromParent()
    }

    /// Existing navigation is the original share-intent retirement boundary.
    func retireShareNavigationOrigin() {
        let source = topmostViewController()
        if source === self {
            if currentPage == .timeline { BearyShareImageOptionsViewController.retireHost(timelineVC) }
            BearyShareImageOptionsViewController.retireHost(splitDetailVC)
        } else {
            BearyShareImageOptionsViewController.retireHost((source as? UINavigationController)?.topViewController ?? source)
        }
    }

    /// 关右栏详情并上报 onDismissed（modal 时由 viewDidDisappear
    /// isBeingDismissed 触发，内嵌摘除不走那条，须手动同口径上报）。
    func closeSplitDetail() {
        guard let detail = splitDetailVC else { return }
        BearyShareImageOptionsViewController.retireHost(detail)
        splitDetailVC = nil
        if splitComposerVC == nil { splitPaneOriginPage = nil }
        detail.onCloseRequest = nil
        removeFromSplitPane(detail)
        if let entryId = detail.entry.id, !entryId.isEmpty {
            detail.onDismissed?(entryId)
        }
    }

    /// 关右栏编辑器后重算布局（变窄期间靠编辑器保持的两栏在此收起）。
    func closeSplitComposer() {
        guard let composer = splitComposerVC else { return }
        splitComposerVC = nil
        splitPaneOriginPage = nil
        composer.onCloseRequest = nil
        removeFromSplitPane(composer)
        updateDesktopLayout()
        SceneDelegate.composerClosedForLanguageRefresh()
    }

    /// P1-5（2026-12-20 iPad 分栏审计）：modal 盖着时详情／编辑器
    /// 不许嵌进 modal 下面的右栏——嵌了像没反应，关掉 modal 又突然
    /// 冒出来。presented 为 nil 才嵌右栏，否则一律走 modal 呈现
    /// （presentDetail／presentComposerForEdit 原走 topmost，
    /// presentComposer 本次一并改 topmost，见该处）。单栏／iPhone
    /// splitActive 恒 false，本门不改变原 modal 路径。
    var canEmbedInSplitPane: Bool {
        splitActive && presentedViewController == nil
    }

    // MARK: - P1-7 右栏保活（变窄／切页不销毁）

    /// 切离时间线页：右栏详情／编辑器只藏不摘（child 与状态原样
    /// 保活），回时间线由 restoreSplitPaneOnTimelineReturn 恢复；
    /// 不再切过去就销毁。编辑器正常切页被 showPage 拦截（带反馈），
    /// 这里藏编辑器只是其他路径改页时的兜底。
    func parkSplitPane() {
        BearyShareImageOptionsViewController.retireHost(splitDetailVC)
        splitDetailVC?.view.isHidden = true
        splitComposerVC?.view.isHidden = true
        splitComposerVC?.setHandoffPaneParked(true)
    }

    /// 回到时间线页：仍是分栏态直接亮回右栏；已变窄成单栏则把
    /// 保活的详情／编辑器升为全屏 modal（内容不丢），而不是静默
    /// 销毁或留一块隐藏的 child 压在单栏下面。showPage 切页后调。
    func restoreSplitPaneOnTimelineReturn() {
        guard currentPage == splitPaneOriginPage else { return }
        if splitActive {
            splitDetailVC?.view.isHidden = false
            splitComposerVC?.view.isHidden = false
            splitComposerVC?.setHandoffPaneParked(false)
        } else if splitDetailVC != nil || splitComposerVC != nil {
            promoteSplitPaneToModal()
        }
    }

    /// 布局变化后右栏去向的唯一裁决（SceneDelegate 的
    /// updateDesktopLayout 在 splitActive 定版后无条件调本函数，
    /// 替代旧的「!wantSplit 就 closeSplitDetail」）：
    /// 分栏且在时间线 → 亮回；不在时间线 → 藏起保活；
    /// 在时间线但已变窄 → 升 modal。编辑器不再靠
    /// wantSplit 恒真硬撑无下限，变窄同样升 modal 全宽。
    /// 幂等：无右栏、或已在目标态时重复调无副作用。
    func reconcileSplitPaneAfterLayoutChange() {
        guard splitDetailVC != nil || splitComposerVC != nil else { return }
        if currentPage != splitPaneOriginPage {
            parkSplitPane()
        } else if splitActive {
            splitDetailVC?.view.isHidden = false
            splitComposerVC?.view.isHidden = false
            splitComposerVC?.setHandoffPaneParked(false)
        } else {
            promoteSplitPaneToModal()
        }
    }

    /// 右栏详情／编辑器升全屏 modal 保活（同一实例，滚动位／
    /// 未保存内容／回调全保留；onCloseRequest 清掉后 dismiss 回
    /// 系统 modal 路，详情 onDismissed 由 viewDidDisappear 的
    /// isBeingDismissed 照常上报，与单栏关闭同口径）。
    /// 升 modal 延到下一 runloop：本函数会被 viewDidLayoutSubviews
    /// 里的 updateDesktopLayout 调到，布局回调里直接 present 会撞
    /// appearance 不平衡；延一拍后先复核——宽度已弹回分栏就留在
    /// 右栏不升，用户已切走就藏起保活不弹到别的页上，右栏已被
    /// 关掉／换掉就放弃。重复调安全（复核 split 引用认领）。
    func promoteSplitPaneToModal() {
        if let detail = splitDetailVC {
            schedulePromoteSplitPaneToModal(detail, isCurrent: { [weak self] in
                self?.splitDetailVC === detail
            }, detach: { [weak self] in
                self?.splitDetailVC = nil
                detail.onCloseRequest = nil
            })
        } else if let composer = splitComposerVC {
            schedulePromoteSplitPaneToModal(composer, isCurrent: { [weak self] in
                self?.splitComposerVC === composer
            }, detach: { [weak self] in
                self?.splitComposerVC = nil
                composer.onCloseRequest = nil
            })
        }
    }

    private func schedulePromoteSplitPaneToModal(
        _ vc: UIViewController,
        isCurrent: @escaping () -> Bool,
        detach: @escaping () -> Void
    ) {
        DispatchQueue.main.async { [weak self, weak vc] in
            guard let self = self, let vc = vc, isCurrent() else { return }
            if self.currentPage != .timeline {
                BearyShareImageOptionsViewController.retireHost(vc)
                vc.view.isHidden = true
                (vc as? BearyComposerViewController)?.setHandoffPaneParked(true)
                return
            }
            if self.splitActive && self.presentedViewController == nil {
                vc.view.isHidden = false
                (vc as? BearyComposerViewController)?.setHandoffPaneParked(false)
                return
            }
            detach()
            self.removeFromSplitPane(vc)
            vc.view.isHidden = false
            vc.view.alpha = 1
            // 抽屉位移是 child 时 applyChromeContentTransforms 写的
            // transform，升 modal 前归位，免得全屏页带着右移落位。
            vc.view.transform = .identity
            self.clearSplitDrawerMask(vc.view)
            // 无动画落位：变窄是布局切换不是进页，不重播视差滑入；
            // 其上有 modal 时叠在最上层，不埋进 modal 下面。
            self.topmostViewController().present(vc, animated: false)
        }
    }

    /// 摘掉抽屉给 child 挂的左缘轮廓遮罩（BearyChromeDrawer 的
    /// applyDrawerContentCorner，mask 名 bearyDrawerHomeMask）：
    /// 遮罩路径按内嵌时 origin（左栏右缘）算，升 modal 全宽后
    /// 不摘会把右半截裁掉。自有遮罩只摘挂在其 mask 上的抽屉层，
    /// 不动页面自己的遮罩。
    private func clearSplitDrawerMask(_ view: UIView) {
        if view.layer.mask?.name == "bearyDrawerHomeMask" {
            view.layer.mask = nil
        } else if view.layer.mask?.mask?.name == "bearyDrawerHomeMask" {
            view.layer.mask?.mask = nil
        }
    }

    @discardableResult
    func presentDetail(entry: Entry, source: DetailReturnSource? = nil,
                       todaySource: BearyToday.DetailSource? = nil) -> BearyDetailViewController? {
        if let todaySource {
            guard source == nil, currentPage == .today, todaySource.current() else { return nil }
            BearyShareImageOptionsViewController.retireHost(todayVC)
        }
        // 开发者模式假日记（仅内存）：点进详情被拦截——假篇没有真实后端记录，详情页的点赞等互动会发带假 id 的请求。
        if entry.id?.hasPrefix("dev-") == true {
            BearyToast.show(in: view.window ?? view, message: NSLocalizedString("common.preview_data_no_detail", comment: ""))
            return nil
        }
        if topmostViewController() is BearyDetailViewController { return nil }
        // Opening an actual new diary supersedes a pending share from its
        // originating list even when the iPad keeps that list visible.
        if source == .timeline { BearyShareImageOptionsViewController.retireHost(timelineVC) }
        if source == .tag { BearyShareImageOptionsViewController.retireHost(detailReturnTagPage) }
        retireShareNavigationOrigin()
        // 详情打开时记下来源列表＋该篇的视口内位置，供关闭时恢复；来源不明或该篇
        // 不在来源列表里时不记（关闭时什么都不做）。每次打开都重记，旧上下文作废。
        if let source = source, let entryId = entry.id, let offset = detailReturnAnchor(for: source, entryId: entryId) {
            // 搜索多记一份关键词：关闭时换过词就不恢复旧位置（行可能已是另一批）。
            let searchQuery = source == .search ? searchVC?.renderedQueryForReturn : nil
            pendingDetailReturn = DetailReturnContext(source: source, entryId: entryId, viewportOffset: offset, searchQuery: searchQuery)
        } else {
            pendingDetailReturn = nil
        }
        let scope = BearyDetailEditPaper.Scope()
        let detail = BearyDetailViewController(entry: entry)
        // 全站返回手势补齐：详情此前只有 fadeRise、没有左边缘右滑；改走
        // EdgeDismiss（视差右滑入 + 跟手 dismiss；详情关闭无副作用，onDismissed
        // 由 viewDidDisappear 的 isBeingDismissed 分支照常触发）。
        // 全页视差过渡（2026-11-30 Li 定，Threads 同款；22:27 再定所有页
        // 都这样改）：进页前页从右滑入、后页跟着往左挪约 11% 屏宽并暗约
        // 4.5%；右滑返回跟手、过半完成。视差现为全部全屏 modal 的默认
        // 过渡，不再按页开开关。
        let detailEdgeDismiss = bearyAttachFullscreenEdgeDismiss(to: detail)
        self.detailEdgeDismiss = detailEdgeDismiss
        // Ordinary paper-card taps use the Detail-R2 paper/settled fade route.
        // Deep links and other non-card entry points retain their original motion.
        detailEdgeDismiss.paperCardRoute = todaySource != nil || source == .timeline
        // 顶栏日期标题绑打开进度（2026-12-20 Li 定 B 幅度 10pt、
        // 升起配下沉）：无条件接线，不依赖共享飞行（深链同走
        // presentDetail）；两栏内嵌不走 modal、控制器不触发，
        // 标题保持终态。返回钮与 ••• 不同绑。
        detailEdgeDismiss.onApplyTitleProgress = { [weak detail] progress in
            detail?.applyTitleProgress(progress)
        }
        detailEdgeDismiss.onFreezeTitleProgress = { [weak detail] in
            detail?.freezeTitleProgress()
        }
        // Today owns a separate table and share host. Keep timeline edit-paper eligibility unchanged.
        var matchesToday: (() -> Bool)?
        if let todaySource, BearyEntrySyncStore.sameDisplayedRow(todaySource.snapshot, entry),
           let id = entry.id, !id.isEmpty, !entry.isFaceLocked,
           entry.placeholder != true, entry.isContentExposable, !BearyDiaryVaultGate.isArchived(entry: entry) {
            let matches: () -> Bool = { [weak detail] in
                guard let value = detail?.entry else { return false }
                return value.id == id && !value.isArchived && value.isContentExposable && !value.isFaceLocked
                    && value.placeholder != true && value.updatedAt == entry.updatedAt
                    && value.images == entry.images && value.content == entry.content && value.title == entry.title
            }
            matchesToday = matches
            detailEdgeDismiss.sharedHeroCandidates = todaySource.heroes(id: id)
            detailEdgeDismiss.sharedHeroSourceProvider = {
                matches() ? todaySource.heroes(id: id) : []
            }
            detailEdgeDismiss.sharedHeroTargetProvider = { [weak detail] in
                guard matches(), todaySource.cell() != nil else { return [] }
                return detail?.sharedElementTargets() ?? []
            }
            if let position = todaySource.cell()?.imageStripPosition(entryId: id) {
                detail.pendingInitialImagePage = position.page
                detail.pendingInitialImageStripOffset = position.offset
            }
            detail.onImageStripPositionChanged = { page, offset in
                guard matches() else { return }
                todaySource.cell()?.syncImageStripPosition(entryId: id, page: page, offset: offset)
            }
        }
        if source == .timeline, let entryId = entry.id, !entryId.isEmpty {
            detailEdgeDismiss.sharedHeroCandidates = timelineVC?.sharedElementSources(entryId: entryId) ?? []
            detailEdgeDismiss.sharedHeroSourceProvider = { [weak self] in
                self?.timelineVC?.sharedElementSources(entryId: entryId) ?? []
            }
            detailEdgeDismiss.sharedHeroTargetProvider = { [weak detail] in
                detail?.sharedElementTargets() ?? []
            }
            // 图片位置双向同步：时间线当前页／横滚偏移定详情首显
            // （源／目标同图共享转场才飞），详情切页／横滚实时同步回卡
            // （返回落同图）。两栏内嵌同样接线，左栏卡跟右栏详情走。
            if let position = timelineVC?.imageStripPosition(entryId: entryId) {
                detail.pendingInitialImagePage = position.page
                detail.pendingInitialImageStripOffset = position.offset
            }
            detail.onImageStripPositionChanged = { [weak self] page, offset in
                self?.timelineVC?.syncImageStripPosition(entryId: entryId, page: page, offset: offset)
            }
        }
        // 审计 7-6：来源列表在第一次被露出前预恢复锚点——边缘拖动开拖插底层
        // 画面时、正式退场动画起播前各恢复一次（不消费上下文）；正式的消费型
        // 恢复仍由 viewDidDisappear 的 onDismissed 走，上下文一次只消费一次。
        if let entryId = entry.id, !entryId.isEmpty {
            detailEdgeDismiss.onSourceViewWillReveal = { [weak self, weak detail, matchesToday] in
                if let todaySource {
                    guard matchesToday?() == true, todaySource.cell() != nil, let detail else { return }
                    todaySource.restore()
                    let position = detail.currentImageStripPosition
                    detail.onImageStripPositionChanged?(position.page, position.offset)
                    return
                }
                self?.prepareDetailReturnPosition(entryId: entryId)
                // 兜底同步图片位置（实时上报漏掉的减动效切页等）：本钩子
                // 在返程源捕获之前跑，同步完源／目标同图再起飞。
                if source == .timeline, let position = detail?.currentImageStripPosition {
                    self?.timelineVC?.syncImageStripPosition(entryId: entryId, page: position.page, offset: position.offset)
                }
            }
        }
        // 详情闪退诊断：present 前留一条（与详情 viewDidLoad/rendered 两条对照，
        // 可定位崩在 present 前、进页中、还是渲染后）。
        DiagFile.mark("detail.present id=\(entry.id ?? "?")")
        detail.onDismissed = { [weak self] entryId in
            self?.restoreDetailReturnPosition(entryId: entryId)
        }
        // A layout fallback is still the original tap. Never renew credentials for a stale detail.
        let native: (Entry, BearyEntrySnapshot?) -> Void = { [weak self, weak detail] entry, snapshot in
            guard let self, let detail, !detail.isBeingDismissed, !self.isComposerPresented() else { return }
            guard scope.admits(detail) else { BearyDetailEditPaper.rejectStale(detail); return }
            detail.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                guard scope.current else { return }
                self?.presentComposerForEdit(entry: entry, restoredSnapshot: snapshot, scope: scope,
                                             paper: nil, verifiedLockState: nil)
            }
        }
        detail.onEdit = { [weak self, weak detail] entry in
            guard let self, let detail, detail.editPaper == nil, !detail.isBeingDismissed,
                  !self.isComposerPresented() else { return }
            #if DEBUG
            BearyScreenshotSeed.paperScopeFault(detail)
            #endif
            guard scope.admits(detail) else { BearyDetailEditPaper.rejectStale(detail); return }
            if source == .timeline, self.presentedViewController === detail,
               let paper = BearyDetailEditPaper(detail, entry: entry, scope: scope) {
                paper.prepare(entry, fallback: { native(entry, nil) }) { [weak self] verifiedLockState in
                    self?.presentComposerForEdit(entry: entry, scope: scope, paper: paper, verifiedLockState: verifiedLockState)
                }
                return
            }
            native(entry, nil)
        }
        detail.onRestoreSnapshotToEditor = { entry, snapshot in native(entry, snapshot) }
        detail.onDelete = { [weak self, weak detail] entry in
            detail?.dismiss(animated: BearyMotion.animated(true)) {
                self?.confirmAndDeleteEntry(entry)
            }
        }
        detail.onLockChanged = { [weak self] updated, original in
            // 日记上锁变化（2026-12-11）：时间线按新态重刷（上锁不离时间线，
            // 只换模糊＋小锁）、个人页重刷；详情不关页（开详情时已验过一次）。
            self?.timelineVC?.applyLockChanged(updated, original: original)
            self?.profileVC?.withdrawProfilePhotos()
            self?.profileVC?.applyLockVaultToMap(updated)
            self?.profileVC?.reloadProfile()
        }
        detail.onVaultChanged = { [weak self, weak detail] updated in
            // 暗格隐私页变化（2026-12-09 暗格）：时间线按新态刷新（放进暗格即
            // 从时间线拿走、移出即回来；改同步范围只改标记不离时间线）、
            // 个人页重刷（统计与照片墙不再含暗格篇）；新移入暗格后关详情
            // （本篇已离时间线；隐私 sheet 随详情一起收掉）。打开 sheet 时
            // 已在暗格的只改同步范围／移出，不关详情与 sheet。
            self?.timelineVC?.applyVaultChanged(updated)
            self?.profileVC?.withdrawProfilePhotos()
            self?.profileVC?.applyLockVaultToMap(updated)
            self?.profileVC?.reloadProfile()
            if updated.isArchived && detail?.vaultSheetOpenedArchived == false {
                detail?.dismiss(animated: BearyMotion.animated(true))
            }
        }
        detail.onPinChanged = { [weak self] updated in
            // 菜单置顶变化（2026-12-11 详情页与时间线同一份菜单后新增）：
            // 时间线按新态刷新置顶模型（置顶区 ↔ 日期分区换区、可见行重刷）。
            self?.timelineVC?.updatePinInModels(entry: updated)
        }
        detail.onQuoteTapped = { [weak self, weak detail] quoteId in
            detail?.dismiss(animated: BearyMotion.animated(true)) {
                self?.gotoEntry(entryId: quoteId)
            }
        }
        detail.onOpenTag = { [weak self] tag in
            self?.presentTagPage(tag: tag)
        }
        detail.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        BearySoundPlayer.suppressNavigationSounds()
        // 两栏：详情嵌右栏不走全屏 modal（左时间线常驻可连点切换，
        // 旧详情静默换掉不报 onDismissed，锚点上下文已由新篇重记）；
        // 编辑器内嵌中点卡不抢右栏。单栏走原 modal+视差/共享转场。
        // P1-5：modal 盖着时不嵌（canEmbedInSplitPane），详情叠到
        // modal 之上呈现，右栏旧详情／编辑器原样保留不被换掉。
        if canEmbedInSplitPane && splitComposerVC == nil {
            if let old = splitDetailVC {
                BearyShareImageOptionsViewController.retireHost(old)
                splitDetailVC = nil
                old.onCloseRequest = nil
                removeFromSplitPane(old)
            }
            detail.onCloseRequest = { [weak self] in self?.closeSplitDetail() }
            splitDetailVC = detail
            embedInSplitPane(detail)
            return detail
        }
        topmostViewController().present(detail, animated: BearyMotion.animated(true))
        return detail
    }

    /// 详情打开时问来源列表要该篇的视口内位置（行顶相对可见区顶）；该篇不在
    /// 来源列表里时返回 nil（关闭时不恢复）。
    func detailReturnAnchor(for source: DetailReturnSource, entryId: String) -> CGFloat? {
        switch source {
        case .timeline: return timelineVC?.detailReturnAnchor(for: entryId)
        case .memory: return memoryVC?.detailReturnAnchor(for: entryId)
        case .profile: return profileVC?.detailReturnAnchor(for: entryId)
        case .tag: return detailReturnTagPage?.detailReturnAnchor(for: entryId)
        case .search: return searchVC?.detailReturnAnchor(for: entryId)
        case .photos: return profileVC?.photosDetailReturnAnchor(for: entryId)
        }
    }

    /// 详情只读返回的预恢复（不消费上下文）：只把来源列表放回打开时的视口
    /// 位置；上下文留给 viewDidDisappear 的消费型恢复一次消费。拖动取消后
    /// 来源列表已在正确位置，后续正式关闭时消费型恢复因 ±1pt 守卫不再动。
    func prepareDetailReturnPosition(entryId: String) {
        guard let context = pendingDetailReturn, context.entryId == entryId else { return }
        applyDetailReturnPosition(context)
    }


    /// 详情只读返回：只把来源列表里该篇放回打开时的视口位置；上下文已消费
    /// （一次有效）、id 对不上、或该篇已不在列表里时什么都不做——其余列表
    /// 全程不动，已在原位的行也不动。
    func restoreDetailReturnPosition(entryId: String) {
        guard let context = pendingDetailReturn else { return }
        pendingDetailReturn = nil
        guard context.entryId == entryId else { return }
        applyDetailReturnPosition(context)
    }

    /// 三路恢复口径（feed／timeline／profile）不变，只按上下文定向恢复来源列表。
    func applyDetailReturnPosition(_ context: DetailReturnContext) {
        switch context.source {
        case .timeline: timelineVC?.restoreDetailReturnAnchor(entryId: context.entryId, viewportOffset: context.viewportOffset)
        case .memory: memoryVC?.restoreDetailReturnAnchor(entryId: context.entryId, viewportOffset: context.viewportOffset)
        case .profile: profileVC?.restoreDetailReturnAnchor(entryId: context.entryId, viewportOffset: context.viewportOffset)
        case .tag: detailReturnTagPage?.restoreDetailReturnAnchor(entryId: context.entryId, viewportOffset: context.viewportOffset)
        case .search: searchVC?.restoreDetailReturnAnchor(entryId: context.entryId, viewportOffset: context.viewportOffset, query: context.searchQuery)
        case .photos: profileVC?.restorePhotosDetailReturnAnchor(entryId: context.entryId, viewportOffset: context.viewportOffset)
        }
    }


    /// 录屏批 (a)：编辑器已在栈上时不再叠 present——编辑器 view 是 clear 底 +
    /// 玻璃背板，两层全屏编辑器叠加会把下半区（附加选项/字数/引用/说明）透印成
    /// 两套错位重叠；编辑器内各区经 grep 只挂载一次，叠 present 是唯一能把整页
    /// 下半区渲染两遍的路径（连点写入口/空态 CTA 与写入口同一触摸已互斥，但两次
    /// 独立触摸在首个 present 动画未完成时仍能叠上）。正常流程里编辑器之上
    /// 不会再开编辑器，守卫不影响登录后补开等路径（那时栈上无编辑器）。
    func isComposerPresented() -> Bool {
        // 两栏右栏内嵌的编辑器不在 presented 链上，单独认（2026-12-18）。
        if splitComposerVC != nil { return true }
        var top: UIViewController = self
        while let next = top.presentedViewController {
            if next is BearyComposerViewController { return true }
            top = next
        }
        return false
    }

    /// 远程开关（2026-11-19）：publish 关掉时写新入口不进编辑器，点按只 toast、
    /// 不跳转；编辑旧日记（presentComposerForEdit）与草稿箱不受影响。silent
    /// 只给首启自动开编辑器那一处用（无用户点按，关掉时静默跳过、不弹 toast）。
    func presentComposer(openingDraft: BearyDraft? = nil, presetQuoteEntry: Entry? = nil, silentDisabled: Bool = false, captureAction: String? = nil,
                         handoffTarget: BearyHandoffDraftTarget? = nil, handoffVersion: UInt64? = nil,
                         todayOrigin: Bool = false, reminderIntent: BearyReminderDraftIntent? = nil) {
        if isComposerPresented() { return }
        if let reminderIntent {
            guard reminderIntent.isCurrent, !BearyAppLockManager.shared.isLocked,
                  presentedViewController == nil else { return }
        }
        if let handoffTarget {
            guard handoffTarget.isCurrent, openingDraft?.draftId == handoffTarget.draftId,
                  handoffVersion == BearyDraftStore.currentCommittedVersion(),
                  !BearyAppLockManager.shared.isLocked, presentedViewController == nil else { return }
        }
        // 写日记入口不被远程开关锁（2026-12-17 纯本地定版）。
        // 闪退诊断打点（容器侧，只记日志不改行为）：本文件此前无日志，循仓内
        // BearyLog.debug(tag:message:) 惯例（BearyEmotePlayer 等同款），每调用一次记一行。
        BearyLog.debug(tag: "Diag", message: "presentComposer-enter")
        // 临时诊断（81 包，定根因后删除）：文件级埋点，与 NSLog 点一一对应（用户无 Mac 看不到控制台，改走文件）。
        DiagFile.mark("presentComposer-enter")
        // 本地免登（2026-12-07 Li 定）：未登录也能写日记，草稿存本地 -1 桶；
        // 发布仍走服务端，编辑器内发布时未登录会走登录门（见 BearyPublishCenter /
        // didTapPublish），草稿先本地存好、登录后随账号迁移。
        // P1-1：启动期首个 /me 未回包且本地有有效会话 cookie 时，currentUser
        // 仍为 nil 不能断定是未登录——等一次 refreshMe 回包再判，避免把已登录
        // 用户误当未登录；无 cookie 时按未登录直走编辑器，不多等。
        if handoffTarget == nil && !SessionManager.shared.isLoggedIn {
            // 已在等回包时再点写入口：不叠等，但给即时反馈，
            // 不让点按石沉大海（冷启动等 /me 最长数秒）。
            if composerMeWaitPending {
                if let captureAction = captureAction { pendingCaptureAction = captureAction }
                if !silentDisabled { showToast(message: NSLocalizedString("common.opening", comment: "")) }
                return
            }
            if !startupMeResolved && SessionManager.shared.hasCachedSession {
                composerMeWaitPending = true
                pendingTodayComposer = todayOrigin
                pendingReminderDraftIntent = reminderIntent
                pendingCaptureAction = captureAction
                if !silentDisabled { showToast(message: NSLocalizedString("common.opening", comment: "")) }
                SessionManager.shared.refreshMe { [weak self] _ in
                    DispatchQueue.main.async { [weak self] in self?.resumePendingComposerAfterMe() }
                }
                return
            }
        }
        // 临时诊断（86 包，定根因后删除）：登录守卫已过。
        DiagFile.mark("presentComposer-authed")
        retireShareNavigationOrigin()
        let c = BearyComposerViewController()
        c.initialReminderDraftIntent = reminderIntent
        if let handoffTarget, let openingDraft, let handoffVersion {
            c.initialHandoffDraft = (openingDraft, handoffTarget, handoffVersion)
        }
        let publishToken = UUID()
        latestPublishToken = publishToken
        c.publishToken = publishToken
        let originOwner = BearyBookmarkStore.currentOwner()
        let originTicket = BearyLocalClearDurableState.captureLocalMutation()
        if todayOrigin, currentPage == .today, presentedViewController == nil {
            todayVC?.beginFirstComposeReturn(token: publishToken, sheetActive: { [weak c] in
                guard let c else { return false }
                return c.presentingViewController != nil || c.isBeingPresented || c.isBeingDismissed
            })
            // The same editor's actual dismissal, not keyboard dismissal or
            // a picker covering the sheet, supplies the second visual gate.
            c.onTodayFirstPaperSheetClosed = { [weak self, weak page = self.todayVC] handedOff in
                // Independent of first-entry eligibility: a day change invalidates
                // that receipt but must not strand the landscape behind the sheet.
                page?.writingSheetClosed(token: publishToken)
                guard let self, self.latestPublishToken == publishToken, self.currentPage == .today else { return }
                self.todayVC?.firstComposeSheetClosed(token: publishToken, handedOff: handedOff)
            }
        }
        c.onPublished = { [weak self] entryId, token in
            guard let self = self else { return }
            if todayOrigin {
                guard let originTicket, BearyLocalClearDurableState.acceptsLocalMutation(originTicket),
                      originOwner == BearyBookmarkStore.currentOwner() else { return }
            }
            // 列表刷新与落盘：新旧发布都做（新篇已落盘，列表须更新；pill
            // 已显示「已发布」，此处不再另弹提示）。
            self.timelineVC?.invalidateStatsLine()
            // 发布成功不硬重载：reloadTimeline 先清表再走网络，落时间线必闪骨架屏；
            // refreshAfterPublish 先画本地缓存、单篇插顶新篇，远端只在后台静默对齐。
            self.timelineVC?.refreshAfterPublish(entryId: entryId)
            // 发布成功落盘：单篇拉取后 upsert 到该北京日文件（失败静默，
            // 下次同步/切日刷新纠正）；内存日缓存由切日静默刷新接管，不在此处碰。
            // 本地通知：落盘完成后重算（当天已写则取消今晚提醒）；回前台刷新是兜底。
            if let uid = SessionManager.shared.currentUser?.id {
                BearyEntrySync.shared.upsertPublished(entryId: entryId, accountId: uid) { [weak self] in
                    BearyLocalNotifications.shared.refreshAll(force: true)
                    BearyWidgetSnapshotWriter.refresh()
                    // 新照片进墙修复：发布此前只刷时间线，回顾页语料
                    // 不刷新、新篇（尤其带图）不进照片墙，要等冷启动
                    // 或连点刷新。等本地落盘完成再刷回顾页，语料并集
                    // 读到的即含新篇的本地哈希媒体版。
                    DispatchQueue.main.async { self?.profileVC?.reloadProfile() }
                }
                // 本地通知：服务端已确认落库，发布成功即撤当晚提醒，不等本地补拉；
                // 补拉落盘成功时再撤一次、落盘完成即重算校正全量排程，闭合补拉竞态。
                // 日 key 取本地日，与每晚提醒标识同口径。
                if let dayKey = BearyBeijingDay.dayKey(ofMs: Date.nowMs, tzName: TimeZone.current.identifier) {
                    BearyLocalNotifications.shared.cancelDailyReminder(forDayKey: dayKey, accountId: uid)
                }
            }
            // 只有最新一次发布、且顶层无其他 modal 时，才退场并切时间线；
            // 否则用户已在用后来打开的页面（下一篇编辑器、详情页等），
            // 不 dismiss、不切页，也不在别人页上弹首篇通知权限提示。
            // 小组件快照随发布刷新（游客本地篇已落盘、登录篇 upsert
            // 完成回调里再刷一次，内容比对防无谓 reload）。
            BearyWidgetSnapshotWriter.refresh()
            // 游客本地篇已落盘：立即刷回顾页语料，新照片当场进墙
            // （登录态在上面 upsert 完成回调里刷，不重复）。
            if SessionManager.shared.currentUser?.id == nil {
                profileVC?.reloadProfile()
            }
            if todayOrigin {
                guard token == self.latestPublishToken, self.currentPage == .today else { return }
                self.todayVC?.firstComposePublished(token: token, entryID: entryId)
                self.todayVC?.refreshAfterWriting()
                if self.presentedViewController == nil {
                    BearyLocalNotifications.shared.promptAfterFirstEntryIfNeeded(from: self)
                }
                return
            }
            guard token == self.latestPublishToken, self.presentedViewController == nil else { return }
            // 两栏内嵌编辑器发布成功：摘右栏后同走落时间线+通知提示。
            if self.splitComposerVC != nil {
                self.closeSplitComposer()
                self.showPage(.timeline)
                BearyLocalNotifications.shared.promptAfterFirstEntryIfNeeded(from: self)
                return
            }
            self.dismiss(animated: BearyMotion.animated(true)) {
                // 发帖落点是原生时间线。
                self.showPage(.timeline)
                // 门槛 4：写完第一篇日记后再问通知权限（先弹自建说明卡，点了「好」才调系统框）。
                BearyLocalNotifications.shared.promptAfterFirstEntryIfNeeded(from: self)
            }
        }
        c.onCancelled = { [weak c] in
            guard let c else { return }
            guard let motion = c.todayPaperMotion else {
                c.dismiss(animated: BearyMotion.animated(true))
                return
            }
            c.dismissKeyboardThenClose { [weak c] in
                guard let c, !c.isBeingDismissed else { return }
                motion.close(published: false) { [weak c] folded in
                    guard let c, !c.isBeingDismissed, c.presentingViewController != nil else { return }
                    c.performDismiss(animated: !folded && BearyMotion.animated(true))
                }
            }
        }
        c.onRequireLogin = { [weak self] in
            self?.presentLoginGate()
        }
        // 第 25 轮 18 项：发布失败“打开草稿重试”入口——编辑器已退场时由容器打开草稿箱。
        c.onOpenDraft = { [weak self] in
            if todayOrigin { self?.todayVC?.retireFirstComposeReturn(token: publishToken) }
            self?.presentDraftBoxFromChrome()
        }
        if todayOrigin {
            configureWritingSheet(c)
            if UIDevice.current.userInterfaceIdiom == .phone, currentPage == .today,
               openingDraft == nil, captureAction == nil, presetQuoteEntry == nil,
               reminderIntent == nil, handoffTarget == nil,
               topmostViewController() === self, BearyMotion.animated(true),
               let window = viewIfLoaded?.window, let page = todayVC,
               page.composePaperFrame(token: publishToken, window: window, published: false) != nil {
                c.todayPaperMotion = BearyTodayPaperMotion(composer: c) { [weak self, weak page] window, published in
                    guard let self, let page, self.todayVC === page,
                          self.latestPublishToken == publishToken, self.currentPage == .today,
                          self.viewIfLoaded?.window === window, BearyMotion.animated(true) else { return nil }
                    return page.composePaperFrame(token: publishToken, window: window, published: published)
                }
            }
        } else {
            configureComposerPresentation(c, forEdit: false)
        }
        if let reminderIntent {
            c.loadViewIfNeeded()
            guard reminderIntent.isCurrent, !BearyAppLockManager.shared.isLocked,
                  presentedViewController == nil else { return }
        }
        // 临时诊断（86 包，定根因后删除）：present 调用之前。
        DiagFile.mark("presentComposer-willPresent")
        // P1-5 关联：modal 路径改从 topmost present（与详情／编辑
        // 同口径）——旧 self.present 在已有 modal 时视图不在窗口
        // 层级、呈现被系统吞掉；无 modal 时 topmost 即 self，
        // iPhone／单栏行为不变。
        // 两栏：编辑器嵌右栏（右栏详情先关，编辑优先占右栏）；
        // 草稿载入/引用预挂在内嵌完成后同口径执行。单栏走原 modal。
        // P1-5：modal 盖着时不嵌，编辑器叠 modal 之上，右栏详情保留。
        if !todayOrigin && canEmbedInSplitPane {
            closeSplitDetail()
            c.onCloseRequest = { [weak self] in self?.closeSplitComposer() }
            splitComposerVC = c
            embedInSplitPane(c)
            if handoffTarget == nil, let draft = openingDraft {
                c.openDraftFromBox(draft)
            }
            if let quoteEntry = presetQuoteEntry {
                c.presetQuote(from: quoteEntry)
            }
            if let captureAction = captureAction {
                c.performCaptureAction(captureAction)
            }
            DiagFile.mark("present-returned")
            return
        }
        topmostViewController().present(c, animated: c.todayPaperMotion == nil && BearyMotion.animated(true)) { [weak c] in
            c?.todayPaperMotion?.open()
            // 第 25 轮 18 项：容器侧草稿箱选篇后载入该篇。
            if handoffTarget == nil, let draft = openingDraft {
                c?.openDraftFromBox(draft)
            }
            // 时间线卡片右滑「引用」：新编辑器预挂该日记为引用卡（见 presetQuote）；
            // 与 openingDraft 不同时出现。此时视图已加载，画卡安全。
            if let quoteEntry = presetQuoteEntry {
                c?.presetQuote(from: quoteEntry)
            }
            if let captureAction = captureAction {
                c?.performCaptureAction(captureAction)
            }
        }
        // UIKit sets the presenting relationship synchronously on acceptance.
        // A rejected presentation must not freeze the scene.
        if todayOrigin, c.onTodayFirstPaperSheetClosed != nil, c.presentingViewController != nil {
            todayVC?.writingSheetBegan(token: publishToken)
        }
        // 临时诊断（81 包，定根因后删除）：present 调用已返回（动画是异步的，返回只证明调用本身没堵住）。
        DiagFile.mark("present-returned")
    }

    /// 第 25 轮 18 项：发布失败“打开草稿重试”入口——编辑器已退场，草稿箱由容器
    /// 直接呈现；选篇后开新编辑器并载入该篇（与编辑器内草稿箱 onOpen 同路径），
    /// 新建则走普通写入口。本地免登：未登录时草稿箱直接打开本地 -1 桶。
    /// 已有编辑器在栈时 presentComposer 按旧口径直接返回，草稿仍留在箱里，
    /// 用户可从编辑器内草稿 pill 再开。
    func presentDraftBoxFromChrome() {
        let box = BearyDraftBoxViewController(
            onNew: { [weak self] in self?.presentComposer() },
            onOpen: { [weak self] draft in self?.presentComposer(openingDraft: draft) }
        )
        BearySystemSheet.present(box, from: topmostViewController())
    }

    /// P1-1：写入口等 /me 回包后的再判（复用我页延迟三重复核口径的语义，不用
    /// 固定 1.2s 定时——回包本身即权威判定，定时反而可能早于/晚于回包）：
    /// ① 已登录 → 开编辑器；② authUnknown（网络失败未证实未登录）→ 不弹登录页，
    /// 只留 onNetworkUnstable 的 toast；③ 仍未登录且无编辑器在栈、无 modal 在前
    /// → 直接开编辑器（本地免登）；已有 modal 在前则放弃本次，不叠弹。
    func resumePendingComposerAfterMe() {
        guard composerMeWaitPending else { return }
        composerMeWaitPending = false
        let todayOrigin = pendingTodayComposer
        pendingTodayComposer = false
        let reminderIntent = pendingReminderDraftIntent
        pendingReminderDraftIntent = nil
        guard reminderIntent?.isCurrent != false, !todayOrigin || currentPage == .today else { return }
        startupMeResolved = true
        let captureAction = pendingCaptureAction
        pendingCaptureAction = nil
        if SessionManager.shared.isLoggedIn {
            presentComposer(captureAction: captureAction, todayOrigin: todayOrigin, reminderIntent: reminderIntent)
        } else if SessionManager.shared.authUnknown {
            // 纯本地定版：身份未确认也先写本地，不等 /me、不弹登录页。
            if !isComposerPresented() && presentedViewController == nil {
                presentComposer(captureAction: captureAction, todayOrigin: todayOrigin, reminderIntent: reminderIntent)
            }
        } else if !isComposerPresented() && presentedViewController == nil {
            // /me 已确认未登录：本地免登，直接开编辑器。
            presentComposer(captureAction: captureAction, todayOrigin: todayOrigin, reminderIntent: reminderIntent)
        }
    }

    // One native sheet for phone composition. Interactive cancellation still
    // asks the editor to protect pending draft changes before it dismisses.
    private func configureWritingSheet(_ composer: BearyComposerViewController) {
        composer.modalPresentationStyle = .pageSheet
        composer.isModalInPresentation = true
        composer.sheetPresentationController?.detents = [.large()]
        composer.sheetPresentationController?.prefersGrabberVisible = false
        composer.sheetPresentationController?.preferredCornerRadius = 19
        composer.sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
        composer.presentationController?.delegate = composer
    }

    func configureComposerPresentation(_ composer: BearyComposerViewController, forEdit: Bool) {
        if traitCollection.userInterfaceIdiom == .phone {
            configureWritingSheet(composer)
            return
        }
        // Preserve the existing iPad split/editor lifecycle.
        composer.modalPresentationStyle = .fullScreen
        // 全站返回手势补齐（完成模式，见 BearyEdgeDismiss）：编辑器取消不能由
        // 手势直接 dismiss——新建态要先存草稿、编辑态要先清临时文件，且发布在途
        // 只 toast、引用面板开着只退面板；故边缘滑过阈值后走 didTapCancel 原流程，
        // 由它存草稿/清文件后再经 onCancelled 关页。审计 M2：开拖先过
        // canBeginEdgeCancel 预检，允许时视图按手指 1:1 跟手；松手时取消被拒
        // （拖动中途状态变了，或草稿保存失败），视图滑回原位。
        let composerEdgeDismiss = BearyEdgeDismissController()
        composerEdgeDismiss.attach(to: composer)
        composerEdgeDismiss.shouldAllowCompletionSwipe = { [weak composer] in
            composer?.canBeginEdgeCancel() ?? false
        }
        // R14 P2-13：边缘返回改走 didTapCancelFromEdgeSwipe——松手过阈值后
        // 先立“保存中…”状态行＋转圈再进原取消流程；拖动开始时底层画面已由
        // BearyEdgeDismiss 提前准备（见 prepareUnderlyingView）。
        composerEdgeDismiss.onEdgeSwipeCompleted = { [weak composer] in
            composer?.didTapCancelFromEdgeSwipe() ?? false
        }
        composer.transitioningDelegate = composerEdgeDismiss
        self.composerEdgeDismiss = composerEdgeDismiss
    }

    /// 沿 presentedViewController 链走到最上层：编辑器从详情 nav 上 present，而不是从根 VC 起，
    /// 否则详情会被盖在编辑器下面、关闭顺序错乱。
    /// U22：链上遇 UIAlertController 即停在它的 presenting 方（不以 alert 为 presenting 方弹新页；
    /// presentLogin 另在弹前先 dismiss 顶层 alert）。
    func topmostViewController() -> UIViewController {
        var top: UIViewController = self
        while let next = top.presentedViewController {
            if next is UIAlertController { break }
            top = next
        }
        return top
    }

    /// Y6：沿 presented 链找正在编辑的编辑器——alert 盖在编辑器上时顶层不是
    /// 编辑器，也要找到；找不到返回 nil（没有正在编辑的编辑器）。SceneDelegate
    /// 切语言换根前经此找编辑器冲刷草稿。
    func presentedComposer() -> BearyComposerViewController? {
        var current: UIViewController? = self
        while let vc = current {
            if let composer = vc as? BearyComposerViewController { return composer }
            current = vc.presentedViewController
        }
        return nil
    }

    /// 编辑模式入口：详情“编辑”钮 → 编辑器（从详情 nav 上 present）。
    /// 未登录先弹登录页；保存成功 → 关编辑器 → 详情重拉单篇 + 列表定向刷新该行
    /// + 时间线/我页刷新；取消（含编辑期到点）→ 只关编辑器，不刷新任何列表
    ///（112 返回未改不刷新：取消没有保存，服务端未动；旧 C4 网页 closeEditor +
    /// loadFeed 同口径的无条件重拉已删）；发布时登录失效 →
    /// 登录页盖在编辑器上层，编辑器不关（D7）。
    /// restoredSnapshot：快照预览「恢复到编辑器」时带入，快照文字预填进编辑器、
    /// 手动保存才落盘（保存时服务端先把恢复前版本存为快照）；平时为 nil。
    /// 全部编辑入口的唯一汇合点——日记上锁门（2026-12-11）：已上锁的篇编辑前
    /// 先过 Face ID（不然从菜单就能绕过锁）；取消／失败不开编辑器。
    func presentComposerForEdit(entry: Entry, restoredSnapshot: BearyEntrySnapshot? = nil) {
        presentComposerForEdit(entry: entry, restoredSnapshot: restoredSnapshot, scope: .init(), paper: nil, verifiedLockState: nil)
    }

    private func presentComposerForEdit(entry: Entry, restoredSnapshot: BearyEntrySnapshot? = nil,
                                        scope: BearyDetailEditPaper.Scope, paper: BearyDetailEditPaper?, verifiedLockState: Bool?) {
        guard scope.current else { paper?.abandon(); return }
        BearyDiaryLock.requestAccessIfLocked(entry: entry, verifiedLockState: verifiedLockState) { [weak self] granted in
            guard let self, granted, scope.current else { paper?.abandon(); return }
            if let paper {
                guard restoredSnapshot == nil, let detail = paper.detail,
                      self.topmostViewController() === detail, !self.isComposerPresented(),
                      detail.editPaper === paper, paper.canOpen else {
                    paper.cancelTap()
                    return
                }
            }
            self.presentComposerForEditVerified(entry: entry, restoredSnapshot: restoredSnapshot, paper: paper)
        }
    }

    /// All edit routes still pass through the same lock gate.
    private func presentComposerForEditVerified(entry: Entry, restoredSnapshot: BearyEntrySnapshot?,
                                                paper: BearyDetailEditPaper?) {
        if isComposerPresented() { return }
        // 游客本地篇（authorId == -1 且未登录）放行进编辑器：保存走
        // 编辑器本地路落 -1 桶，不发服务端；其余未登录仍弹登录。
        // 单桶本地篇编辑不认账号：未登录/切号旧篇直接编辑，不弹登录。
        let isLocalEdit = SessionManager.shared.isLoggedIn
            || entry.isMine == true
            || entry.authorId == SessionManager.localAccountId
            || BearyDetailViewController.localStoredEntry(id: entry.id ?? "", createdAt: entry.createdAt, tzName: entry.tzName, authorId: entry.authorId) != nil
        guard isLocalEdit else {
            presentLoginGate()
            return
        }
        // 编辑不限时（2026-12-08 Li 定去掉发布后 1 小时限制）：本函数是全部编辑入口的
        // 唯一汇合点（详情 ⋯ 菜单、时间线／个人页卡片菜单、快照恢复），不再按发布时间拦。
        retireShareNavigationOrigin()
        let c = BearyComposerViewController(entry: entry)
        if let snapshot = restoredSnapshot {
            c.restoredSnapshotText = (title: snapshot.title, content: snapshot.content ?? "")
        }
        c.onUpdated = { [weak self, weak c] updated in
            guard let self = self, let c, c.editDocumentClearIsCurrent else { return }
            let ticket = c.editDocumentClearTicket
            let session = SessionManager.shared.currentSessionGeneration
            let auth = SessionManager.shared.currentAuthEpoch
            // Only commitEditSave reaches here. Visual admission never owns the write or list projections.
            let close = {
                guard c.editDocumentClearIsCurrent else { c.retireClearedEditDocument(); return }
                c.dismiss(animated: BearyMotion.animated(paper?.withdrawn != true)) {
                    guard BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                          SessionManager.shared.currentSessionGeneration == session,
                          SessionManager.shared.currentAuthEpoch == auth else { return }
                    // commitEditSave already persisted the complete entry. This
                    // callback only projects the accepted result into the UI.
                    self.timelineVC?.applyEditedEntry(updated)
                    self.profileVC?.applyEditedEntry(updated)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        guard BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return }
                        BearyWidgetSnapshotWriter.refresh()
                    }
                }
            }
            if let paper { paper.acceptCommit(updated, from: c, close: close) }
            else { close() }
        }
        c.onCancelled = { [weak c] in
            // 112 返回未改不刷新：取消（含编辑倒计时到点自动关闭）没有保存，
            // 服务端内容一字未动，故只关编辑器，不刷新首页、不重拉时间线；
            // 以前这里无条件 refreshFeed + reloadTimeline，正是“没改也刷新”的
            // 一路。保存成功走上面的 onUpdated 定向同步，不受影响。
            paper?.checkReveal()
            c?.dismiss(animated: BearyMotion.animated(paper?.withdrawn != true))
        }
        c.onRequireLogin = { [weak self] in
            self?.presentLoginGate()
        }
        configureComposerPresentation(c, forEdit: true)
        #if DEBUG
        if paper == nil { BearyScreenshotSeed.paperCheckNative(entry, editor: c) }
        #endif
        if let paper, let detail = paper.detail {
            paper.attach(c)
            if c.modalPresentationStyle == .pageSheet {
                // A sheet can dismiss after clear/retirement without firing the
                // detail appearance callbacks. Handle all actual modal exits,
                // but not dismissal of a picker or alert owned by this editor.
                c.onDetailPaperSheetDidClose = { [weak c, weak detail, weak paper] in
                    guard let c, let detail, let paper, detail.editPaper === paper else { return true }
                    guard c.presentingViewController == nil,
                          detail.presentedViewController !== c else { return false }
                    _ = paper.finishReturn()
                    return true
                }
            } else {
                composerEdgeDismiss?.onSourceViewWillReveal = { [weak paper] in paper?.checkReveal() }
            }
            detail.present(c, animated: BearyMotion.animated(true)) { [weak paper] in
                paper?.didPresent()
            }
            return
        }
        // 两栏：编辑器嵌右栏（详情已由 onEdit 先关）；单栏走原 modal。
        // P1-5：modal 盖着时不嵌（canEmbedInSplitPane），编辑器叠
        // modal 之上；右栏旧详情保留，关编辑器后仍在原位。
        if canEmbedInSplitPane {
            closeSplitDetail()
            c.onCloseRequest = { [weak self] in self?.closeSplitComposer() }
            splitComposerVC = c
            embedInSplitPane(c)
            return
        }
        topmostViewController().present(c, animated: BearyMotion.animated(true))
    }

}

// One timeline detail, one editor. No text/image replicas, cached frames or global transition state.
@MainActor
final class BearyDetailEditPaper {
    @MainActor
    struct Scope {
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        private let owner = BearyBookmarkStore.currentOwner()
        private let generation = BearyPeoplePublicationFence.shared.rowOwnerGeneration
        private let cloud = BearyCloudKitCheckpointStore.currentClearEpoch
        private let purge = BearyEntrySync.shared.purgeGeneration(forAccountId: BearyBookmarkStore.accountId)

        var current: Bool {
            BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                && owner == BearyBookmarkStore.currentOwner()
        }

        // A checkpoint reset can be cloud-only. These epochs belong to the visual proof.
        var paperCurrent: Bool {
            current && generation == BearyPeoplePublicationFence.shared.rowOwnerGeneration
                && cloud == BearyCloudKitCheckpointStore.currentClearEpoch
                && purge == BearyEntrySync.shared.purgeGeneration(forAccountId: owner.accountId)
        }

        func admits(_ detail: BearyDetailViewController) -> Bool {
            detail.bookmarkEntryOwner == owner && current
        }
    }

    static func rejectStale(_ detail: BearyDetailViewController) {
        disableOldHero(in: detail)
        detail.view.accessibilityElementsHidden = true
        detail.view.isHidden = true
        if !detail.isBeingDismissed, detail.presentedViewController == nil { detail.dismiss(animated: false) }
    }

    private struct Version: Equatable {
        let id: String
        let author, created: Int
        let updated, faceLock, archive: Int?
        let zone, visibility: String?
        let isPublic: Bool?
        let fingerprint: String

        init?(_ entry: Entry) {
            guard entry.isContentExposable, entry.isLocked != true,
                  let id = entry.id, !id.isEmpty, let author = entry.authorId,
                  let created = entry.createdAt, created > 0,
                  entry.quoteId == nil, entry.quote == nil, entry.voiceKey == nil,
                  entry.voiceDuration == nil, entry.voiceFileExtension == nil,
                  entry.videoKey == nil, entry.videoUrl == nil, (entry.images ?? []).isEmpty else { return nil }
            self.id = id
            self.author = author
            self.created = created
            updated = entry.updatedAt
            faceLock = entry.faceLockedAt
            archive = entry.archivedAt
            zone = entry.tzName
            visibility = entry.visibility
            isPublic = entry.isPublic
            fingerprint = BearyEntrySyncStore.contentFingerprint(entry)
        }

        func follows(_ old: Version) -> Bool {
            guard let updated else { return false }
            return id == old.id && author == old.author && created == old.created && zone == old.zone
                && faceLock == old.faceLock && archive == old.archive && updated > (old.updated ?? 0)
        }
    }

    // #4542 checks all primary days, the exact source day and model, blocked IDs and trash.
    // The read is never performed in UIKit admission, animation or gesture callbacks.
    private typealias Row = BearyEntrySyncStore.RowSnapshot
    private var proof: Row?
    private var readID: UUID?
    private enum Result { case verified(Row), busy, rejected }

    // Publication is global. A changed generation invalidates the proof, not the document.
    // Retry one scan at a time, with the same owner, page and immutable input. The deadline
    // also wins over a stuck disk read. Late replies cannot resolve a newer request.
    private func read(_ entry: Entry, completion: @escaping (Result) -> Void) {
        let id = UUID()
        readID = id
        let deadline = DispatchTime.now() + 0.35
        let account = motionOwner.accountId
        func finish(_ result: Result) {
            guard readID == id else { return }
            readID = nil
            completion(result)
        }
        func retry() {
            if let detail, detail.editPaper === self { mask(detail) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { attempt() }
        }
        func attempt() {
            guard readID == id else { return }
            guard !withdrawn, documentCurrent else { finish(.rejected); return }
            guard DispatchTime.now() < deadline else { finish(.busy); return }
            // A cloud-only reset retires motion permanently for this pair. A fresh
            // owner can prove the same unlocked row, never grant a new edit or reveal.
            if !proofOwner.active {
                interrupted = true
                guard !scope.paperCurrent, let next = BearyDiaryLock.MutationIdentity(),
                      next.accountId == account, next.clear == ticket, documentCurrent else {
                    finish(.rejected)
                    return
                }
                proof = nil
                proofOwner = next
            }
            guard let source = Row.capture() else { retry(); return }
            #if DEBUG
            BearyScreenshotSeed.paperWriteDuringRead(entry)
            if BearyScreenshotSeed.paperDelayFirstResult(entry) {
                DispatchQueue.main.asyncAfter(deadline: deadline + 0.2) { finish(.rejected) }
                return
            }
            #endif
            DispatchQueue.global(qos: .userInitiated).async {
                var original = entry
                original.isMine = true
                original.placeholder = nil
                let valid = entry.isContentExposable && entry.isLocked != true && !entry.isFaceLocked
                    && entry.authorId == account
                    && BearyEntrySyncStore.matchesCommentSource(original, accountId: account, source: source)
                DispatchQueue.main.async {
                    guard self.readID == id else { return }
                    guard !self.withdrawn, self.documentCurrent else { finish(.rejected); return }
                    guard DispatchTime.now() < deadline else { finish(.busy); return }
                    guard source.current(), source.admitsCommentCallback({ self.proofOwner.active }) else {
                        retry()
                        return
                    }
                    finish(valid ? .verified(source) : .rejected)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: deadline) { finish(.busy) }
        attempt()
    }

    private var authorized: Bool {
        documentCurrent && !withdrawn
            && proof?.admitsCommentCallback({ proofOwner.active }) == true
    }

    private(set) weak var detail: BearyDetailViewController?
    private weak var composer: BearyComposerViewController?
    private weak var timeline: BearyTimelineViewController?
    private let ticket: BearyLocalClearDurableState.LocalMutationTicket
    private let scope: Scope
    private let motionOwner: BearyDiaryLock.MutationIdentity
    private var proofOwner: BearyDiaryLock.MutationIdentity
    private let credential = SessionManager.shared.currentSessionToken().map { BearyCrypto.sha256Hex($0) }
    private var version: Version
    private var presenting = false
    private var preparing = true
    private var acceptedUpdate = false
    private var savingReturn = false
    private var opened = false
    private var committed = false
    private(set) var withdrawn = false
    private var interrupted = false
    private var observers: [NSObjectProtocol] = []
    private var animator: UIViewPropertyAnimator?

    init?(_ detail: BearyDetailViewController, entry: Entry,
          scope: Scope) {
        guard scope.admits(detail), scope.paperCurrent, !SessionManager.shared.authUnknown, let ticket = scope.ticket, let version = Version(entry),
              entry.isMine == true || entry.authorId == SessionManager.localAccountId || SessionManager.shared.isLoggedIn,
              let owner = BearyDiaryLock.MutationIdentity(),
              owner.accountId == version.author, owner.clear == ticket,
              let chrome = detail.presentingViewController as? BearyChromeViewController,
              let timeline = chrome.timelineVC else { return nil }
        self.detail = detail
        self.timeline = timeline
        self.motionOwner = owner
        self.proofOwner = owner
        self.scope = scope
        self.ticket = ticket
        self.version = version
        guard readyToEdit else { return nil }
    }

    private var samePage: Bool {
        guard let detail, let timeline,
              let chrome = detail.presentingViewController as? BearyChromeViewController else { return false }
        return chrome.presentedViewController === detail && !chrome.splitActive
            && chrome.currentPage == .timeline && chrome.timelineVC === timeline
            && chrome.pendingDetailReturn?.source == .timeline
            && chrome.pendingDetailReturn?.entryId == version.id
            && documentCurrent
    }

    private var documentCurrent: Bool {
        guard let detail else { return false }
        return scope.admits(detail) && Version(detail.entry) == version
            && SessionManager.shared.currentSessionToken().map({ BearyCrypto.sha256Hex($0) }) == credential
            && !SessionManager.shared.authUnknown && !BearyAppLockManager.shared.isLocked
            && UIApplication.shared.applicationState == .active
    }

    private var motionAllowed: Bool {
        guard let detail, !interrupted, scope.paperCurrent, motionOwner.active, !UIAccessibility.isReduceMotionEnabled,
              !UIAccessibility.isVoiceOverRunning, !BearyAppLockManager.shared.isLocked,
              detail.traitCollection.userInterfaceIdiom == .phone,
              !detail.traitCollection.preferredContentSizeCategory.isAccessibilityCategory else { return false }
        return detail.view.window?.windowScene?.activationState == .foregroundActive
    }

    static func commentsIdle(_ detail: BearyDetailViewController) -> Bool {
        detail.pendingAnnotationAnchor == nil && detail.commentPendingImage == nil
            && detail.commentPickerAccess == nil && detail.activeCommentPicker == nil && !detail.commentSending
            && !detail.commentInputTextView.isFirstResponder && !detail.commentInputTextView.hasText
    }

    // Read the already rendered sidecar and player. A hidden player alone can
    // mean the recording exists but could not be configured.
    static func plainDetail(_ detail: BearyDetailViewController) -> Bool {
        guard let id = detail.entry.id, !id.isEmpty else { return false }
        return detail.paperVoiceAbsentFor == id && detail.voicePlayerView.isHidden
            && detail.detailAttachments.isEmpty && detail.detailAttachmentsStack.isHidden
            && detail.detailAttachmentRowsStack.arrangedSubviews.isEmpty
    }

    static func plainEditor(_ editor: BearyComposerViewController) -> Bool {
        editor.editAttachmentsBackfilled && editor.attachmentItems.isEmpty && editor.originalAttachments.isEmpty
            && editor.voiceItem == nil && !editor.editVoiceRefillUnknown && !editor.editVoiceRemoved
            && editor.imageItems.isEmpty && editor.videoItem == nil
    }

    private var readyToEdit: Bool {
        guard let detail, samePage, motionAllowed, !detail.isBeingDismissed,
              detail.presentedViewController == nil, detail.onCloseRequest == nil,
              Self.commentsIdle(detail), Self.plainDetail(detail), detail.bodyLabel.text == detail.entry.content else { return false }
        if origin(detail.bodyLabel, in: detail.scrollView) != nil { return true }
        // The full native sheet may retain the original detail. Shared-element
        // animation still needs the first caret at its original geometry.
        let body = detail.bodyLabel
        let scroll = detail.scrollView
        guard scroll.contentOffset.y + scroll.adjustedContentInset.top >= 1,
              let window = visibleBodyWindow(body, in: scroll), scroll.window === window else { return false }
        let visible = body.convert(body.bounds, to: window)
            .intersection(scroll.convert(scroll.bounds, to: window))
            .intersection(window.bounds)
        return !visible.isNull && !visible.isEmpty
    }

    var canOpen: Bool { readyToEdit && authorized }

    func prepare(_ entry: Entry, fallback: @escaping () -> Void, open: @escaping (Bool) -> Void) {
        guard let detail, detail.editPaper == nil else { return }
        detail.editPaper = self
        let page = detail.commentPresentation
        observe()
        read(entry) { [weak self] result in
            guard let self, let detail = self.detail, detail.editPaper === self, self.preparing else { return }
            guard self.install(result) else { return }
            // A new selection, draft or navigation cancels the tap, never the document.
            guard self.samePage, detail.commentPresentation == page, !detail.isBeingDismissed,
                  detail.presentedViewController == nil, Self.commentsIdle(detail) else {
                self.cancelTap()
                return
            }
            guard self.readyToEdit else {
                guard self.authorized else { self.cancelTap(); return }
                detail.editPaper = nil
                fallback()
                return
            }
            open(false)
        }
    }

    func cancelTap() {
        guard let detail, detail.editPaper === self, preparing else { return }
        if authorized { detail.editPaper = nil }
        else { checkReveal() }
    }

    func abandon() {
        guard let detail, detail.editPaper === self, preparing else { return }
        withdraw()
        Self.rejectStale(detail)
    }

    func attach(_ editor: BearyComposerViewController) {
        preparing = false
        presenting = true
        composer = editor
    }

    func didPresent() {
        guard presenting, let detail, detail.editPaper === self, let composer else { return }
        #if DEBUG
        BearyScreenshotSeed.paperWriteAfterPresentation(detail.entry)
        #endif
        presenting = false
        checkReveal()
        // Animation admission never owns editor dismissal, recovery, dirty state or progress.
        if !composer.editDocumentClearIsCurrent {
            composer.retireClearedEditDocument()
            #if DEBUG
            BearyScreenshotSeed.paperCheckRetirement(detail.entry, editor: composer)
            #endif
        }
        else if composer.isEditOriginMismatch() { composer.refreshEditOriginFreeze() }
    }

    private func observe() {
        let changes: [Notification.Name] = [
            .bearyUserDidChange, .bearyLocalEntriesDidChange, .bearySyncDidComplete,
            .bearyPeoplePrivacySourcesDidChange, BearyAPI.authEpochDidChange, // local-first: allow Observe local invalidation only.
            BearyLocalClearDurableState.didBeginNotification, BearyDiaryLock.revealClearedNotification,
            UIApplication.willResignActiveNotification, UIContentSizeCategory.didChangeNotification,
            UIAccessibility.reduceMotionStatusDidChangeNotification, UIAccessibility.voiceOverStatusDidChangeNotification
        ]
        observers = changes.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let name = note.name
                MainActor.assumeIsolated {
                    guard let self, let detail = self.detail, detail.editPaper === self else { return }
                    if name == UIApplication.willResignActiveNotification
                        || name == BearyLocalClearDurableState.didBeginNotification {
                        self.reject()
                    } else if name == UIContentSizeCategory.didChangeNotification
                        || name == UIAccessibility.reduceMotionStatusDidChangeNotification
                        || name == UIAccessibility.voiceOverStatusDidChangeNotification {
                        self.interrupted = true
                        self.finishMotion()
                    } else {
                        self.checkReveal()
                    }
                }
            }
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func acceptCommit(_ updated: Entry, from editor: BearyComposerViewController, close: @escaping () -> Void) {
        guard !acceptedUpdate else { return }
        acceptedUpdate = true
        guard let detail, detail.editPaper === self, composer === editor,
              detail.presentedViewController === editor, editor.presentingViewController === detail,
              !editor.isBeingDismissed, !withdrawn else { close(); return }
        // The primary write retired the old proof. Never preview that row while validating the new one.
        mask(detail)
        Self.disableOldHero(in: detail)
        if !Self.plainEditor(editor) || !Self.plainDetail(detail) { interrupted = true }
        guard samePage, editor.editDocumentClearTicket == ticket,
              let next = Version(updated), next.follows(version),
              editor.editingEntry.flatMap(Version.init) == next else {
            withdraw()
            close()
            return
        }
        retrying = false
        savingReturn = true
        let interaction = editor.view.isUserInteractionEnabled
        editor.view.isUserInteractionEnabled = false
        // Bound only the optional visual read. The original close/projection runs once even on timeout.
        func finish(_ source: Row?) {
            guard savingReturn else { return }
            savingReturn = false
            editor.view.isUserInteractionEnabled = interaction
            defer { close() }
            guard detail.editPaper === self, composer === editor, !editor.isBeingDismissed,
                  detail.presentedViewController === editor, editor.presentingViewController === detail,
                  editor.editDocumentClearIsCurrent, editor.editingEntry.flatMap(Version.init) == next,
                  Self.commentsIdle(detail), let source else { withdraw(); return }
            proof = source
            guard authorized else { withdraw(); return }
            committed = true
            version = next
            UIView.performWithoutAnimation {
                detail.entry = updated
                detail.renderAll()
                if !Self.plainDetail(detail) || !Self.plainEditor(editor) { interrupted = true }
                detail.view.layoutIfNeeded()
                guard authorized else { withdraw(); return }
                detail.view.accessibilityElementsHidden = false
                detail.view.isHidden = false
            }
        }
        read(updated) { result in
            if case .verified(let source) = result { finish(source) }
            else { finish(nil) }
        }
    }

    static func disableOldHero(in detail: BearyDetailViewController) {
        guard let edge = detail.transitioningDelegate as? BearyEdgeDismissController else { return }
        edge.sharedHeroCandidates = []
        edge.sharedHeroSourceProvider = nil
        edge.sharedHeroTargetProvider = nil
    }

    // Hiding the entire root also covers the reply bar (a sibling of the scroll view),
    // late image completions, title, overlays and accessibility. No hierarchy is copied.
    private func mask(_ detail: BearyDetailViewController) {
        proof = nil
        detail.view.accessibilityElementsHidden = true
        detail.view.isHidden = true
    }

    private func withdraw() {
        guard let detail, detail.editPaper === self else { return }
        withdrawn = true
        Self.disableOldHero(in: detail)
        mask(detail)
        detail.commentReplyBar.isHidden = true
        detail.commentReplyBar.accessibilityElementsHidden = true
        detail.scrollView.isHidden = true
        detail.setContentVisible(false)
        #if DEBUG
        if !presenting, detail.entry.id == "seed-entry-1", BearyScreenshotSeed.isSeedEnabled,
           ProcessInfo.processInfo.arguments.contains("-BearyDetailPaperProbe"),
           detail.view.isHidden, detail.view.accessibilityElementsHidden,
           detail.commentReplyBar.isHidden, detail.commentReplyBar.accessibilityElementsHidden,
           detail.scrollView.isHidden {
            composer?.textView.accessibilityIdentifier = "paper.withdrawn"
        }
        #endif
        finishMotion()
    }

    private var returned = false
    private var retrying = false
    private var restoreContent: (() -> Void)?

    // No permission decision on a timeout. Leave the existing close and retry controls
    // available, never the reply bar, a hero source or an accessible copy of the entry.
    private func offerRetry(_ detail: BearyDetailViewController) {
        mask(detail)
        retrying = true
        guard preparing || returned else { return }
        if restoreContent == nil {
            let edge = detail.transitioningDelegate as? BearyEdgeDismissController
            let source = edge?.sharedHeroSourceProvider
            let target = edge?.sharedHeroTargetProvider
            Self.disableOldHero(in: detail)
            let state = detail.placeholderStateView
            let hidden = detail.view.subviews.filter { $0 !== detail.closeButton && $0 !== state }
                .map { ($0, $0.isHidden, $0.alpha, $0.accessibilityElementsHidden) }
            let elements = detail.view.accessibilityElements
            for (view, _, _, _) in hidden {
                view.isHidden = true
                view.alpha = 0
                view.accessibilityElementsHidden = true
            }
            detail.view.accessibilityElements = [detail.closeButton, state]
            // Keep asynchronous title and reply updates behind an opaque neutral backing.
            let backing = UIView(frame: detail.view.bounds)
            backing.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            backing.backgroundColor = detail.view.backgroundColor ?? .systemBackground
            detail.view.addSubview(backing)
            detail.view.bringSubviewToFront(state)
            detail.view.bringSubviewToFront(detail.closeButton)
            restoreContent = { [weak detail, weak edge] in
                backing.removeFromSuperview()
                edge?.sharedHeroSourceProvider = source
                edge?.sharedHeroTargetProvider = target
                state.isHidden = true
                for (view, wasHidden, alpha, ax) in hidden {
                    view.isHidden = wasHidden
                    view.alpha = alpha
                    view.accessibilityElementsHidden = ax
                }
                detail?.view.accessibilityElements = elements
            }
            state.configure(kind: .error, title: NSLocalizedString("common.load_failed", comment: ""),
                            subtitle: nil, iconName: nil, actionTitle: NSLocalizedString("common.retry", comment: ""),
                            onAction: { [weak self] in self?.revalidate() })
            state.isHidden = false
        }
        detail.view.accessibilityElementsHidden = false
        detail.view.isHidden = false
    }

    private func install(_ result: Result) -> Bool {
        guard let detail, detail.editPaper === self else { return false }
        guard documentCurrent, !withdrawn, !detail.isBeingDismissed else { reject(); return false }
        switch result {
        case .rejected: reject(); return false
        case .busy: offerRetry(detail); return false
        case .verified(let source):
            proof = source
            guard authorized else { offerRetry(detail); return false }
            #if DEBUG
            if interrupted, !motionOwner.active, scope.current, proofOwner.active,
               BearyScreenshotSeed.isSeedEnabled, detail.entry.id == "seed-entry-1",
               ProcessInfo.processInfo.arguments.contains("-PaperLateCloud"),
               ProcessInfo.processInfo.arguments.contains("-BearyDetailPaperProbe") {
                detail.moreButton.accessibilityIdentifier = "paper.rechecked"
            }
            #endif
            restoreContent?()
            restoreContent = nil
            detail.view.accessibilityElementsHidden = false
            detail.view.isHidden = false
            return true
        }
    }

    private func reject() {
        guard let detail, detail.editPaper === self else { return }
        withdraw()
        if preparing || returned { Self.rejectStale(detail) }
    }

    private func revalidate() {
        guard let detail, detail.editPaper === self, readID == nil, !savingReturn, !withdrawn else { return }
        retrying = false
        read(detail.entry) { [weak self] result in
            guard let self else { return }
            if self.composer?.isPublishing == true && !self.committed && !self.returned { return }
            guard self.install(result) else { return }
            if self.preparing || self.returned { self.detail?.editPaper = nil }
        }
    }

    // Rechecked after keyboard retirement, before edge preview and on nonanimated returns.
    func checkReveal() {
        guard let detail, detail.editPaper === self else { return }
        guard !withdrawn, documentCurrent else { reject(); return }
        if !samePage { interrupted = true; finishMotion() }
        if authorized { return }
        if retrying { offerRetry(detail); return }
        mask(detail)
        if animator != nil {
            interrupted = true
            finishMotion()
        }
        // A save owns its own callback. Do not race it with a proof of the old version.
        if readID != nil || savingReturn || (!returned && composer?.isPublishing == true && !committed) { return }
        revalidate()
    }

    func finishReturn() -> Bool {
        guard let detail, detail.editPaper === self else { return true }
        if !preparing { returned = true }
        checkReveal()
        if withdrawn { return false }
        if !preparing, authorized { detail.editPaper = nil }
        return true
    }

    private func visibleBodyWindow(_ body: UITextView, in scroll: UIScrollView) -> UIWindow? {
        guard let window = body.window, !body.isHidden, body.alpha == 1,
              body.bounds.width > 0, body.bounds.height > 0,
              !scroll.isHidden, !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating,
              body.markedTextRange == nil, body.selectedRange.length == 0,
              let text = body.text, !text.isEmpty, !text.contains("\u{FFFC}") else { return nil }
        var ancestor = body.superview
        while let view = ancestor, view !== window {
            guard !view.isHidden, view.alpha == 1 else { return nil }
            ancestor = view.superview
        }
        return window
    }

    private func origin(_ body: UITextView, in scroll: UIScrollView) -> CGPoint? {
        guard let window = visibleBodyWindow(body, in: scroll),
              abs(scroll.contentOffset.y + scroll.adjustedContentInset.top) < 1 else { return nil }
        let caret = body.caretRect(for: body.beginningOfDocument)
        let rect = body.convert(caret, to: window)
        guard rect.height > 0, body.bounds.contains(CGPoint(x: caret.midX, y: caret.midY)),
              scroll.convert(scroll.bounds, to: window).contains(rect),
              window.bounds.contains(rect) else { return nil }
        return CGPoint(x: rect.minX, y: rect.midY)
    }

    private func finishMotion() {
        guard let animator, animator.state == .active else { return }
        animator.stopAnimation(false)
        animator.finishAnimation(at: .end)
    }

    // Replace the page slide for this exact pair. Both real first lines follow the same
    // point at every fraction. The opaque editor supplies the only opacity change.
    func animate(_ context: UIViewControllerContextTransitioning, opening: Bool, duration: TimeInterval) -> Bool {
        checkReveal()
        guard let detail, let composer, detail.editPaper === self, !withdrawn, animator == nil,
              context.viewController(forKey: opening ? .to : .from) === composer,
              context.view(forKey: opening ? .to : .from) === composer.view,
              context.view(forKey: opening ? .from : .to) === detail.view,
              !context.isInteractive, motionAllowed, samePage,
              Self.plainDetail(detail), Self.plainEditor(composer),
              (opening ? (!opened && !committed) : (opened && committed)),
              composer.traitCollection.preferredContentSizeCategory == detail.traitCollection.preferredContentSizeCategory,
              composer.view.window === detail.view.window, composer.view.transform.isIdentity,
              composer.view.alpha == 1, detail.view.transform.isIdentity, detail.view.alpha == 1,
              composer.editDocumentClearTicket == ticket, composer.editingEntry.flatMap(Version.init) == version,
              !composer.isPublishing, composer.textView.text == detail.entry.content,
              detail.bodyLabel.text == composer.textView.text,
              (composer.headlineField.text ?? "") == (detail.entry.title ?? ""),
              composer.contentView.transform.isIdentity, detail.contentColumnView.transform.isIdentity else { return false }
        detail.view.layoutIfNeeded()
        guard abs(detail.bodyLabel.bounds.width - composer.textView.bounds.width) <= 1,
              let a = origin(detail.bodyLabel, in: detail.scrollView),
              let b = origin(composer.textView, in: composer.scrollView),
              abs(a.x - b.x) <= 1, abs(a.y - b.y) <= 64, authorized else { return false }

        let delta = CGAffineTransform(translationX: b.x - a.x, y: b.y - a.y)
        func apply(editorVisible: Bool) {
            detail.contentColumnView.transform = editorVisible ? delta : .identity
            composer.contentView.transform = editorVisible ? .identity : delta.inverted()
            composer.view.alpha = editorVisible ? 1 : 0
        }
        apply(editorVisible: !opening)
        let motion = UIViewPropertyAnimator(duration: duration, curve: opening ? .easeOut : .easeIn) {
            apply(editorVisible: opening)
        }
        animator = motion
        motion.addCompletion { [weak self, weak motion] _ in
            let completed = !context.transitionWasCancelled
            if let self, let motion, self.animator === motion, detail.editPaper === self {
                self.animator = nil
                #if DEBUG
                if opening { BearyScreenshotSeed.paperEndpointFault(detail.entry, editor: composer) }
                #endif
                self.checkReveal()
                let endpoint = completed && self.authorized && self.motionAllowed && self.samePage
                    && Self.plainDetail(detail) && Self.plainEditor(composer)
                    && composer.editDocumentClearTicket == self.ticket
                    && composer.editingEntry.flatMap(Version.init) == self.version
                if opening { self.opened = endpoint }
                detail.contentColumnView.transform = .identity
                composer.contentView.transform = .identity
                composer.view.alpha = 1
                #if DEBUG
                if endpoint, BearyScreenshotSeed.isSeedEnabled,
                   ProcessInfo.processInfo.arguments.contains("-BearyDetailPaperProbe") {
                    // Only the live pair reaching its endpoint can satisfy the UI test.
                    if opening {
                        if BearyScreenshotSeed.paperCommentChecks(entry: detail.entry) {
                            composer.textView.accessibilityIdentifier = "paper.editor"
                        }
                    }
                    else { detail.moreButton.accessibilityIdentifier = "paper.saved" }
                }
                #endif
            }
            context.completeTransition(completed)
        }
        motion.startAnimation()
        return true
    }
}

extension BearyComposerViewController: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        guard presentationController.presentedViewController === self, canBeginEdgeCancel() else { return }
        _ = didTapCancel()
    }
}
