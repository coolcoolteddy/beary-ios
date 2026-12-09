import UIKit

/// 设置页「致谢」列表：App 用到的第三方开源库（库名／仓库地址／许可证名／
/// 版权行），点进每一项看许可证全文（复用 BearyLegalTextViewController）。
final class BearyAcknowledgementsViewController: BearySettingsSubpageViewController {

    /// 许可证全文页的边缘右滑：子页自己持有，present 后不释放。
    private var licenseEdgeDismiss: BearyEdgeDismissController?

    init() {
        super.init(title: NSLocalizedString("settings.acknowledgements.title", comment: ""))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        var rows: [UIView] = []
        for (index, entry) in BearyAcknowledgements.entries.enumerated() {
            let detail = "\(entry.licenseName)\n\(entry.copyright)\n\(entry.url)"
            let content = bearySettingsNavContent(title: entry.name, detail: detail)
            let button = UIButton(type: .custom)
            button.accessibilityLabel = entry.name
            button.tag = index
            button.addTarget(self, action: #selector(entryRowTapped(_:)), for: .touchUpInside)
            rows.append(bearySettingsTappableRow(content: content, button: button))
        }
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
    }

    @objc private func entryRowTapped(_ sender: UIButton) {
        let entry = BearyAcknowledgements.entries[sender.tag]
        let vc = BearyLegalTextViewController(pageTitle: entry.name, pageText: entry.licenseText)
        vc.modalPresentationStyle = .fullScreen
        let edgeDismiss = BearyEdgeDismissController()
        edgeDismiss.attach(to: vc)
        vc.transitioningDelegate = edgeDismiss
        licenseEdgeDismiss = edgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }
}
