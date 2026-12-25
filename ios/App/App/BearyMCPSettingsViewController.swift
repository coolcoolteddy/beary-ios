import UIKit

extension BearyMCPKeyMetadataCache.Owner {
    static func capture() -> Self? {
        let manager = SessionManager.shared
        guard Thread.isMainThread, manager.identityResolved,
              let id = manager.currentUser?.id, id > 0,
              BearyAPI.shared.authAccountId == id else { return nil }
        return Self(accountId: id, session: manager.currentSessionGeneration, epoch: manager.currentAuthEpoch)
    }
    func isCurrent() -> Bool { Self.capture() == self }
}

/// The management credential is request-local and never put into cache DTOs.
struct BearyMCPKeyRequestScope {
    let owner: BearyMCPKeyMetadataCache.Owner
    let token: String
    let credentialDigest: Data
    static func capture(owner: BearyMCPKeyMetadataCache.Owner) -> Self? {
        guard owner.isCurrent(), !SessionManager.shared.authUnknown,
              SessionManager.shared.hasCurrentConfirmedMeCredential(accountId: owner.accountId, epoch: owner.epoch),
              let token = SessionManager.shared.currentSessionToken(),
              let digest = SessionManager.shared.currentMCPCredentialDigest(),
              digest == BearyMCPKeyMetadataCache.digestCredential(token) else { return nil }
        return Self(owner: owner, token: token, credentialDigest: digest)
    }
    func isCurrent() -> Bool {
        owner.isCurrent() && !SessionManager.shared.authUnknown
            && SessionManager.shared.hasCurrentConfirmedMeCredential(accountId: owner.accountId, epoch: owner.epoch)
            && SessionManager.shared.currentSessionToken() == token
            && SessionManager.shared.currentMCPCredentialDigest() == credentialDigest
    }
}

/// 设置页「MCP」：管理给豆包等 MCP 客户端用的密钥（2026-12-09 Li 定，服务端已上线）。
/// 接入地址＋密钥列表＋新建／删除；完整密钥只在建好那一刻当页显示一次，
/// 离开本页即不再显示，不写盘、不记日志。
final class BearyMCPSettingsViewController: BearySettingsSubpageViewController {
    /// key 列表（nil = 还没拉到；空数组 = 已确认没有）。
    private var keys: [MCPKeyItem]?
    private var keysFailed = false
    private var keyListTask: URLSessionDataTask?
    /// 请求代次：旧请求后返回不盖新结果、不误触发同步启停。
    private var keysGeneration = 0
    private var callsGeneration = 0
    /// 刚建好的完整 key（只留内存，离开本页即丢弃）。
    private var freshKey: String?
    private var freshScope: RequestScope?
    private var pageOwner: Owner?
    private var pageID = UUID()
    private var visible = false
    private var mutationTicket: BearyMCPKeyMetadataCache.Ticket?

    private typealias Owner = BearyMCPKeyMetadataCache.Owner
    private typealias RequestScope = BearyMCPKeyRequestScope
    /// 新建在途（防重复点按）。
    private var isCreatingKey = false
    /// 调用记录（nil = 还没拉到；只元数据 time/tool/status）。
    private var calls: [MCPCallItem]?
    private var callsFailed = false
    /// 「发给 Agent」pill 复制反馈态（放页面状态，render 重建后仍一致）。
    private var sendFlashSuccess: Bool?
    private var sendFlashToken = 0

