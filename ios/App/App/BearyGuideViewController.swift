import UIKit

/// 使用指南六节的直达落点：写一笔／暗格／回顾在设置页之外，
/// 由容器接线；同步／导入导出／MCP 在设置页内直达对应行动作。
enum BearyGuideDestination {
    case write
    case vault
    case sync
    case review
    case importExport
    case agent
}

/// 设置「使用指南」页（2026-12-17 Li 定 v3）：纯白页底（子页壳
/// BearyColors.bg），无 hero／衬线／波浪线／页脚；六节一张分组卡
/// （圆角 single 12），每节官方手绘图标 24pt 无暖圆底＋标题＋一句
/// 说明＋右箭头，点节直达对应设置。顶栏居中标题＋左上返回圆走
/// 子页壳。首次不自动弹，只从设置「帮助与反馈」进入；2 页新手
/// 引导降为设置里独立的「新手引导重播」行，不再冒充使用指南。
final class BearyGuideViewController: BearySettingsSubpageViewController {

    private struct Section {
        let iconName: String
        let titleKey: String
        let subtitleKey: String
        let destination: BearyGuideDestination
    }

    /// 六节顺序与图标（2026-12-17 定版，图标均与 App 现行同义复用：
    /// 编辑铅笔／暗格盒子／同步行刷新／回顾四宫格／导入导出双向
    /// 箭头／MCP 行链条，不自画、不撞义）。
    private static let sections: [Section] = [
        Section(iconName: "icon_edit", titleKey: "settings.guide.write.title", subtitleKey: "settings.guide.write.subtitle", destination: .write),
        Section(iconName: "icon_archive", titleKey: "settings.guide.vault.title", subtitleKey: "settings.guide.vault.subtitle", destination: .vault),
        Section(iconName: "icon_refresh", titleKey: "settings.guide.sync.title", subtitleKey: "settings.guide.sync.subtitle", destination: .sync),
        Section(iconName: "icon_grid_four", titleKey: "settings.guide.review.title", subtitleKey: "settings.guide.review.subtitle", destination: .review),
        Section(iconName: "icon_exchange", titleKey: "settings.guide.import_export.title", subtitleKey: "settings.guide.import_export.subtitle", destination: .importExport),
        Section(iconName: "icon_link", titleKey: "settings.guide.agent.title", subtitleKey: "settings.guide.agent.subtitle", destination: .agent),
    ]

    private let onDestination: (BearyGuideDestination) -> Void
    /// 点节离页锁：dismiss 在途时连点不重复触发落点。
    private var isLeaving = false

    init(onDestination: @escaping (BearyGuideDestination) -> Void) {
        self.onDestination = onDestination
        super.init(title: NSLocalizedString("settings.guide.title", comment: "Guide: row title and page title"))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let rows = Self.sections.enumerated().map { makeSectionRow(index: $0.offset, section: $0.element) }
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
    }

    // MARK: - 行

    private func makeSectionRow(index: Int, section: Section) -> UIView {
        let iconView = UIImageView(image: BearyIconImages.image(named: section.iconName, pointSize: 24))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
        ])
        let titleLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.sheetTitleFont(), color: BearyColors.ink, lines: 0)
        titleLabel.text = NSLocalizedString(section.titleKey, comment: "Guide: section title")
        let subtitleLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        subtitleLabel.text = NSLocalizedString(section.subtitleKey, comment: "Guide: section subtitle")
        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.alignment = .fill
        let rowStack = UIStackView(arrangedSubviews: [iconView, textStack, BearySettingsUI.makeRowChevron()])
        rowStack.axis = .horizontal
        rowStack.spacing = BearySpace.lg
        rowStack.alignment = .center
        let button = BearySettingsUI.makeCoverButton(accessibilityLabel: titleLabel.text, accessibilityValue: subtitleLabel.text, target: self, action: #selector(sectionTapped(_:)))
        button.tag = index
        return BearySettingsUI.makeTappableRow(content: rowStack, button: button, pressStyle: .buttonAlpha)
    }

    /// 点节先关本页再直达落点：落点动作（设置子页／选择框／容器
    /// 编辑器等）都在本页 dismiss 完成后执行，不叠页、不抢呈现。
    @objc private func sectionTapped(_ sender: UIButton) {
        guard !isLeaving, Self.sections.indices.contains(sender.tag) else { return }
        isLeaving = true
        let destination = Self.sections[sender.tag].destination
        dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            self?.onDestination(destination)
        }
    }
}
