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

    init() { super.init(title: NSLocalizedString("settings.security.mcp_title", comment: "")) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 离开本页再回来：刚建好的 key 不再显示（只出现一次）。
        freshKey = nil
        refreshKeys()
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

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 接口地址行（带复制按钮）。
        let endpointLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0)
        endpointLabel.text = NSLocalizedString("settings.security.mcp_endpoint", comment: "")
        let endpointCopyButton = BearyHit44Button(type: .system)
        endpointCopyButton.setTitle(NSLocalizedString("common.copy", comment: ""), for: .normal)
        endpointCopyButton.setTitleColor(BearyColors.ink, for: .normal)
        endpointCopyButton.titleLabel?.font = BearyDynamicType.smallBodyFont()
        endpointCopyButton.titleLabel?.adjustsFontForContentSizeCategory = true
        endpointCopyButton.accessibilityLabel = NSLocalizedString("common.copy", comment: "")
        endpointCopyButton.addTarget(self, action: #selector(endpointCopyTapped(_:)), for: .touchUpInside)
        let endpointRow = UIStackView(arrangedSubviews: [endpointLabel, bearySettingsRowSpacer(), endpointCopyButton])
        endpointRow.translatesAutoresizingMaskIntoConstraints = false
        endpointRow.axis = .horizontal
        endpointRow.spacing = BearySpace.md
        endpointRow.alignment = .center
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [endpointRow]))

        // 刚建好的完整 key（只显示一次，附复制按钮）。
        if let freshKey = freshKey {
            let keyLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0)
            keyLabel.text = freshKey
            let keyCopyButton = BearyHit44Button(type: .system)
            keyCopyButton.setTitle(NSLocalizedString("common.copy", comment: ""), for: .normal)
            keyCopyButton.setTitleColor(BearyColors.ink, for: .normal)
            keyCopyButton.titleLabel?.font = BearyDynamicType.smallBodyFont()
            keyCopyButton.titleLabel?.adjustsFontForContentSizeCategory = true
            keyCopyButton.accessibilityLabel = NSLocalizedString("common.copy", comment: "")
            keyCopyButton.addTarget(self, action: #selector(freshKeyCopyTapped(_:)), for: .touchUpInside)
            let keyRow = UIStackView(arrangedSubviews: [keyLabel, bearySettingsRowSpacer(), keyCopyButton])
            keyRow.translatesAutoresizingMaskIntoConstraints = false
            keyRow.axis = .horizontal
            keyRow.spacing = BearySpace.md
            keyRow.alignment = .center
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
        let createButton = UIButton(type: .custom)
        createButton.accessibilityLabel = NSLocalizedString("settings.security.mcp_create", comment: "")
        createButton.addTarget(self, action: #selector(createTapped), for: .touchUpInside)
        keyRows.append(bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.security.mcp_create", comment: ""), detail: createDetail), button: createButton))
        if let keys = keys {
            for item in keys {
                let nameLabel = UILabel()
                nameLabel.translatesAutoresizingMaskIntoConstraints = false
                nameLabel.font = BearyDynamicType.smallBodyFont()
                nameLabel.adjustsFontForContentSizeCategory = true
                nameLabel.textColor = BearyColors.ink
                nameLabel.numberOfLines = 0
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
                details.append(String(format: NSLocalizedString("settings.security.mcp_calls", comment: ""), item.callCount ?? 0))
                if item.revokedAt != nil {
                    details.append(NSLocalizedString("settings.security.mcp_revoked", comment: ""))
                }
                let detailLabel = UILabel()
                detailLabel.translatesAutoresizingMaskIntoConstraints = false
                detailLabel.font = BearyDynamicType.captionFont()
                detailLabel.adjustsFontForContentSizeCategory = true
                detailLabel.textColor = BearyColors.gray
                detailLabel.numberOfLines = 0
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
        alert.addAction(UIAlertAction(title: NSLocalizedString("settings.security.mcp_create_action", comment: ""), style: .default) { [weak self, weak alert] _ in
            guard let self = self else { return }
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.createKey(name: name)
        })
        present(alert, animated: BearyMotion.animated(true))
    }

    private func createKey(name: String?) {
        guard !isCreatingKey else { return }
        isCreatingKey = true
        BearyAPI.shared.mcpKeyCreate(name: name) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isCreatingKey = false
                switch result {
                case .success(let resp):
                    if resp.ok == true, let key = resp.key, !key.isEmpty {
                        // 完整 key 只在内存里留着、当页展示，不写盘、不记日志。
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
