import UIKit

/// 设置页常见问题子页：14 条问答，点问题行内展开答案。
///
/// 入口在设置页「反馈与建议」卡（`BearySettingsViewControllerFeedback` 的
/// `buildDataFeedbackSection`，放在「反馈与改进」之后、「开发者模式」之前）。
/// 问答文案走 `settings.faq.*`（xcstrings），按现行口径写（2026-12-19）：本地优先，同步 iCloud 默认／局域网，
/// 服务器不同步正文，加密默认关＋恢复码勿外发。
final class BearyFAQViewController: BearySettingsSubpageViewController {

    // MARK: - 问答

    /// 问答条目：问题 key 与答案 key 成对，顺序即页上顺序。
    private static let items: [(question: String, answer: String)] = (1...14).map {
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
        let questionLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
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
        let button = BearySettingsUI.makeCoverButton(accessibilityLabel: questionLabel.text, accessibilityValue: NSLocalizedString("settings.faq.collapsed", comment: "FAQ: collapsed"), target: self, action: #selector(itemTapped(_:)))
        button.tag = index
        let row = bearySettingsTappableRow(content: itemStack, button: button)
        return row
    }

    @objc private func itemTapped(_ sender: UIButton) {
        let index = sender.tag
        guard answerLabels.indices.contains(index), chevrons.indices.contains(index) else { return }
        let answerLabel = answerLabels[index]
        let expanded = answerLabel.isHidden
        // 2026-12-14 减动效批：减动效开时箭头不播旋转（朝向直达终值表
        // 状态），答案只 ≤0.15 淡化；常态箭头旋转 + 答案淡化 + 高度同动画，
        // 不再答案瞬时跳高。
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        if expanded {
            answerLabel.alpha = 0
        }
        if reduceMotion {
            chevrons[index].transform = expanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
        }
        UIView.animate(withDuration: reduceMotion ? 0.15 : BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: { // beary-lint: allow（减动效淡化上限 0.15，统一口径）
            if !reduceMotion {
                self.chevrons[index].transform = expanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
            }
            answerLabel.isHidden = !expanded
            answerLabel.alpha = expanded ? 1 : 0
            self.view.layoutIfNeeded()
        }, completion: { _ in
            if !expanded {
                answerLabel.alpha = 1
            }
        })
        sender.accessibilityValue = NSLocalizedString(expanded ? "settings.faq.expanded" : "settings.faq.collapsed", comment: "FAQ: expanded state")
        // 专家包 D 组 18-M18-02：value 更新读屏不自动重读，补播报展开态。
        UIAccessibility.post(notification: .announcement, argument: [sender.accessibilityLabel, sender.accessibilityValue].compactMap { $0 }.joined(separator: ": "))
    }
}
