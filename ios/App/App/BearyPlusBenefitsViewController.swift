import UIKit

// ===== 全部权益（Plus 页展开态，卡片宫格）=====
// 标题是动态计数（全部 N 项权益，N＝可见权益数，随服务端配置变）。
// A 方向重做（2026-11-29，按修正预览 B2 一比一）：三组（写日记／封面与外观／
// 回顾与保障），每组下面是两列卡片；每张卡片图标＋名＋
// 一句说明（说明文案见预览 B2；规范里有定版的按定版——私信长期保存那句是
// Li 2026-11-25 定版；其余是 agent／
// dsh 拟稿，非 Li 定版，见 PR 正文）。清单读服务端配置（store 内置默认 17 项
// 兜底），隐藏项不列。
// 卡片样式照 dsh 原版 screen_expand("card")：surface1 底、圆角 12、内边距 12、
// 图标 22＋名 14 半粗在上行、说明 11 灰在下行；组头组名 14 加粗＋“N 项”13 灰。

final class BearyPlusBenefitsViewController: UIViewController {

    private struct BenefitItem {
        let icon: String
        let name: String
        let desc: String
    }

    private struct BenefitGroup {
        let nameKey: String
        let items: [BenefitItem]
    }

    /// 展开页分组：读服务端配置（store 内置默认兜底）；组名仍走本地化，组内项是服务端文案。
    private var groups: [BenefitGroup] {
        BearyPlusBenefitsStore.shared.groupedBenefits.map { entry in
            BenefitGroup(nameKey: entry.group.nameKey, items: entry.items.map {
                BenefitItem(icon: $0.icon, name: $0.title, desc: $0.desc)
            })
        }
    }

    private let topBarView = UIView()

    private lazy var backButton: BearyGlassButton = {
        let buttonValue = BearyGlassButton.navCircle(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        buttonValue.tintColor = BearyColors.ink
        buttonValue.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        buttonValue.addTarget(self, action: #selector(backButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    private let titleLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.pageTitleFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.ink
        labelValue.textAlignment = .center
        labelValue.numberOfLines = 0
        labelValue.lineBreakMode = .byWordWrapping
        labelValue.setContentCompressionResistancePriority(.required, for: .vertical)
        labelValue.text = String(format: NSLocalizedString("plus.benefits.all_count", comment: ""), BearyPlusBenefitsStore.shared.visibleBenefits.count)
        return labelValue
    }()

    private let scrollView: UIScrollView = {
        let scrollValue = UIScrollView()
        scrollValue.translatesAutoresizingMaskIntoConstraints = false
        scrollValue.delaysContentTouches = false
        return scrollValue
    }()

    private let contentStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 0
        stackValue.alignment = .fill
        return stackValue
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        topBarView.translatesAutoresizingMaskIntoConstraints = false
        topBarView.backgroundColor = BearyColors.bg
        view.addSubview(topBarView)
        topBarView.addSubview(backButton)
        topBarView.addSubview(titleLabel)
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)

        rebuildContent()
        NotificationCenter.default.addObserver(self, selector: #selector(benefitsConfigDidUpdate), name: BearyPlusBenefitsStore.didUpdateNotification, object: nil)
        let bottomSpacer = UIView()
        bottomSpacer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bottomSpacer.heightAnchor.constraint(equalToConstant: BearySpace.xxxl),
        ])
        contentStack.addArrangedSubview(bottomSpacer)

