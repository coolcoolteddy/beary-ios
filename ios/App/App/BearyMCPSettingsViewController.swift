import UIKit

/// 设置页「MCP」：管理给豆包等 MCP 客户端用的 API key（2026-12-09 Li 定，服务端已上线）。
/// 接口地址＋key 列表＋新建／删除；完整 key 只在建好那一刻当页显示一次，
/// 离开本页即不再显示，不写盘、不记日志。
final class BearyMCPSettingsViewController: BearySettingsSubpageViewController {
    /// key 列表（nil = 还没拉到；空数组 = 已确认没有）。
    private var keys: [MCPKeyItem]?
    private var keysFailed = false
    private var keyListTask: URLSessionDataTask?
    /// 刚建好的完整 key（只留内存，离开本页即丢弃）。
    private var freshKey: String?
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
        // 本地化批4支21：先画本账号上次的 key 元数据缓存，后台刷新
        // 回填（viewWillAppear 的 refreshKeys）；完整 key 不在缓存里。
        if keys == nil {
            keys = BearyMCPKeyMetadataCache.load(accountId: BearyAPI.shared.authAccountId)
        }
        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 离开本页再回来：刚建好的 key 不再显示（只出现一次）。
        freshKey = nil
        refreshKeys()
        refreshCalls()
        render()
    }

    /// 拉 key 列表（进页与返回时都刷新；失败只记态、不弹 toast，新建行照常可用）。
    private func refreshKeys() {
        keyListTask = BearyAPI.shared.mcpKeyList { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.keyListTask = nil
                switch result {
                case .success(let resp):
                    self.keys = resp.keys ?? []
                    self.keysFailed = false
                case .failure:
                    self.keysFailed = true
                }
                self.render()
            }
        }
    }

    /// 拉调用记录（失败只记态、不弹 toast，key 区照常可用）。
    private func refreshCalls() {
        BearyAPI.shared.mcpCallList { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let items):
                    self.calls = items
                    self.callsFailed = false
                case .failure:
                    self.callsFailed = true
                }
                self.render()
            }
        }
    }

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 接口地址行（带复制按钮）。
        let endpointRow = BearySettingsUI.makeCopyRow(text: NSLocalizedString("settings.security.mcp_endpoint", comment: ""), target: self, action: #selector(endpointCopyTapped(_:)))
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [endpointRow]))

        // 刚建好的完整 key（只显示一次，附复制按钮）。
        if let freshKey = freshKey {
            let keyRow = BearySettingsUI.makeCopyRow(text: freshKey, target: self, action: #selector(freshKeyCopyTapped(_:)))
            contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("settings.security.mcp_new_key", comment: ""), rows: [keyRow]))
        }

        // key 列表：新建行＋每行一个 key（名字／前缀／创建时间／最后使用／调用次数／状态）。
        var keyRows: [UIView] = []
        let createDetail: String?
        if keysFailed {
            createDetail = NSLocalizedString("settings.security.mcp_list_failed", comment: "")
        } else if let keys = keys {
            createDetail = keys.isEmpty
                ? NSLocalizedString("settings.security.mcp_empty", comment: "")
                : String(format: NSLocalizedString("settings.security.mcp_count", comment: ""), keys.count)
        } else {
            createDetail = nil
        }
        let createButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.security.mcp_create", comment: ""), target: self, action: #selector(createTapped))
        keyRows.append(bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.security.mcp_create", comment: ""), detail: createDetail), button: createButton))
        if let keys = keys {
            for item in keys {
                let nameLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0, lineBreakMode: .byTruncatingTail)
                nameLabel.text = item.name ?? NSLocalizedString("settings.security.mcp_title", comment: "")
                var details: [String] = []
                if let prefix = item.keyPrefix, !prefix.isEmpty {
                    details.append(prefix + "…")
                }
                if let createdAt = item.createdAt {
                    details.append(String(format: NSLocalizedString("settings.security.mcp_created_on", comment: ""), BearyLocalizedDate.shortDateTimeString(from: Date(timeIntervalSince1970: TimeInterval(createdAt) / 1000.0))))
                }
                if let lastUsedAt = item.lastUsedAt {
                    details.append(String(format: NSLocalizedString("settings.security.mcp_last_used", comment: ""), BearyLocalizedDate.shortDateTimeString(from: Date(timeIntervalSince1970: TimeInterval(lastUsedAt) / 1000.0))))
                } else {
                    details.append(NSLocalizedString("settings.security.mcp_never_used", comment: ""))
                }
                details.append(NSLocalizedString(item.scope == "read" ? "settings.security.mcp_scope_read" : "settings.security.mcp_scope_write", comment: ""))
                details.append(String(format: NSLocalizedString("settings.security.mcp_calls", comment: ""), item.callCount ?? 0))
                if item.revokedAt != nil {
                    details.append(NSLocalizedString("settings.security.mcp_revoked", comment: ""))
                }
                let detailLabel = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
                detailLabel.text = details.joined(separator: "\n")
                let textStack = UIStackView(arrangedSubviews: [nameLabel, detailLabel])
                textStack.axis = .vertical
                textStack.spacing = BearySpace.xs
                textStack.alignment = .fill
                let deleteButton = UIButton(type: .custom)
                deleteButton.setTitle(NSLocalizedString("settings.security.mcp_delete", comment: ""), for: .normal)
                deleteButton.setTitleColor(BearyColors.destructiveText, for: .normal)
                deleteButton.titleLabel?.font = BearyDynamicType.smallBodyFont()
                deleteButton.accessibilityLabel = NSLocalizedString("settings.security.mcp_delete", comment: "")
                if let id = item.id {
                    deleteButton.accessibilityIdentifier = String(id)
                }
                deleteButton.addTarget(self, action: #selector(deleteTapped(_:)), for: .touchUpInside)
                let row = UIStackView(arrangedSubviews: [textStack, bearySettingsRowSpacer(), deleteButton])
                row.translatesAutoresizingMaskIntoConstraints = false
                row.axis = .horizontal
                row.spacing = BearySpace.md
                row.alignment = .center
                keyRows.append(row)
            }
        }
        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("settings.security.mcp_title", comment: ""), rows: keyRows))

        // 发给 Agent（2026-12-15 Li 定预览 v3）：一句话＋指南链接＋密钥，
        // 复制后发给 agent 照指南接入。刚新建时复制带完整密钥（只在内存），
        // 平时密钥另行发；一把可用密钥都没有时 pill 先引导新建，不复制占位。
        contentStack.addArrangedSubview(makeSendToAgentSection())

        // 调用记录：最近在前，只显时间／工具／状态（元数据）。
        var callRows: [UIView] = []
        if callsFailed {
            let label = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
            label.text = NSLocalizedString("settings.security.mcp_calls_failed", comment: "")
            callRows.append(label)
        } else if let calls = calls {
            if calls.isEmpty {
                let label = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
                label.text = NSLocalizedString("settings.security.mcp_calls_empty", comment: "")
                callRows.append(label)
            }
            for call in calls.prefix(50) {
                let titleLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0, lineBreakMode: .byTruncatingTail)
                titleLabel.text = call.tool ?? NSLocalizedString("settings.security.mcp_title", comment: "")
                var details: [String] = []
                if let time = call.time {
                    details.append(BearyLocalizedDate.shortDateTimeString(from: Date(timeIntervalSince1970: TimeInterval(time) / 1000.0)))
                }
                if let status = call.status, !status.isEmpty {
                    details.append(status)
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

    // MARK: - 发给 Agent

    /// 有没有可用密钥（未作废）；列表还没拉到时按有处理，避免误导新建。
    private var hasUsableKey: Bool {
        if freshKey != nil { return true }
        guard let keys = keys else { return true }
        return keys.contains { $0.revokedAt == nil }
    }

    private func makeSendToAgentSection() -> UIView {
        let titleLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0)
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
        pillButton.setTitleColor(sendFlashSuccess == true ? BearyColors.onBrand : BearyColors.orange, for: .normal)
        pillButton.titleLabel?.font = BearyDynamicType.captionFont()
        pillButton.accessibilityLabel = pillTitle
        pillButton.addTarget(self, action: #selector(sendToAgentTapped(_:)), for: .touchUpInside)
        let pillVisualHeight: CGFloat = 28
        let pillBackground = UIView()
        pillBackground.translatesAutoresizingMaskIntoConstraints = false
        pillBackground.backgroundColor = sendFlashSuccess == true ? BearyColors.orange : BearyColors.alpha(BearyColors.orange, 0.14)
        pillBackground.layer.cornerRadius = pillVisualHeight / 2
        pillBackground.isUserInteractionEnabled = false
        pillButton.insertSubview(pillBackground, at: 0)
        NSLayoutConstraint.activate([
            pillButton.heightAnchor.constraint(equalToConstant: 44),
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
        let bodyLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0)
        bodyLabel.text = NSLocalizedString("settings.security.mcp_send_body", comment: "")
        let urlLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.gray, lines: 0)
        urlLabel.text = NSLocalizedString("settings.security.mcp_send_guide_display", comment: "")
        let keyLineLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.gray, lines: 0)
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
        let quoteBlock = UIView()
        quoteBlock.backgroundColor = BearyColors.surface2
        quoteBlock.layer.cornerRadius = BearyCorners.small
        quoteBlock.layer.applyLineBorder()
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
        guard hasUsableKey else {
            createTapped()
            return
        }
        let keyLine = freshKey.map { NSLocalizedString("settings.security.mcp_send_key_prefix", comment: "") + $0 }
            ?? NSLocalizedString("settings.security.mcp_send_key_later", comment: "")
        let text = NSLocalizedString("settings.security.mcp_send_body", comment: "")
            + NSLocalizedString("settings.security.mcp_send_guide_url", comment: "")
            + "\n" + keyLine
        UIPasteboard.general.string = text
        let copied = UIPasteboard.general.string == text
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
        UIPasteboard.general.string = NSLocalizedString("settings.security.mcp_endpoint", comment: "")
        BearyCopyFlash.flashCopied(on: sender, originalTitle: NSLocalizedString("common.copy", comment: ""), announce: NSLocalizedString("common.copied", comment: ""))
    }

    @objc private func freshKeyCopyTapped(_ sender: UIButton) {
        guard let freshKey = freshKey else { return }
        UIPasteboard.general.string = freshKey
        BearyCopyFlash.flashCopied(on: sender, originalTitle: NSLocalizedString("common.copy", comment: ""), announce: NSLocalizedString("common.copied", comment: ""))
    }

    // MARK: - 新建／删除

    /// 新建 key：弹系统输入框（默认名字“豆包”，留空也按默认建），
    /// 建好后当页展示只出现一次的完整 key。
    @objc private func createTapped() {
        guard !isCreatingKey else { return }
        // MCP 建 key 是 Plus 权益：免费撞门直跳 Plus 页；存量 key
        // 列表/作废照常（调用侧权益校验在服务端）。
        guard BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) else {
            BearyPlusGate.presentPlusPage(from: self)
            return
        }
        let alert = UIAlertController(title: NSLocalizedString("settings.security.mcp_create", comment: ""), message: nil, preferredStyle: .alert)
        alert.addTextField { textField in
            textField.text = NSLocalizedString("settings.security.mcp_default_name", comment: "")
            textField.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: NSLocalizedString("login.welcome.pending_delete_cancel", comment: ""), style: .cancel))
        // scope 选择：只读只能查、读写可改删（服务端按 scope 过滤工具）。
        for (titleKey, scope) in [("settings.security.mcp_create_write", "write"),
                                  ("settings.security.mcp_create_read", "read")] {
            alert.addAction(UIAlertAction(title: NSLocalizedString(titleKey, comment: ""), style: .default) { [weak self, weak alert] _ in
                guard let self = self else { return }
                let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines)
                self.createKey(name: name, scope: scope)
            })
        }
        present(alert, animated: BearyMotion.animated(true))
    }

    private func createKey(name: String?, scope: String) {
        guard !isCreatingKey else { return }
        isCreatingKey = true
        BearyAPI.shared.mcpKeyCreate(name: name, scope: scope) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isCreatingKey = false
                switch result {
                case .success(let resp):
                    if resp.ok == true, let key = resp.key, !key.isEmpty {
                        // 完整 key 只在内存里留着、当页展示，不写盘、不记日志。
                        BearyMCPKeyMetadataCache.invalidate(accountId: BearyAPI.shared.authAccountId)
                        self.freshKey = key
                        self.render()
                        self.refreshKeys()
                    } else {
                        BearyToast.show(in: self.view, message: resp.message ?? resp.error ?? NSLocalizedString("settings.security.mcp_create_failed", comment: ""))
                    }
                case .failure(.cancelled):
                    break
                case .failure(.server(let message, _)):
                    BearyToast.show(in: self.view, message: message)
                case .failure(.network):
                    BearyToast.show(in: self.view, message: NSLocalizedString("login.welcome.network_error", comment: ""))
                case .failure:
                    BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.mcp_create_failed", comment: ""))
                }
            }
        }
    }

    /// 删除 key：先确认（删后这个 key 立即失效，可重新建一个），再调接口刷新列表。
    @objc private func deleteTapped(_ sender: UIButton) {
        guard let idString = sender.accessibilityIdentifier, let id = Int(idString) else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.security.mcp_delete_confirm_title", comment: ""), message: NSLocalizedString("settings.security.mcp_delete_confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("login.welcome.pending_delete_cancel", comment: ""), style: .cancel),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.security.mcp_delete", comment: ""), style: .default) { [weak self] in
                guard let self = self else { return }
                BearyAPI.shared.mcpKeyRevoke(id: id) { [weak self] result in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        switch result {
                        case .success(let resp):
                            if resp.ok == true {
                                BearyMCPKeyMetadataCache.invalidate(accountId: BearyAPI.shared.authAccountId)
                                BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.mcp_deleted", comment: ""))
                                self.refreshKeys()
                            } else {
                                BearyToast.show(in: self.view, message: resp.message ?? resp.error ?? NSLocalizedString("settings.security.mcp_delete_failed", comment: ""))
                            }
                        case .failure(.cancelled):
                            break
                        case .failure(.server(let message, _)):
                            BearyToast.show(in: self.view, message: message)
                        case .failure(.network):
                            BearyToast.show(in: self.view, message: NSLocalizedString("login.welcome.network_error", comment: ""))
                        case .failure:
                            BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.mcp_delete_failed", comment: ""))
                        }
                    }
                }
            },
        ])
    }
}