    init() { super.init(title: NSLocalizedString("settings.security.mcp_title", comment: "")) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(ownerChanged), name: BearyAPI.authEpochDidChange, object: nil)
        center.addObserver(self, selector: #selector(ownerChanged), name: .bearyUserDidChange, object: nil)
        center.addObserver(self, selector: #selector(ownerChanged), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(retireForBackground), name: UIApplication.willResignActiveNotification, object: nil)
        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        clearFreshKey()
        bindCurrentPage()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        clearFreshKey()
        // The create/confirm sheet is still part of this page. Only actual
        // departure retires the presentation that authorized that action.
        if isBeingDismissed || isMovingFromParent || navigationController?.isBeingDismissed == true {
            visible = false
            retirePage()
        } else { render() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if view.window == nil { visible = false; retirePage() }
    }

    private func clearFreshKey() {
        freshKey = nil
        freshScope = nil
    }

    private func retirePage() {
        pageID = UUID()
        pageOwner = nil
        keysGeneration += 1
        callsGeneration += 1
        keyListTask?.cancel()
        keyListTask = nil
        // Remote mutation completion releases its own admission even if this
        // presentation is gone; do not retire another instance's newer ticket.
        mutationTicket = nil
        isCreatingKey = false
        keys = nil
        calls = nil
        keysFailed = false
        callsFailed = false
        sendFlashSuccess = nil
        sendFlashToken += 1
        clearFreshKey()
        if isViewLoaded { render() }
    }

    @objc private func retireForBackground() { retirePage() }

    @objc private func ownerChanged() {
        if pageOwner?.isCurrent() != true || freshScope.map({ !$0.isCurrent() }) == true {
            retirePage()
            if visible && UIApplication.shared.applicationState == .active { bindCurrentPage() }
        }
    }

    private func bindCurrentPage() {
        guard visible, UIApplication.shared.applicationState == .active, let owner = Owner.capture() else { retirePage(); return }
        if pageOwner != owner {
            retirePage()
            pageOwner = owner
            keys = BearyMCPKeyMetadataCache.load(accountId: owner.accountId)
        }
        refreshKeys()
        refreshCalls()
        render()
    }

    private func request() -> RequestScope? {
        guard visible, let owner = pageOwner else { return nil }
        return RequestScope.capture(owner: owner)
    }

    private func permitsPresentation(_ scope: RequestScope, page: UUID) -> Bool {
        visible && pageID == page && pageOwner == scope.owner && scope.isCurrent()
    }

    /// Network completion may never select an account from current state.
    private func refreshKeys() {
        guard let scope = request(), let ticket = BearyMCPKeyMetadataCache.beginList(owner: scope.owner, credentialDigest: scope.credentialDigest) else { return }
        keysGeneration += 1
        let generation = keysGeneration
        let page = pageID
        keyListTask?.cancel()
        keyListTask = BearyAPI.shared.mcpKeyList(token: scope.token) { [weak self] result in
            DispatchQueue.main.async {
                defer { BearyMCPKeyMetadataCache.abort(ticket) }
                guard let self, generation == self.keysGeneration,
                      self.permitsPresentation(scope, page: page) else { return }
                self.keyListTask = nil
                switch result {
                case .success(let resp):
                    guard let rows = resp.keys, let items = BearyMCPKeyMetadataCache.validatedKeys(rows) else { self.keysFailed = true; self.render(); return }
                    guard BearyMCPKeyMetadataCache.publishList(rows, ticket: ticket, mayCommit: { scope.isCurrent() }) else {
                        self.keys = BearyMCPKeyMetadataCache.load(accountId: scope.owner.accountId)
                        self.keysFailed = true
                        self.render()
                        return
                    }
                    self.keys = items
                    self.keysFailed = false
                    BearyMCPInboxSync.shared.kick(userId: scope.owner.accountId)
                case .failure:
                    if self.keys?.isEmpty != true { self.keysFailed = true }
                }
                self.render()
            }
        }
    }

    private func refreshCalls() {
        guard let scope = request() else { return }
        callsGeneration += 1
        let generation = callsGeneration
        let page = pageID
        BearyAPI.shared.mcpCallList(token: scope.token) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, generation == self.callsGeneration, self.permitsPresentation(scope, page: page) else { return }
                switch result {
                case .success(let items): self.calls = items; self.callsFailed = false
                case .failure: self.callsFailed = true
                }
                self.render()
            }
        }
    }

