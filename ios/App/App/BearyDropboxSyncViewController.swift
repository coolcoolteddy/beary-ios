import AuthenticationServices
import UIKit

// ===== Dropbox 同步设置专页 =====
// 设置 → 同步 → Dropbox：连接账号（OAuth PKCE）、总开关、状态、
// 立即同步、断开连接。文件落在用户网盘 /Apps/Beary Diary/Beary/。
// 打开 Dropbox 即顶替 WebDAV／iCloud 成为云路（一次只走一条云路）：
// 开时自动关 WebDAV 开关，iCloud 开关本身不动、关掉 Dropbox 恢复。

final class BearyDropboxSyncViewController: BearySettingsSubpageViewController,
    ASWebAuthenticationPresentationContextProviding {

    init() {
        super.init(title: NSLocalizedString("settings.dropbox_sync.title", comment: ""))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var authSession: ASWebAuthenticationSession?
    private var pendingFlow: BearyDropboxOAuth.PendingFlow?
    private var connecting = false
    private var lastSyncDate: Date?

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: .bearySyncStateDidChange, object: nil
        )
        refreshLastSyncDate()
        render()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshLastSyncDate()
        render()
    }

    @objc private func syncStateChanged() {
        refreshLastSyncDate()
        render()
    }

    private func refreshLastSyncDate() {
        BearyEntrySync.shared.lastCombinedSyncDate { [weak self] lastSync in
            guard let self else { return }
            self.lastSyncDate = lastSync
            if self.isViewLoaded { self.render() }
        }
    }

    // MARK: - 渲染

    private func render() {
        guard isViewLoaded else { return }
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if BearyDropboxAccount.isConnected {
            renderAccountCard()
            renderSwitchCard()
            renderStatusCard()
            renderSyncNowButton()
            renderDisconnectRow()
        } else {
            renderConnectCard()
        }
        contentStack.addArrangedSubview(BearySettingsUI.makeFullWidthRow(
            text: NSLocalizedString("settings.dropbox_sync.privacy_note", comment: "")
        ))
    }

    private func renderConnectCard() {
        let button = BearyButton.sheetPrimary()
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(
            NSLocalizedString(
                connecting ? "settings.dropbox_sync.connecting" : "settings.dropbox_sync.connect",
                comment: ""
            ),
            for: .normal
        )
        button.addTarget(self, action: #selector(connectTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        button.setEnabledVisual(!connecting)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: button.style.height).isActive = true
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [
            BearySettingsUI.makeFullWidthRow(
                text: NSLocalizedString("settings.dropbox_sync.connect_detail", comment: "")
            ),
        ]))
        contentStack.addArrangedSubview(button)
    }

    private func renderAccountCard() {
        let detail = BearyDropboxAccount.email ?? BearyDropboxAccount.name
            ?? NSLocalizedString("settings.dropbox_sync.connected", comment: "")
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [
            BearySettingsUI.makeStatusRow(
                title: NSLocalizedString("settings.dropbox_sync.account", comment: ""),
                detail: detail
            ).row,
        ]))
    }

    private func renderSwitchCard() {
        let (switchRow, _) = bearySettingsSwitchContent(
            title: NSLocalizedString("settings.dropbox_sync.title", comment: ""),
            detail: NSLocalizedString("settings.dropbox_sync.switch_detail", comment: ""),
            isOn: BearyDropboxEnabled.isEnabled,
            target: self,
            action: #selector(switchChanged(_:))
        )
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [switchRow]))
    }

    private func renderStatusCard() {
        let lastText = lastSyncDate.map {
            BearyText.monthDayHourMinuteFormatter.string(from: $0)
        } ?? NSLocalizedString("settings.webdav_sync.never_synced", comment: "")
        var rows: [UIView] = [
            BearySettingsUI.makeStatusRow(
                title: NSLocalizedString("settings.webdav_sync.last_sync", comment: ""),
                detail: lastText
            ).row,
        ]
        if BearyEntrySync.shared.currentSyncState == .failed {
            rows.append(BearySettingsUI.makeFullWidthRow(
                text: BearyLANSyncStatusText.failureHint(
                    failedLegs: BearyEntrySync.shared.currentFailedLegTitles)
            ))
        }
        contentStack.addArrangedSubview(makeGroupCard(
            title: NSLocalizedString("settings.webdav_sync.status_title", comment: ""),
            rows: rows
        ))
    }

    private func renderSyncNowButton() {
        let button = BearyButton.sheetPrimary()
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(
            NSLocalizedString("settings.webdav_sync.sync_now", comment: ""),
            for: .normal
        )
        button.addTarget(self, action: #selector(syncNowTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        let isSyncing = BearyEntrySync.shared.currentSyncState == .syncing
        button.setEnabledVisual(BearyDropboxEnabled.isEnabled && !isSyncing)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: button.style.height).isActive = true
        contentStack.addArrangedSubview(button)
    }

    private func renderDisconnectRow() {
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [
            bearySettingsTappableRow(
                content: bearySettingsNavContent(
                    title: NSLocalizedString("settings.dropbox_sync.disconnect", comment: ""),
                    detail: nil
                ),
                accessibilityLabel: NSLocalizedString("settings.dropbox_sync.disconnect", comment: ""),
                target: self, action: #selector(disconnectTapped)
            ),
        ]))
    }

    // MARK: - 动作

    @objc private func connectTapped() {
        guard !connecting, let flow = BearyDropboxOAuth.makeFlow() else { return }
        pendingFlow = flow
        connecting = true
        render()
        let session = ASWebAuthenticationSession(
            url: flow.authorizeURL,
            callbackURLScheme: BearyDropboxConfig.callbackScheme
        ) { [weak self] callbackURL, _ in
            guard let self else { return }
            DispatchQueue.main.async {
                self.authSession = nil
                guard let callbackURL,
                      let pending = self.pendingFlow,
                      let code = BearyDropboxOAuth.code(from: callbackURL, expectedState: pending.state) else {
                    self.pendingFlow = nil
                    self.connecting = false
                    self.render()
                    return
                }
                BearyDropboxOAuth.exchange(code: code, verifier: pending.verifier) { [weak self] result in
                    guard let self else { return }
                    DispatchQueue.main.async {
                        self.pendingFlow = nil
                        self.connecting = false
                        switch result {
                        case .success:
                            self.applyEnable()
                        case .failure:
                            self.render()
                            BearyToast.show(
                                in: self.view,
                                message: NSLocalizedString("settings.dropbox_sync.connect_failed", comment: "")
                            )
                        }
                    }
                }
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        authSession = session
        if !session.start() {
            authSession = nil
            pendingFlow = nil
            connecting = false
            render()
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        view.window ?? ASPresentationAnchor()
    }

    @objc private func switchChanged(_ sender: UISwitch) {
        if sender.isOn {
            applyEnable()
        } else {
            BearyDropboxEnabled.setEnabled(false)
            BearySyncRouter.invalidateDropboxRuns()
            BearyEntrySync.shared.kickForCurrentUser()
            render()
        }
    }

    /// 开 Dropbox：顶替 WebDAV（关其开关），iCloud 开关不动。
    private func applyEnable() {
        if BearyWebDAVEnabled.isEnabled {
            BearyWebDAVEnabled.setEnabled(false)
            BearySyncRouter.invalidateWebDAVRuns()
        }
        BearyDropboxEnabled.setEnabled(true)
        BearySyncRouter.invalidateDropboxRuns()
        BearyEntrySync.shared.kickForCurrentUser(force: true)
        render()
    }

    @objc private func syncNowTapped() {
        guard BearyDropboxEnabled.isEnabled,
              BearyEntrySync.shared.currentSyncState != .syncing else { return }
        BearyEntrySync.shared.syncNow(preferLAN: false)
        BearyToast.show(
            in: view,
            message: NSLocalizedString("settings.webdav_sync.sync_started", comment: "")
        )
    }

    @objc private func disconnectTapped() {
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("settings.dropbox_sync.disconnect_title", comment: ""),
            message: NSLocalizedString("settings.dropbox_sync.disconnect_message", comment: ""),
            actions: [
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("settings.dropbox_sync.disconnect", comment: ""),
                    style: .destructive,
                    handler: { [weak self] in self?.applyDisconnect() }
                ),
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("common.cancel", comment: ""),
                    style: .cancel
                ),
            ]
        )
    }

    private func applyDisconnect() {
        let accountId = SessionManager.shared.currentUser?.id ?? BearyGuestLANIdentity.accountId
        BearyDropboxAccount.disconnect()
        BearySyncRouter.invalidateDropboxRuns()
        BearySyncRouter.dropDropboxTransport(for: accountId)
        BearyEntrySync.shared.kickForCurrentUser()
        render()
        BearyToast.show(
            in: view,
            message: NSLocalizedString("settings.dropbox_sync.disconnected", comment: "")
        )
    }
}