        NSLayoutConstraint.activate([
            topBarView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // Bar height is a floor, not fixed: the title is pinned top and
            // bottom with padding, so at large text sizes the bar grows and
            // the wrapped title stays whole instead of truncating.
            topBarView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            backButton.leadingAnchor.constraint(equalTo: topBarView.leadingAnchor, constant: 16),
            backButton.centerYAnchor.constraint(equalTo: topBarView.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.centerXAnchor.constraint(equalTo: topBarView.centerXAnchor),
            titleLabel.topAnchor.constraint(equalTo: topBarView.topAnchor, constant: BearySpace.sm),
            titleLabel.bottomAnchor.constraint(equalTo: topBarView.bottomAnchor, constant: -BearySpace.sm),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: backButton.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: topBarView.trailingAnchor, constant: -52),
            scrollView.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentNarrowLeading,
            contentNarrowTrailing,
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentNarrowWidth,
        ])
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        rebuildContent()
    }

    @objc private func benefitsConfigDidUpdate() { rebuildContent() }

    /// 按当前配置重建标题计数与清单（polish-p3-18）；无可见权益显空态不留白。
    private func rebuildContent() {
        titleLabel.text = String(format: NSLocalizedString("plus.benefits.all_count", comment: ""), BearyPlusBenefitsStore.shared.visibleBenefits.count)
        // 末尾 spacer 在 viewDidLoad 后追加，重建时保留它、只换它之前的行。
        let spacer = contentStack.arrangedSubviews.last
        for arranged in contentStack.arrangedSubviews where arranged !== spacer {
            contentStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        if groups.isEmpty {
            let empty = BearyStateView()
            empty.translatesAutoresizingMaskIntoConstraints = false
            empty.configure(kind: .empty, title: NSLocalizedString("plus.benefits.empty", comment: ""), subtitle: nil, iconName: nil, actionTitle: nil)
            contentStack.insertArrangedSubview(empty, at: 0)
            return
        }
        var index = 0
        for group in groups {
            contentStack.insertArrangedSubview(groupHeader(group: group), at: index); index += 1
            contentStack.insertArrangedSubview(groupGrid(group: group), at: index); index += 1
        }
    }

    // MARK: - 内容列（Plus 页同款两分支互斥）
    /// 宽 ≤820：全宽；宽 ≥821：600 居中。两组只激活一组，
    /// 切换在 viewDidLayoutSubviews 里整组开关，状态不变不开关，避免布局循环。
    private lazy var contentNarrowLeading: NSLayoutConstraint = contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor)
    private lazy var contentNarrowTrailing: NSLayoutConstraint = contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor)
    private lazy var contentNarrowWidth: NSLayoutConstraint = contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
    private lazy var contentWideWidth: NSLayoutConstraint = contentStack.widthAnchor.constraint(equalToConstant: 600)
    private lazy var contentWideCenterX: NSLayoutConstraint = contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor)
    private var contentIsWide = false

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 仅 iPad 且宽 ≥821 用 600 居中，其余用全宽；切换时重算一次。
        let wantWide = BearyDesktop.isWide(view.bounds.width)
        if wantWide != contentIsWide {
            contentIsWide = wantWide
            contentNarrowLeading.isActive = !wantWide
            contentNarrowTrailing.isActive = !wantWide
            contentNarrowWidth.isActive = !wantWide
            contentWideWidth.isActive = wantWide
            contentWideCenterX.isActive = wantWide
        }
    }

    // MARK: - 组头与卡片宫格

    /// 组头：组名 14 加粗＋“N 项”13 灰（左右 16、顶 18、底 8）。
    private func groupHeader(group: BenefitGroup) -> UIView {
        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        let nameLabel = UILabel()
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = BearyDynamicType.sectionTitleFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = BearyColors.ink
        nameLabel.text = NSLocalizedString(group.nameKey, comment: "")
        let countLabel = UILabel()
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = BearyDynamicType.secondaryFont()
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = BearyColors.gray
        countLabel.text = String(format: NSLocalizedString("plus.benefits.group_count", comment: ""), group.items.count)
        header.addSubview(nameLabel)
        header.addSubview(countLabel)
        NSLayoutConstraint.activate([
            nameLabel.topAnchor.constraint(equalTo: header.topAnchor, constant: 18),
            nameLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: BearySpace.lg),
            nameLabel.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -BearySpace.sm),
            countLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            countLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: BearySpace.sm),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -BearySpace.lg),
        ])
        return header
    }

    /// 两列卡片宫格：每行两张，奇数组最后一行只留左卡（右位留空）。
    private func groupGrid(group: BenefitGroup) -> UIView {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let grid = UIStackView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.axis = .vertical
        grid.spacing = BearySpace.sm
        grid.alignment = .fill
        var index = 0
        while index < group.items.count {
            let row = UIStackView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.axis = .horizontal
            row.spacing = BearySpace.sm
            row.alignment = .fill
            row.distribution = .fillEqually
            row.addArrangedSubview(benefitCard(item: group.items[index]))
            if index + 1 < group.items.count {
                row.addArrangedSubview(benefitCard(item: group.items[index + 1]))
            } else {
                // 奇数最后一行：右位留空卡，保持左卡宽度与上行一致。
                let spacer = UIView()
                spacer.translatesAutoresizingMaskIntoConstraints = false
                spacer.backgroundColor = .clear
                row.addArrangedSubview(spacer)
            }
            grid.addArrangedSubview(row)
            index += 2
        }
        wrap.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: wrap.topAnchor),
            grid.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: BearySpace.lg),
            grid.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -BearySpace.lg),
            grid.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        return wrap
    }

    /// 单张卡：surface1 底、圆角 12、内边距 12；图标 22＋名 14 半粗在上行、
    /// 说明 11 灰在下行（说明可换行）。
    private func benefitCard(item: BenefitItem) -> UIView {
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = BearyColors.surface1
        card.layer.cornerRadius = BearyCorners.single
        card.clipsToBounds = true
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.sm
        row.alignment = .top
        // 图标取不到（admin 填错名）时退到 icon_star，不留空位。
        let iconView = UIImageView(image: BearyIconImages.image(named: item.icon, pointSize: 22) ?? BearyIconImages.image(named: "icon_star", pointSize: 22))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),
        ])
        let textColumn = UIStackView()
        textColumn.translatesAutoresizingMaskIntoConstraints = false
        textColumn.axis = .vertical
        textColumn.spacing = 0
        textColumn.alignment = .fill
        let nameLabel = UILabel()
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = BearyDynamicType.buttonCompactFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = BearyColors.ink
        nameLabel.numberOfLines = 0
        nameLabel.text = item.name
        let descLabel = UILabel()
        descLabel.translatesAutoresizingMaskIntoConstraints = false
        descLabel.font = BearyDynamicType.plusNoteFont()
        descLabel.adjustsFontForContentSizeCategory = true
        descLabel.textColor = BearyColors.gray
        descLabel.numberOfLines = 0
        descLabel.text = item.desc
        textColumn.addArrangedSubview(nameLabel)
        textColumn.addArrangedSubview(descLabel)
        row.addArrangedSubview(iconView)
        row.addArrangedSubview(textColumn)
        // polish-p3-19：整卡合并为一个读屏停靠（名＋说明），图标不单独停靠。
        card.isAccessibilityElement = true
        card.accessibilityLabel = item.name
        card.accessibilityValue = item.desc
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.md),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.md),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.md),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.md),
        ])
        return card
    }

    // MARK: - 动作

    @objc private func backButtonTapped() {
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }
}
