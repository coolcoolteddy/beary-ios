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
        render()
    }

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let syncStatusButton = UIButton(type: .custom)
        syncStatusButton.accessibilityLabel = NSLocalizedString("settings.sync_status.title", comment: "")
        syncStatusButton.addTarget(self, action: #selector(syncStatusRowTapped), for: .touchUpInside)
        let syncStatusRow = bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.sync_status.title", comment: ""), detail: nil), button: syncStatusButton)
        let lanButton = UIButton(type: .custom)
        lanButton.accessibilityLabel = NSLocalizedString("settings.lan_sync.title", comment: "")
        lanButton.addTarget(self, action: #selector(lanRowTapped), for: .touchUpInside)
        let lanRow = bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.lan_sync.title", comment: ""), detail: nil), button: lanButton)
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [syncStatusRow, lanRow]))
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
