import UIKit

// O-2 拆分：占位/失败态＋取数决策＋重试拉取（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController {

    /// 头行间距对照表（2026-12-06 头行只剩时间一行后）：
    /// @→时间 4、时间→标题 6；头行→正文栈 12（紧贴标题下方，取规范标题→正文档 12；
    /// 2026-12-10 Li 定，时间线同款；原 16 有标题／14 无标题，该槽位改动须走规范同步），由正文栈顶
    /// required ≥ 约束定（见 buildLayout）；
    /// 正文→图片 14、图片→引用 12、引用→定位 12、定位→标签 12、标签→回应行 14；
    /// 批 E 位置行插在引用卡与操作行之间（无位置时整组隐藏、不留空行）；
    /// 头行顶：@ 行藏时 16、显时 17。
    func updateDiaryStackSpacing() {
        // @ 行显隐的 1pt 差值保留（16／17），只改基线不改相对行为。
        let titleInHeader = !titleLabel.isHidden
        if recipientRow.isHidden {
            if recipientRow.superview != nil {
                headerStack.removeArrangedSubview(recipientRow)
                recipientRow.removeFromSuperview()
            }
            headerStackTopConstraint?.isActive = true
            headerStackTopConstraint?.constant = 16
        } else {
            if recipientRow.superview == nil {
                headerStack.insertArrangedSubview(recipientRow, at: 0)
            }
            headerStack.setCustomSpacing(4, after: recipientRow)
            headerStackTopConstraint?.isActive = true
            headerStackTopConstraint?.constant = 17
        }
        titleZeroHeightConstraint?.isActive = titleLabel.isHidden
        // 日期行已删（2026-12-15）：@ 行→标题间距在此定（无 @ 行时
        // 栈自动忽略该间距，标题顶距走 headerStackTopConstraint）。
        if recipientRow.superview == headerStack {
            headerStack.setCustomSpacing(titleInHeader ? 6 : 0, after: recipientRow)
        }
        // 正文紧贴头行下方：头行→正文栈间距取规范标题→正文档 12（原 16 有标题／
        // 14 无标题，见规范 §3；该槽位改动须走规范同步）。正文顶即头行底 + 12。
        let headerBodyGap: CGFloat = BearySpace.sm
        bodyStackTopFromHeaderConstraint?.constant = headerBodyGap
        // 正文→图片 14（ChatGPT 间距跟进，#904 为 10）：正文与图片条直接相邻。
        bodyStack.setCustomSpacing(14, after: bodyLabel)
        // 图片→定位 12（ChatGPT 间距跟进）：图片条与定位行中间隔着引用卡，
        // 两段相邻间距（图片→引用、引用→定位）各取 12（天气已并进定位行）；
        // 九宫格档时内联网格占图片条的位置，图片区→引用卡同样取 12。
        // 轮播档：图片条→圆点行 8、圆点行→引用卡 12；其余档图片条→引用卡仍 12。
        // 图下留白加大（2026-12-15 Li 定）：图片区→下行 12→16
        // （轮播仍先接圆点行 8，圆点→下行 12→16）。
        bodyStack.setCustomSpacing(imageCarousel.isActive ? BearyImageCarousel.dotsTopSpacing : BearySpace.lg, after: imageStripPlaceholder)
        bodyStack.setCustomSpacing(BearySpace.lg, after: carouselDotsView)
        // 视频→语音 12（与图片条→定位行同款；视频隐藏时栈自动忽略该间距，不留空隙）。
        bodyStack.setCustomSpacing(12, after: videoPlayerView)
        // 语音→图片条 12（同款；语音隐藏时栈自动忽略该间距，不留空隙）。
        bodyStack.setCustomSpacing(12, after: voicePlayerView)
        bodyStack.setCustomSpacing(12, after: inlineGridView)
        // 引用→定位 12→16、定位→下行 12→18（2026-12-15 Li 定图下
        // 地址天气与分割线留白加大；任一行隐藏时栈自动忽略间距）。
        bodyStack.setCustomSpacing(BearySpace.lg, after: quoteView)
        bodyStack.setCustomSpacing(18, after: detailLocationStack)
        // 回应行→评论分割线 20→24（评论区仅作者本人可见，藏时栈自动压零）。
        bodyStack.setCustomSpacing(BearySpace.xxl, after: emoteFlowView)
    }

    /// 内容区（头行 + 正文栈）整体显隐：占位／失败态整藏，
    /// 恢复时 ⋯ 显隐由 refreshAuthorActions 重算（不由本函数定）。
    func setContentVisible(_ visible: Bool) {
        headerStack.isHidden = !visible
        bodyStack.isHidden = !visible
        // 图片条是 contentColumnView 子视图（撑满屏宽占位制），不在
        // bodyStack 内，占位态须单独藏；恢复时按 renderImages 记的
        // 本应显示态还原，不重跑渲染。
        imagesScrollView.isHidden = visible ? !imageStripShouldShow : true
        if !visible {
            topCenterLabel.alpha = 0
            topCenterLabel.isAccessibilityElement = false
        }
        if visible {
            refreshAuthorActions()
            updateDiaryStackSpacing()
        } else {
            moreButton.isHidden = true
        }
    }

    func buildPlaceholderState() {
        placeholderStateView.translatesAutoresizingMaskIntoConstraints = false
        placeholderStateView.isHidden = true
        // 占位不进右列：整页居中只显一句（mock 私密占位屏同款）。
        // 审计 P1-2：左右各留至少 24pt 边界、多行居中，锚在安全区内居中；
        // BearyStateView 副文案本身多行居中（numberOfLines = 0）。
        // 失败态与占位共用本视图布局，一并受益，不另起一套。
        view.addSubview(placeholderStateView)
        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            placeholderStateView.centerXAnchor.constraint(equalTo: safeArea.centerXAnchor),
            placeholderStateView.centerYAnchor.constraint(equalTo: safeArea.centerYAnchor, constant: BearyStateView.opticalCenterYOffset),
            placeholderStateView.leadingAnchor.constraint(greaterThanOrEqualTo: safeArea.leadingAnchor, constant: 24),
            placeholderStateView.trailingAnchor.constraint(lessThanOrEqualTo: safeArea.trailingAnchor, constant: -24),
        ])
    }

    // MARK: - 渲染

    /// 本地优先收窄：社交可见性已删，占位不再按 visibility 分私密／公开，
    /// 一律通用句「这篇日记找不到了」；参数保留只为调用方签名不变。
    func showPlaceholder(visibility: String? = nil) {
        // 占位仅一句文案，不带标题／封面／时间／作者名；内容栈整藏。
        // 文案每次显式配齐：同一视图多态共用，配齐防串味；无插图、无动作钮。
        let subtitle = NSLocalizedString("detail.entry_not_visible", comment: "")
        placeholderStateView.configure(kind: .empty, title: nil, subtitle: subtitle, iconName: nil, actionTitle: nil)
        setContentVisible(false)
        placeholderStateView.isHidden = false
    }

    /// B1：取数失败分流——明确无权限/找不到即已不可见（撤下全文）；
    /// 其余（弱网/服务端错/解码失败）沿用旧内容（见 showFetchFailed）。
    /// 401 不在此列：会话失效走全局未登录处理，旧内容先保留。
    static func isExplicitlyGone(_ error: APIError) -> Bool {
        if case .notFound = error { return true }
        return error.isPermissionDenied
    }

    /// 本地优先（2026-12-13 紧急修复）：发布已不走服务端，本地独有／
    /// iCloud／LAN／WebDAV 同步篇服务端可能根本没有此 id，详情补拉
    /// fetchEntry 必 404——此前直接走 showBecameInvisible 把本地全文
    /// 撤掉（「这篇日记现在看不到了」但日记没删）。本机日文件是
    /// 权威：当前账号桶（游客走本地桶）按 id 查到该篇，即不发服务端
    /// 补拉、服务端回包也不得撤全文。暗格篇仍在日文件、照常显示
    /// （进暗格列表已过 Face ID 门，上锁篇进详情前另有验锁门）；
    /// 回收站篇已移出日文件，查不到、原占位口径不变；非本人篇不在
    /// 本人桶里，同样不变。同步读盘：优先按 createdAt 只读当
    /// 日文件，查不到再全桶按 id 找（坏日跳过版兜底，坏日里的篇
    /// 查不到不等于不存在，见 hasLocalAuthority 的本人全文兜底）。
    static func localStoredEntry(id: String, createdAt: Int? = nil, tzName: String? = nil, authorId: Int? = nil) -> Entry? {
        guard !id.isEmpty else { return nil }
        var buckets = [SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId]
        // 登录后游客篇尚未并入账号桶时仍在本地桶，作者为本地桶号才查它，
        // 切号后前账号的篇不在当前桶、不误放行。
        if authorId == SessionManager.localAccountId, !buckets.contains(SessionManager.localAccountId) {
            buckets.append(SessionManager.localAccountId)
        }
        for bucket in buckets {
            // 日文件按 createdAt＋篇时区定日（groupByDay 同口径）：当
            // 日文件读得到却没这篇，即不在本桶，不再全桶扫描卡主线程；
            // 当日文件缺失／损坏或无 createdAt（id-only 入口）才全桶找。
            var dayFileLoaded = false
            if let createdAt, let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: tzName),
               let dayEntries = BearyEntrySyncStore.loadDay(accountId: bucket, dayKey: dayKey) {
                dayFileLoaded = true
                if let hit = dayEntries.first(where: { $0.id == id }) {
                    return hit
                }
            }
            if dayFileLoaded { continue }
            if let hit = BearyEntrySyncStore.loadEntries(accountId: bucket, byIds: [id])?.first(where: { $0.id == id }) {
                return hit
            }
            if let hit = BearyEntrySyncStore.loadReadableEntries(accountId: bucket, byIds: [id])?.first(where: { $0.id == id }) {
                return hit
            }
        }
        return nil
    }

    /// 本地权威判定：日文件命中即权威；日文件一时查不到（坏日／刚
    /// 发布未落盘）时，本人非占位全文（本地独有标记或带正文／标题／
    /// 媒体）同样不许服务端 404 撤下——作者须与当前账号对上（游客
    /// 本地桶号亦可），isMine 只在缺作者 ID 时兜底，与
    /// decideFetchedDetail 同口径，旧会话标记不给新账号放行。
    static func hasLocalAuthority(_ entry: Entry) -> Bool {
        guard let id = entry.id, !id.isEmpty else { return false }
        // 作者明确是别人时不在本人桶里，直接判无权威、不扫盘。
        if let authorId = entry.authorId,
           authorId != SessionManager.localAccountId,
           authorId != SessionManager.shared.currentUser?.id {
            return false
        }
        if localStoredEntry(id: id, createdAt: entry.createdAt, tzName: entry.tzName, authorId: entry.authorId) != nil {
            return true
        }
        guard entry.placeholder != true else { return false }
        let viewerId = SessionManager.shared.currentUser?.id
        let isOwn: Bool
        if let authorId = entry.authorId {
            isOwn = authorId == SessionManager.localAccountId || (viewerId != nil && authorId == viewerId)
        } else {
            isOwn = entry.isMine == true
        }
        guard isOwn else { return false }
        if entry.isLocalOnlyEntry { return true }
        let hasText = !(entry.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasText || !(entry.images ?? []).isEmpty || entry.videoKey != nil
    }

    /// 本地有权威时恢复／保持全文显示：占位模型先换回日文件全文再
    /// 全量渲染（占位摘要没有正文，只清旗会显空页）；已是全文时只
    /// 摘占位层、恢复内容栈。返回 false 表示本地无权威，调用方走
    /// 原占位口径。
    @discardableResult
    func restoreLocalContentIfAvailable() -> Bool {
        guard Self.hasLocalAuthority(entry) else { return false }
        if entry.placeholder == true, let id = entry.id,
           let stored = Self.localStoredEntry(id: id, createdAt: entry.createdAt, tzName: entry.tzName, authorId: entry.authorId) {
            entry = stored
            entry.placeholder = false
            placeholderStateView.isHidden = true
            renderAll()
        } else {
            entry.placeholder = false
            placeholderStateView.isHidden = true
            setContentVisible(true)
        }
        clearStaleRetryState()
        return true
    }

    /// B1：详情取数成功回包的统一裁决（首开补拉 gotoEntryImmediately 与
    /// 手动重试 retryFetchDetail 共用；与 routeFetchedEntry 同口径）：
    /// 作者直更、占位直更；其余（非本人）一律转占位，不再区分公开／仅好友。
    static func decideFetchedDetail(_ fetched: Entry, completion: @escaping (DetailFetchDecision) -> Void) {
        let viewerId = SessionManager.shared.currentUser?.id
        // R22-A1（#1108）：authorId 在时以它为准；isMine 只在缺作者 ID 时兜底——
        // 旧会话的 isMine=true 绝不能给新账号放行私密篇。
        let viewerIsAuthor: Bool
        if let authorId = fetched.authorId {
            viewerIsAuthor = viewerId != nil && authorId == viewerId
        } else {
            viewerIsAuthor = fetched.isMine == true
        }
        if viewerIsAuthor {
            completion(.show(fetched, isMutualFriend: false))
            return
        }
        if fetched.placeholder == true {
            completion(.show(fetched, isMutualFriend: false))
            return
        }
        var placeholderEntry = fetched
        placeholderEntry.placeholder = true
        completion(.showPlaceholder(placeholderEntry))
    }

    func showFetchFailed() {
        // 本地有权威时不进失败态：全文就在本机，补拉失败与显示无关。
        if restoreLocalContentIfAvailable() { return }
        if entry.placeholder != true {
            showStaleBanner()
            return
        }
        // G7 失败态统一：无内容可留时不再只弹 4 秒即消失的 toast，改页内
        // BearyStateView 错误态＋重试钮（与各页失败态同一套）；占位视图
        // 本就是屏中居中布局（见 buildPlaceholderState），与占位共用。
        placeholderStateView.configure(kind: .error, title: NSLocalizedString("common.load_failed", comment: ""), subtitle: NSLocalizedString("common.load_failed_subtitle", comment: ""), iconName: "icon_wifi_off", actionTitle: NSLocalizedString("common.retry", comment: ""), onAction: { [weak self] in self?.retryFetchDetail() })
        setContentVisible(false)
        placeholderStateView.isHidden = false
    }

    /// B1：回包/失败已明确本篇不可见（无权限/找不到）时撤下全文：
    /// 模型立占位旗、内容栈整藏、显过渡占位“这篇日记找不到了”。
    /// 弱网失败不走这里（见 showFetchFailed，保留旧内容）。
    func showBecameInvisible() {
        // 本地有权威绝不撤全文：服务端 404／无权限只说明服务端没有
        // 这篇（本地独有／同步篇），不说明日记被删（2026-12-13）。
        if restoreLocalContentIfAvailable() { return }
        entry.placeholder = true
        placeholderStateView.configure(kind: .empty, title: nil, subtitle: NSLocalizedString("detail.entry_unavailable", comment: ""), iconName: nil, actionTitle: nil)
        setContentVisible(false)
        placeholderStateView.isHidden = false
    }

    /// 展示审计 G4-14：失败提示改轻量形式——标题上方不再常驻横幅，改 toast
    /// “显示的是上次的内容”＋“重试”动作；重试中只拦连点，正文与其它区域
    /// 一字不动；成功后 toast 自带消失，无需 hide。重试失败回来时
    /// showFetchFailed 再调本方法，届时重试旗已落定，重新弹出 toast。
    func showStaleBanner() {
        guard entry.placeholder != true else { return }
        setStaleBannerRetrying(false)
        BearyToast.show(in: view, message: NSLocalizedString("common.showing_previous_content", comment: ""), actionTitle: NSLocalizedString("common.retry", comment: ""), action: { [weak self] in self?.staleBannerRetryTapped() })
    }

    /// 展示审计 G4-14：横幅已撤，只剩重试旗——回包明确不可见或补齐成功时清掉，
    /// 避免重试失败后 toast 不再弹出。
    func clearStaleRetryState() {
        setStaleBannerRetrying(false)
    }

    /// 第 22 轮 C2：横幅重试——重试中只更新这条（按钮置灰、“重试中”），
    /// 正文与其它区域一字不动；成功由 update(with:) 收横幅，失败回横幅可点按态。
    @objc func staleBannerRetryTapped() {
        guard !staleBannerRetrying else { return }
        setStaleBannerRetrying(true)
        retryFetchDetail()
    }

    func setStaleBannerRetrying(_ retrying: Bool) {
        staleBannerRetrying = retrying
    }

    /// 详情失败重试：与 SceneDelegate 后台补齐同一可见性门（作者直更、
    /// 占位直更、拉黑转占位、公开且作者可定直更、公开但定不出作者不动、
                        // 轻提示，toast 重试钮仍在。
    /// 内容始终保留，不回全页失败态。
    func retryFetchDetail() {
        // 本地有权威不补拉：全文以本机日文件为准，服务端可能没有
        // 此 id（本地独有／同步篇），补拉只会 404 误撤（2026-12-13）。
        if restoreLocalContentIfAvailable() { return }
        guard let entryId = entry.id, !entryId.isEmpty else {
            showFetchFailed()
            return
        }
        // R22-A1：发起时固定账号与会话代次（只读 BearyAPI.shared.authEpoch／
        // authAccountId，不动 SessionManager 私有成员；传输层不丢弃成功回包，
        // 比对只在调用方做）。回包先复核会话与日记 ID 再展示／落盘。
        let requestEpoch = BearyAPI.shared.authEpoch
        let requestAccountId = BearyAPI.shared.authAccountId
        // B3：发补拉时记下各互动字段当前值；回包合并时只合并期间没有变化的字段。
        let retryBaseline = captureSupplementBaseline()
        BearyAPI.shared.fetchEntry(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // R22-A1：切号后旧回包直接丢弃，不更新、不写盘、不 toast。
                guard requestEpoch == BearyAPI.shared.authEpoch,
                      requestAccountId == BearyAPI.shared.authAccountId,
                      requestAccountId == SessionManager.shared.currentUser?.id else { return }
                switch result {
                case .failure(let error):
                    // B1：明确无权限/找不到即撤下全文；弱网等失败保留旧内容＋轻提示。
                    if Self.isExplicitlyGone(error) {
                        self.showBecameInvisible()
                    } else {
                        self.showFetchFailed()
                    }
                    return
                case .success(let fetched):
                    guard fetched.id == entryId else { return }
                    // B1：与首开补拉同一裁决（本人直更，非本人占位）。
                    Self.decideFetchedDetail(fetched) { [weak self] decision in
                        guard let self = self else { return }
                        // R22-A1：互关校验是异步回包，裁决到达时再验一次会话；
                        // 旧会话的结论不得写进新账号页面。
                        guard requestEpoch == BearyAPI.shared.authEpoch,
                              requestAccountId == BearyAPI.shared.authAccountId,
                              requestAccountId == SessionManager.shared.currentUser?.id else { return }
                        switch decision {
                        case .show(let updatedEntry, _):
                            self.update(with: updatedEntry, baseline: retryBaseline)
                        case .showPlaceholder(let placeholderEntry):
                            self.update(with: placeholderEntry, baseline: retryBaseline)
                        case .keepContent:
                            // 公开但定不出作者：保留旧内容，回到失败轻提示，toast 重试钮仍在。
                            self.showFetchFailed()
                        }
                    }
                }
            }
        }
    }
}