    private func render() {
        if pageOwner?.isCurrent() != true { keys = nil; calls = nil; clearFreshKey() }
        if freshScope?.isCurrent() != true { clearFreshKey() }
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 接入地址行（带标签＋复制按钮，不再裸 URL）。
        let endpointRow = BearySettingsUI.makeCopyRow(text: NSLocalizedString("settings.security.mcp_endpoint", comment: ""), target: self, action: #selector(endpointCopyTapped(_:)))
        contentStack.addArrangedSubview(makeGroupCard(
            title: NSLocalizedString("settings.security.mcp_endpoint_title", comment: ""),
            rows: [endpointRow]))

        // 刚建好的完整 key（只显示一次，附复制按钮）。
        if let freshKey = freshKey {
            let keyRow = BearySettingsUI.makeCopyRow(text: freshKey, target: self, action: #selector(freshKeyCopyTapped(_:)))
            contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("settings.security.mcp_new_key", comment: ""), rows: [keyRow]))
        }

        // 密钥列表：新建行＋每行一把密钥（名字／前缀／创建时间／最后使用／权限；调用次数只在下方调用记录看）。
        var keyRows: [UIView] = []
        let createDetail: String?
        if keysFailed {
            createDetail = NSLocalizedString("settings.security.mcp_list_failed", comment: "")
        } else if let keys = keys {
            // 已确认一把未吊销 key 都没有：明示未连接（刚建好
            // key 当页展示期间不算未连接）。
            createDetail = keys.isEmpty
                ? NSLocalizedString(freshKey == nil
                    ? "settings.security.mcp_not_connected"
                    : "settings.security.mcp_empty", comment: "")
                : nil
        } else {
            createDetail = nil
        }
        let createButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.security.mcp_create", comment: ""), target: self, action: #selector(createTapped))
        keyRows.append(bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.security.mcp_create", comment: ""), detail: createDetail), button: createButton))
        if let keys = keys {
            for item in keys where item.revokedAt == nil {
                let nameLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0, lineBreakMode: .byTruncatingTail)
                nameLabel.text = item.name.nonBlank ?? NSLocalizedString("settings.security.mcp_title", comment: "")
                var details: [String] = []
                if let prefix = item.keyPrefix, !prefix.isEmpty {
                    details.append(prefix + "…")
                }
                if let createdAt = item.createdAt, createdAt > 0 {
                    details.append(String(format: NSLocalizedString("settings.security.mcp_created_on", comment: ""), BearyLocalizedDate.shortDateTimeString(from: Date(millisecondsSince1970: createdAt))))
                }
                if let lastUsedAt = item.lastUsedAt, lastUsedAt > 0 {
                    details.append(String(format: NSLocalizedString("settings.security.mcp_last_used", comment: ""), BearyLocalizedDate.shortDateTimeString(from: Date(millisecondsSince1970: lastUsedAt))))
                } else {
                    details.append(NSLocalizedString("settings.security.mcp_never_used", comment: ""))
                }
                details.append(NSLocalizedString(item.scope == "read" ? "settings.security.mcp_scope_read" : "settings.security.mcp_scope_write", comment: ""))
                let detailLabel = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
                detailLabel.text = details.joined(separator: "\n")
                let textStack = UIStackView(arrangedSubviews: [nameLabel, detailLabel])
                textStack.axis = .vertical
                textStack.spacing = BearySpace.xs
                textStack.alignment = .fill
                let deleteButton = UIButton(type: .custom)
                deleteButton.setTitle(NSLocalizedString("settings.security.mcp_delete", comment: ""), for: .normal)
                deleteButton.setTitleColor(BearyColors.destructiveText, for: .normal)
                deleteButton.titleLabel?.font = BearyDynamicType.secondaryFont()
                deleteButton.titleLabel?.adjustsFontForContentSizeCategory = true
                deleteButton.accessibilityLabel = NSLocalizedString("settings.security.mcp_delete", comment: "")
                if let id = item.id {
                    deleteButton.accessibilityIdentifier = String(id)
                }
                deleteButton.addTarget(self, action: #selector(deleteTapped(_:)), for: .touchUpInside)
                // 长名字／详情不得把删除钮挤出卡外（同复制行口径）。
                deleteButton.setContentCompressionResistancePriority(.required, for: .horizontal)
                deleteButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                let row = UIStackView(arrangedSubviews: [textStack, bearySettingsRowSpacer(), deleteButton])
                row.translatesAutoresizingMaskIntoConstraints = false
                row.axis = .horizontal
                row.spacing = BearySpace.md
                row.alignment = .center
                keyRows.append(row)
            }
        }
        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("settings.security.mcp_keys_title", comment: ""), rows: keyRows))

        // 发给 Agent（2026-12-15 Li 定预览 v3）：一句话＋指南链接＋密钥，
        // 复制后发给 agent 照指南接入。刚新建时复制带完整密钥（只在内存），
        // 平时密钥另行发；一把可用密钥都没有时 pill 先引导新建，不复制占位。
        contentStack.addArrangedSubview(makeSendToAgentSection())

