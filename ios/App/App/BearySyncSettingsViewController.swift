import UIKit

// MARK: - 同步页

/// 同步：同步状态／局域网同步两个入口（2026-12-11 Li 定：存储与数据组下
/// 同步状态、局域网同步两行合成一个「同步」行，点按进本页；WebDAV 入口
/// 由 #3216 跟进支补）。
final class BearySyncSettingsViewController: BearySettingsSubpageViewController {
    /// 子页（数据状态／局域网同步页）的 EdgeDismiss 强持有（transitioningDelegate
    /// 弱引用；全页视差过渡，2026-11-30 Li 定所有页都这样改，此前是
    /// fadeRise、无左边缘右滑）。
    private var subpageEdgeDismiss: BearyEdgeDismissController?

    init() { super.init(title: NSLocalizedString("settings.sync.title", comment: "")) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: .bearySyncStateDidChange, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: BearyLANSyncEnabled.didChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: BearyWebDAVEnabled.didChangeNotification, object: nil
        )
        render()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从子页回来即刷新行尾状态，不留进页时的旧快照。
        render()
    }

    @objc private func syncStateChanged() {
        render()
    }

    private func onOffDetail(isOn: Bool) -> String {
        NSLocalizedString(
            isOn ? "settings.sync.enabled_on" : "settings.sync.enabled_off",
            comment: ""
        )
    }

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let syncStatusButton = UIButton(type: .custom)
        syncStatusButton.accessibilityLabel = NSLocalizedString("settings.sync_status.title", comment: "")
        syncStatusButton.accessibilityValue = BearyEntrySync.shared.currentSyncState.displayText
        syncStatusButton.addTarget(self, action: #selector(syncStatusRowTapped), for: .touchUpInside)
        let syncStatusRow = bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.sync_status.title", comment: ""), detail: BearyEntrySync.shared.currentSyncState.displayText), button: syncStatusButton)
        let lanButton = UIButton(type: .custom)
        lanButton.accessibilityLabel = NSLocalizedString("settings.lan_sync.title", comment: "")
        lanButton.accessibilityValue = onOffDetail(isOn: BearyLANSyncEnabled.isEnabled)
        lanButton.addTarget(self, action: #selector(lanRowTapped), for: .touchUpInside)
        let lanRow = bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.lan_sync.title", comment: ""), detail: onOffDetail(isOn: BearyLANSyncEnabled.isEnabled)), button: lanButton)
        let webdavButton = UIButton(type: .custom)
        webdavButton.accessibilityLabel = NSLocalizedString("settings.webdav_sync.title", comment: "")
        webdavButton.accessibilityValue = onOffDetail(isOn: BearyWebDAVEnabled.isEnabled)
        webdavButton.addTarget(self, action: #selector(webdavRowTapped), for: .touchUpInside)
        let webdavRow = bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.webdav_sync.title", comment: ""), detail: onOffDetail(isOn: BearyWebDAVEnabled.isEnabled)), button: webdavButton)
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [syncStatusRow, lanRow, webdavRow]))
    }

    @objc private func webdavRowTapped() {
        let vc = BearyWebDAVSyncViewController()
        vc.modalPresentationStyle = .fullScreen
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }

    @objc private func syncStatusRowTapped() {
        let vc = BearyDataStatusViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全页视差过渡：安全页 devicesRowTapped／mcpRowTapped 同款，走 EdgeDismiss。
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }

    @objc private func lanRowTapped() {
        let vc = BearyLANSyncViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全页视差过渡：syncStatusRowTapped 同款，走 EdgeDismiss。
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }
}
