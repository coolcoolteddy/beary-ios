import UIKit

/// 设置页常见问题子页：8 条问答，点问题行内展开答案。
///
/// 入口在设置页「反馈与建议」卡（`BearySettingsViewControllerFeedback` 的
/// `buildDataFeedbackSection`，放在「反馈与改进」之后、「开发者模式」之前）。
/// 问答文案走 `settings.faq.*`（xcstrings），两条同步相关条目按 2026-12-10
/// 同步新决定写：同步不要求登录 beary，服务器只同步会员状态，换设备要自己
/// 再配一次同步方式。
final class BearyFAQViewController: BearySettingsSubpageViewController {

    // MARK: - 问答

    /// 问答条目：问题 key 与答案 key 成对，顺序即页上顺序。
    private static let items: [(question: String, answer: String)] = (1...8).map {
        ("settings.faq.q\($0)", "settings.faq.a\($0)")
    }

    private var chevrons: [UIImageView] = []
    private var answerLabels: [UILabel] = []

    init() {
        super.init(title: NSLocalizedString("settings.faq.title", comment: "FAQ: row title and page title"))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        var rows: [UIView] = []
        for (index, item) in Self.items.enumerated() {
            rows.append(makeItemRow(index: index, questionKey: item.question, answerKey: item.answer))
        }
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
    }

    // MARK: - 行

    /// 一条问答：问题行（标题＋右箭头）＋答案行（默认收起）。
    /// 整条可点，点问题或答案都切换展开；箭头展开时转 90° 朝下。
    private func makeItemRow(index: Int, questionKey: String, answerKey: String) -> UIView {
        let questionLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0)
        questionLabel.text = NSLocalizedString(questionKey, comment: "FAQ: question")
        let chevron = bearySettingsRowChevron()
        chevrons.append(chevron)
        let questionRow = UIStackView(arrangedSubviews: [questionLabel, chevron])
        questionRow.axis = .horizontal
        questionRow.spacing = BearySpace.md
        questionRow.alignment = .center
        let answerLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        answerLabel.text = NSLocalizedString(answerKey, comment: "FAQ: answer")
        answerLabel.isHidden = true
        answerLabels.append(answerLabel)
        let itemStack = UIStackView(arrangedSubviews: [questionRow, answerLabel])
        itemStack.axis = .vertical
        itemStack.spacing = BearySpace.sm
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.backgroundColor = .clear
        button.tag = index
        button.addTarget(self, action: #selector(itemTapped(_:)), for: .touchUpInside)
        let row = bearySettingsTappableRow(content: itemStack, button: button)
        button.accessibilityLabel = questionLabel.text
        button.accessibilityValue = NSLocalizedString("settings.faq.collapsed", comment: "FAQ: collapsed")
        return row
    }

    @objc private func itemTapped(_ sender: UIButton) {
        let index = sender.tag
        guard answerLabels.indices.contains(index), chevrons.indices.contains(index) else { return }
        let answerLabel = answerLabels[index]
        let expanded = answerLabel.isHidden
        answerLabel.isHidden = !expanded
        UIView.animate(withDuration: BearyMotion.normal) {
            self.chevrons[index].transform = expanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
        }
        sender.accessibilityValue = NSLocalizedString(expanded ? "settings.faq.expanded" : "settings.faq.collapsed", comment: "FAQ: expanded state")
    }
}