        // 调用记录：最近在前，只显时间／工具／状态（元数据）。
        var callRows: [UIView] = []
        if callsFailed {
            let label = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
            label.text = NSLocalizedString("settings.security.mcp_calls_failed", comment: "")
            let retryButton = BearyButton.retryInline()
            retryButton.addTarget(self, action: #selector(callsRetryTapped), for: .touchUpInside)
            retryButton.bearyAddPressFeedback()
            callRows.append(label)
            callRows.append(retryButton)
        } else if let calls = calls {
            if calls.isEmpty {
                let label = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
                label.text = NSLocalizedString("settings.security.mcp_calls_empty", comment: "")
                callRows.append(label)
            }
            for call in calls.prefix(50) {
                let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0, lineBreakMode: .byTruncatingTail)
                titleLabel.text = call.tool.nonBlank ?? NSLocalizedString("settings.security.mcp_title", comment: "")
                var details: [String] = []
                if let time = call.time, time > 0 {
                    details.append(BearyLocalizedDate.shortDateTimeString(from: Date(millisecondsSince1970: time)))
                }
                if let status = call.status.nonBlank {
                    details.append(Self.localizedCallStatus(status))
                }
                let detailLabel = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
                detailLabel.text = details.joined(separator: " · ")
                let textStack = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
                textStack.axis = .vertical
                textStack.spacing = BearySpace.xs
                textStack.alignment = .fill
                callRows.append(textStack)
            }
        }
        if !callRows.isEmpty {
            contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("settings.security.mcp_calls_title", comment: ""), rows: callRows))
        }
    }

    /// 调用状态本地化：服务端英文状态词映射中文，未知原样显示
    /// 不编造。
    private static func localizedCallStatus(_ status: String) -> String {
        switch status.lowercased() {
        case "ok", "success", "succeeded", "completed":
            return NSLocalizedString("settings.security.mcp_call_status_ok", comment: "")
        case "error", "failed", "failure":
            return NSLocalizedString("settings.security.mcp_call_status_failed", comment: "")
        case "pending", "queued":
            return NSLocalizedString("settings.security.mcp_call_status_pending", comment: "")
        default:
            return status
        }
    }

    @objc private func callsRetryTapped() {
        callsFailed = false
        calls = nil
        render()
        refreshCalls()
    }

    // MARK: - 发给 Agent

    /// 有没有可用密钥（未作废）；列表还没拉到时按有处理，避免误导新建。
    private var hasUsableKey: Bool {
        if freshKey != nil { return true }
        guard let keys = keys else { return true }
        return keys.contains { $0.revokedAt == nil }
    }

    private func makeSendToAgentSection() -> UIView {
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        titleLabel.text = NSLocalizedString("settings.security.mcp_send_title", comment: "")

        // pill 视觉高 28，触达区撑到 44（背景层内缩 8 上下）。
        let pillButton = UIButton(type: .custom)
        pillButton.translatesAutoresizingMaskIntoConstraints = false
        let pillTitle: String
        if let sendFlashSuccess = sendFlashSuccess {
            pillTitle = NSLocalizedString(sendFlashSuccess ? "settings.security.mcp_send_copied" : "settings.security.mcp_send_copy_failed", comment: "")
        } else if hasUsableKey {
            pillTitle = NSLocalizedString("common.copy", comment: "")
        } else {
            pillTitle = NSLocalizedString("settings.security.mcp_send_create_first", comment: "")
        }
        pillButton.setTitle(pillTitle, for: .normal)
        pillButton.setTitleColor(sendFlashSuccess == true ? BearyColors.onBrand : BearyColors.deepOrangeText, for: .normal)
        pillButton.titleLabel?.font = BearyDynamicType.captionFont()
        pillButton.titleLabel?.adjustsFontForContentSizeCategory = true
        pillButton.accessibilityLabel = pillTitle
        pillButton.addTarget(self, action: #selector(sendToAgentTapped(_:)), for: .touchUpInside)
        pillButton.bearyAddPressFeedback()
        let pillVisualHeight: CGFloat = 28
        let pillBackground = UIView()
        pillBackground.translatesAutoresizingMaskIntoConstraints = false
        pillBackground.backgroundColor = sendFlashSuccess == true ? BearyColors.orange : BearyColors.alpha(BearyColors.orange, 0.14)
        pillBackground.layer.cornerRadius = pillVisualHeight / 2
        pillBackground.isUserInteractionEnabled = false
        pillButton.insertSubview(pillBackground, at: 0)
        NSLayoutConstraint.activate([
            pillButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            pillBackground.topAnchor.constraint(equalTo: pillButton.topAnchor, constant: 8),
            pillBackground.bottomAnchor.constraint(equalTo: pillButton.bottomAnchor, constant: -8),
            pillBackground.leadingAnchor.constraint(equalTo: pillButton.leadingAnchor),
            pillBackground.trailingAnchor.constraint(equalTo: pillButton.trailingAnchor),
        ])
        pillButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.md, bottom: 0, right: BearySpace.md)

        let titleRow = UIStackView(arrangedSubviews: [titleLabel, bearySettingsRowSpacer(), pillButton])
        titleRow.axis = .horizontal
        titleRow.spacing = BearySpace.md
        titleRow.alignment = .center

        // 引用块：显示的与复制的一致，密钥只露掩码末 4 位。
        let bodyLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        bodyLabel.text = NSLocalizedString("settings.security.mcp_send_body", comment: "")
        let urlLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        urlLabel.text = NSLocalizedString("settings.security.mcp_send_guide_display", comment: "")
        let keyLineLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        if let freshKey = freshKey {
            keyLineLabel.text = String(format: NSLocalizedString("settings.security.mcp_send_key_masked", comment: ""), String(freshKey.suffix(4)))
        } else {
            keyLineLabel.text = NSLocalizedString("settings.security.mcp_send_key_later", comment: "")
        }
        let quoteStack = UIStackView(arrangedSubviews: [bodyLabel, urlLabel, keyLineLabel])
        quoteStack.translatesAutoresizingMaskIntoConstraints = false
        quoteStack.axis = .vertical
        quoteStack.spacing = BearySpace.xs
        quoteStack.setCustomSpacing(BearySpace.md, after: urlLabel)
        // 引用框与本页分组卡同款（surface1 底、圆角 single、无描边）：
        // 此前 surface2＋small＋描边与上下分组卡不一致（2026-12-17 Li 报）。
        let quoteBlock = BearySettingsUI.makeCardView()
        quoteBlock.addSubview(quoteStack)
        NSLayoutConstraint.activate([
            quoteStack.topAnchor.constraint(equalTo: quoteBlock.topAnchor, constant: BearySpace.lg),
            quoteStack.leadingAnchor.constraint(equalTo: quoteBlock.leadingAnchor, constant: BearySpace.lg),
            quoteStack.trailingAnchor.constraint(equalTo: quoteBlock.trailingAnchor, constant: -BearySpace.lg),
            quoteStack.bottomAnchor.constraint(equalTo: quoteBlock.bottomAnchor, constant: -BearySpace.lg),
        ])

        let section = UIStackView(arrangedSubviews: [titleRow, quoteBlock])
        section.axis = .vertical
        section.spacing = BearySpace.sm
        return section
    }

    @objc private func sendToAgentTapped(_ sender: UIButton) {
        guard visible, pageOwner?.isCurrent() == true else { return }
        if freshKey != nil && freshScope?.isCurrent() != true { clearFreshKey(); render(); return }
        guard hasUsableKey else {
            createTapped()
            return
        }
        let keyLine = freshKey.map { NSLocalizedString("settings.security.mcp_send_key_prefix", comment: "") + $0 }
            ?? NSLocalizedString("settings.security.mcp_send_key_later", comment: "")
        let text = NSLocalizedString("settings.security.mcp_send_body", comment: "")
            + NSLocalizedString("settings.security.mcp_send_guide_url", comment: "")
            + "\n" + keyLine
        BearyClipboard.copyLocalOnly(text)
        let copied = BearyClipboard.copiedTextEquals(text)
        if copied { BearyHaptics.selection() }
        flashSendPill(sender, success: copied)
    }

    /// pill 内联反馈约 1.2 秒：成功变实心橙「✓ 已复制」，失败变「复制失败」，
    /// 不弹 toast。状态放页面模型，render 重建后仍一致；token 防旧定时器误清。
    private func flashSendPill(_ button: UIButton, success: Bool) {
        sendFlashSuccess = success
        sendFlashToken += 1
        let token = sendFlashToken
        UIAccessibility.post(notification: .announcement, argument: NSLocalizedString(success ? "settings.security.mcp_send_copied" : "settings.security.mcp_send_copy_failed", comment: ""))
        render()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self = self, self.sendFlashToken == token else { return }
            self.sendFlashSuccess = nil
            if self.view.window != nil { self.render() }
        }
    }

    // MARK: - 接口地址／新 key 复制

    @objc private func endpointCopyTapped(_ sender: UIButton) {
        BearyClipboard.copyLocalOnly(NSLocalizedString("settings.security.mcp_endpoint", comment: ""))
        BearyCopyFlash.flashCopied(on: sender, originalTitle: NSLocalizedString("common.copy", comment: ""), announce: NSLocalizedString("common.copied", comment: ""))
    }

    @objc private func freshKeyCopyTapped(_ sender: UIButton) {
        guard visible, pageOwner?.isCurrent() == true, freshScope?.isCurrent() == true,
              let freshKey = freshKey else { clearFreshKey(); render(); return }
        BearyClipboard.copyLocalOnly(freshKey)
        BearyCopyFlash.flashCopied(on: sender, originalTitle: NSLocalizedString("common.copy", comment: ""), announce: NSLocalizedString("common.copied", comment: ""))
    }

    // MARK: - 新建／删除

    /// 新建 key：站内底 sheet 输入名字（默认“豆包”，留空也按默认建）
    /// ＋选只读（默认）／读写，建好后当页展示只出现一次的完整 key。
    @objc private func createTapped() {
        guard !isCreatingKey, mutationTicket == nil, let scope = request() else { return }
        guard BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) else {
            BearyPlusGate.presentPlusPage(from: self)
            return
        }
        let page = pageID
        let sheet = BearyMCPCreateKeySheetViewController { [weak self] name, permission in
            guard let self, self.permitsPresentation(scope, page: page),
                  let ticket = BearyMCPKeyMetadataCache.beginMutation(owner: scope.owner, credentialDigest: scope.credentialDigest) else { return }
            self.mutationTicket = ticket
            self.keysGeneration += 1
            self.keyListTask?.cancel()
            self.keyListTask = nil
            self.isCreatingKey = true
            let name = name?.nonBlank ?? NSLocalizedString("settings.security.mcp_default_name", comment: "")
            self.createKey(name: name, permission: permission, scope: scope, ticket: ticket, page: page, retry: false)
        }
        BearySystemSheet.present(sheet, from: self)
    }

    private func finishMutationUI(_ ticket: BearyMCPKeyMetadataCache.Ticket) {
        if mutationTicket == ticket { mutationTicket = nil; isCreatingKey = false }
    }

    private func createKey(name: String, permission: String, scope: RequestScope,
                           ticket: BearyMCPKeyMetadataCache.Ticket, page: UUID, retry: Bool) {
        guard permitsPresentation(scope, page: page), BearyMCPKeyMetadataCache.mutationIsCurrent(ticket) else {
            BearyMCPKeyMetadataCache.abort(ticket); finishMutationUI(ticket); return
        }
        BearyAPI.shared.mcpKeyCreate(name: name, scope: permission, token: scope.token) { [weak self] result in
            DispatchQueue.main.async {
                guard scope.isCurrent(), BearyMCPKeyMetadataCache.mutationIsCurrent(ticket) else {
                    BearyMCPKeyMetadataCache.retireMutation(ticket); self?.finishMutationUI(ticket); return
                }
                // A webhook-lag retry is allowed only for the same original
                // credential and presentation, never after account changes.
                if case .failure(let error) = result, Self.isHTTP403(error), !retry,
                   let self, self.permitsPresentation(scope, page: page) {
                    SessionManager.shared.refreshMe { [weak self] result in
                        DispatchQueue.main.async {
                            guard case .success(let verified) = result, verified?.id == scope.owner.accountId,
                                  !SessionManager.shared.authUnknown,
                                  let self, self.permitsPresentation(scope, page: page),
                                  BearyMCPKeyMetadataCache.mutationIsCurrent(ticket) else {
                                BearyMCPKeyMetadataCache.abort(ticket); self?.finishMutationUI(ticket); return
                            }
                            self.createKey(name: name, permission: permission, scope: scope, ticket: ticket, page: page, retry: true)
                        }
                    }
                    return
                }
                defer { BearyMCPKeyMetadataCache.abort(ticket); self?.finishMutationUI(ticket) }
                switch result {
                case .success(let resp):
                    guard resp.ok == true, let id = resp.id, id > 0, let key = resp.key, !key.isEmpty else {
                        if let self, self.permitsPresentation(scope, page: page) { self.showMutationError(nil, creating: true) }
                        return
                    }
                    let item = MCPKeyItem(id: id, keyPrefix: resp.keyPrefix, name: resp.name, createdAt: resp.createdAt,
                                          lastUsedAt: nil, callCount: 0, revokedAt: nil, scope: resp.scope)
                    _ = BearyMCPKeyMetadataCache.finishMutation(ticket, mayCommit: { scope.isCurrent() }) { items in
                        var rows = items ?? []
                        rows.removeAll { $0.id == id }
                        rows.append(item)
                        return rows
                    }
                    guard let self, self.permitsPresentation(scope, page: page) else {
                        BearyMCPInboxSync.shared.kick(userId: scope.owner.accountId)
                        return
                    }
                    self.freshKey = key
                    self.freshScope = scope
                    self.finishMutationUI(ticket)
                    self.render()
                    self.refreshKeys()
                    BearyMCPInboxSync.shared.kick(userId: scope.owner.accountId)
                case .failure(let error):
                    _ = BearyMCPKeyMetadataCache.finishMutation(ticket, mayCommit: { scope.isCurrent() }) { _ in nil }
                    BearyMCPCommandSync.shared.stopPolling(userId: scope.owner.accountId)
                    if let self, self.permitsPresentation(scope, page: page) {
                        self.keys = nil
                        self.keysFailed = true
                        self.finishMutationUI(ticket)
                        self.showMutationError(error, creating: true)
                        self.render()
                    }
                }
            }
        }
    }

    @objc private func deleteTapped(_ sender: UIButton) {
        guard mutationTicket == nil, let idString = sender.accessibilityIdentifier, let id = Int(idString),
              let scope = request(), keys?.contains(where: { $0.id == id }) == true else { return }
        let page = pageID
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.security.mcp_delete_confirm_title", comment: ""), message: NSLocalizedString("settings.security.mcp_delete_confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.security.mcp_delete", comment: ""), style: .default) { [weak self] in
                guard let self, self.permitsPresentation(scope, page: page),
                      self.keys?.contains(where: { $0.id == id }) == true,
                      let ticket = BearyMCPKeyMetadataCache.beginMutation(owner: scope.owner, credentialDigest: scope.credentialDigest) else { return }
                self.mutationTicket = ticket
                self.keysGeneration += 1
                self.keyListTask?.cancel()
                self.keyListTask = nil
                BearyAPI.shared.mcpKeyRevoke(id: id, token: scope.token) { [weak self] result in
                    DispatchQueue.main.async {
                        defer { BearyMCPKeyMetadataCache.abort(ticket); self?.finishMutationUI(ticket) }
                        guard scope.isCurrent(), BearyMCPKeyMetadataCache.mutationIsCurrent(ticket) else {
                            BearyMCPKeyMetadataCache.retireMutation(ticket)
                            return
                        }
                        switch result {
                        case .success(let resp):
                            guard resp.ok == true else {
                                if let self, self.permitsPresentation(scope, page: page) { self.showMutationError(nil, creating: false) }
                                return
                            }
                            _ = BearyMCPKeyMetadataCache.finishMutation(ticket, mayCommit: { scope.isCurrent() }) { items in
                                items?.filter { $0.revokedAt == nil && $0.id != id }
                            }
                            // Unknown/failed disk evidence denies the old
                            // cache in memory and stops the stale key gate.
                            guard let self, self.permitsPresentation(scope, page: page) else {
                                BearyMCPInboxSync.shared.kick(userId: scope.owner.accountId)
                                return
                            }
                            self.keys = BearyMCPKeyMetadataCache.load(accountId: scope.owner.accountId)
                            self.keysFailed = self.keys == nil
                            self.clearFreshKey()
                            self.finishMutationUI(ticket)
                            self.render()
                            BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.mcp_deleted", comment: ""))
                            self.refreshKeys()
                            BearyMCPInboxSync.shared.kick(userId: scope.owner.accountId)
                        case .failure(let error):
                            _ = BearyMCPKeyMetadataCache.finishMutation(ticket, mayCommit: { scope.isCurrent() }) { _ in nil }
                            BearyMCPCommandSync.shared.stopPolling(userId: scope.owner.accountId)
                            if let self, self.permitsPresentation(scope, page: page) {
                                self.clearFreshKey()
                                self.keys = nil
                                self.keysFailed = true
                                self.finishMutationUI(ticket)
                                self.showMutationError(error, creating: false)
                                self.render()
                            }
                        }
                    }
                }
            },
        ])
    }

    private static func isHTTP403(_ error: APIError) -> Bool {
        switch error {
        case .http(let status, _): return status == 403
        case .server(_, let status): return status == 403
        default: return false
        }
    }

    private func showMutationError(_ error: APIError?, creating: Bool) {
        if let error {
            switch error {
            case .cancelled: return
            case .server(let message, _): BearyToast.show(in: view, message: message); return
            case .network: BearyToast.show(in: view, message: NSLocalizedString("common.network_unstable", comment: "")); return
            default: break
            }
        }
        BearyToast.show(in: view, message: creating
            ? NSLocalizedString("settings.security.mcp_create_failed", comment: "")
            : NSLocalizedString("settings.security.mcp_delete_failed", comment: ""))
    }

}

// ===== 新建 key 底 sheet（UI 审查第二轮 17：系统 alert 带输入框迁移）=====
// 一张底 sheet 内完成：名称输入（只占位“豆包”，留空按默认名建）
// ＋只读（默认）／读写两行选择，点行即按该 scope 建。无底部「取消」，
// 抓手下滑／遮罩点按即取消。结构仿 BearyInputSheet（滚动表单区＋
// 底部固定卡、键盘顶升、进场聚焦）。

private final class BearyMCPCreateKeySheetViewController: UIViewController, BearySystemSheetSizing {

    private let onCreate: (String?, String) -> Void
    private var resolved = false
    private var cardBottomConstraint: NSLayoutConstraint?
    private var keyboardAvoidance: BearySheetKeyboardAvoidance?
    private var fieldContainer: BearyInputContainer?

    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()
    private let titleLabel = UILabel()
    private let nameField = UITextField()
    private let scopeCard = BearyGroupedSheetCardView()
    /// 卡下方弹性余高出口（同 BearyConfirmSheet bottomSpacer）：
    /// 键盘升档／detent 偏高时余高落这里，不撑 scope 卡。
    private let bottomSpacer = UIView()

    init(onCreate: @escaping (String?, String) -> Void) {
        self.onCreate = onCreate
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearySheetChrome.applyTopCorners(to: view)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delaysContentTouches = false
        view.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = NSLocalizedString("settings.security.mcp_create", comment: "")
        BearySheetChrome.configureTitle(titleLabel)
        titleLabel.numberOfLines = 0
        scrollContentView.addSubview(titleLabel)

        BearyFormField.configure(
            nameField,
            placeholder: NSLocalizedString("settings.security.mcp_default_name", comment: ""),
            keyboardType: .default,
            autocapitalizationType: .none,
            returnKeyType: .done,
            delegate: self)
        nameField.clearButtonMode = .whileEditing
        nameField.accessibilityLabel = NSLocalizedString("settings.security.mcp_create", comment: "")
        let container = BearyInputContainer(content: nameField)
        container.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyInputMetrics.standardHeight).isActive = true
        fieldContainer = container
        scrollContentView.addSubview(container)

        // scope 选择：默认只读在前（隐私优先，2026-12-19 Li 定），
        // 读写须显式点选；只读只能查、读写可改删（服务端按 scope 过滤工具）。
        for (index, titleKey) in ["settings.security.mcp_create_read",
                                  "settings.security.mcp_create_write"].enumerated() {
            let row = BearySheetCardView.makeActionRow(
                title: NSLocalizedString(titleKey, comment: ""),
                textColor: BearyColors.ink, isSelected: false, isEnabled: true)
            row.tag = index
            row.addTarget(self, action: #selector(scopeTapped(_:)), for: .touchUpInside)
            row.bearyAddPressFeedback()
            scopeCard.addRow(row, height: BearyButtonStyle.primaryPill(.ink).height)
        }
        // 卡高由行数定，不吃键盘升档多出的高度（2026-12-18 Li
        // 真机：两行被 fillEqually 拉成巨大行高）。同
        // BearyConfirmSheet 去拉伸口径：卡 hugging required、
        // 余高走卡下方弹性出口（旧底锚等式 900 比卡内 spacer
        // 归零钉 200 贵，余高会撑卡，2026-12-21 同源修）。
        scopeCard.setContentHuggingPriority(.required, for: .vertical)
        view.addSubview(scopeCard)
        bottomSpacer.translatesAutoresizingMaskIntoConstraints = false
        bottomSpacer.setContentHuggingPriority(UILayoutPriority(rawValue: 1), for: .vertical)
        bottomSpacer.setContentCompressionResistancePriority(UILayoutPriority(rawValue: 1), for: .vertical)
        bottomSpacer.heightAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        view.addSubview(bottomSpacer)

        // 键盘顶升改的是出口底锚常数，卡随出口顶上移、卡高不动。
        let cardBottom = bottomSpacer.bottomAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.bottomAnchor,
            constant: -BearySystemSheet.contentBottomPadding)
        cardBottomConstraint = cardBottom
        let scrollBottom = scrollView.bottomAnchor.constraint(equalTo: scopeCard.topAnchor)
        scrollBottom.priority = UILayoutPriority(rawValue: 999)
        SheetScrollPin.pin(scrollView: scrollView, contentView: scrollContentView, in: view, bottom: scrollBottom)
        // 950 同 BearyConfirmSheet：键盘升档 detent 高于内容时
        // 先断本条，多余高度进卡下方弹性出口、不进选项卡行高。
        let scrollHeight = scrollView.heightAnchor.constraint(equalTo: scrollContentView.heightAnchor)
        scrollHeight.priority = UILayoutPriority(rawValue: 950)
        scrollHeight.isActive = true
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: scrollContentView.topAnchor, constant: BearySheetChrome.titleTopInset),
            titleLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: BearySpace.lg),
            titleLabel.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -BearySpace.lg),
            container.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: BearySpace.lg),
            container.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: BearySpace.lg),
            container.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -BearySpace.lg),
            container.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor, constant: -BearySpace.lg),
            scopeCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            scopeCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            bottomSpacer.topAnchor.constraint(equalTo: scopeCard.bottomAnchor),
            bottomSpacer.leadingAnchor.constraint(equalTo: scopeCard.leadingAnchor),
            bottomSpacer.trailingAnchor.constraint(equalTo: scopeCard.trailingAnchor),
            cardBottom,
        ])

        keyboardAvoidance = BearySheetKeyboardAvoidance(view: view) { [weak self] keyboardTop, lift in
            guard let self = self else { return }
            self.cardBottomConstraint?.constant = -BearySystemSheet.contentBottomPadding - lift
            guard keyboardTop != nil, let fieldContainer = self.fieldContainer else { return }
            self.view.layoutIfNeeded()
            var fieldRect = fieldContainer.convert(fieldContainer.bounds, to: self.scrollContentView)
            fieldRect.origin.x += self.scrollContentView.frame.minX
            fieldRect.origin.y += self.scrollContentView.frame.minY
            self.scrollView.scrollRectToVisible(fieldRect.insetBy(dx: 0, dy: -BearySpace.md), animated: false)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.backgroundColor = BearyColors.groupedSheetBackground
        nameField.becomeFirstResponder()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !nameField.isFirstResponder {
            nameField.becomeFirstResponder()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        BearySystemSheet.applyFittingContentSize(
            for: self,
            contentViews: [scrollContentView, scopeCard],
            bottomPadding: BearySystemSheet.contentBottomPadding,
            extraBottomInset: extraBottomInset
        )
    }

    @objc private func scopeTapped(_ sender: UIButton) {
        guard !resolved else { return }
        resolved = true
        let scope = sender.tag == 0 ? "read" : "write"
        let name = nameField.text?.trimmed
        let handler = onCreate
        dismiss(animated: BearyMotion.animated(true)) {
            handler(name, scope)
        }
    }
}

extension BearyMCPCreateKeySheetViewController: UITextFieldDelegate {
    /// 键盘 Return 只收键盘，建 key 仍须点只读／读写行选 scope。
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return false
    }
}
