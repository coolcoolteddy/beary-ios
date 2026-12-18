import UIKit

// ===== 全 App 共用顶栏（返回按钮统一第 1 支，2026-11-29 Li 定机械组＋离群组一起做）=====
// 规格：icon_back 24pt、墨色、返回玻璃圆（BearyGlassButton.navCircle）、44×44、左＝顶栏＋16、
// 顶栏高 60（2026-11-23 Li 定全站统一 60；2026-12-13 设置页真机实测 44 时返回圆填满栏高、滚动后与卡片相切，落地 60 给圆上下各留 8）、标题 17 bold 居中（固定高度容器版，超大字号截断到 20pt 防撑破）。
// 只做返回＋标题，不做右侧按钮——需要右侧钮的页（如个人页的更多／分享）
// 把自己的钮加进本栏，再补一条标题尾缘约束即可。
// 顶锚点由调用方定：默认安全区顶；个人页容器态吸顶要贴 view.top 时传
// .viewTop，或用 topConstraint(in:anchor:) 拿回约束自己在两锚点间开关。
final class BearyTopBar: UIView {

    /// 顶栏顶锚点：safeArea＝父 view 安全区顶（主流全屏 modal），
    /// viewTop＝父 view 顶（个人页容器态吸顶、封面伸进状态栏）。
    enum TopAnchor {
        case safeArea
        case viewTop
    }

    /// 默认顶栏高 60pt（全站统一口径，返回圆 44 居中上下各留 8）。
    static let defaultHeight: CGFloat = 60

    /// 返回钮：icon_back 24pt、墨色、44×44 玻璃圆，点按走 onBack。
    let backButton: BearyGlassButton

    /// 标题：17 bold 居中，调用方事后改 text / isHidden 即可。
    let titleLabel: UILabel

    /// 本栏高：init 参数存下来，供 heightConstraint 懒初始化用。
    private let barHeight: CGFloat

    /// 本栏高约束：调用方改 constant 即可（如个人页 modal 60／容器态 0），不用另建。
    /// 懒初始化——高约束要挂 heightAnchor，须等 super.init 之后才能建。
    private(set) lazy var heightConstraint: NSLayoutConstraint = heightAnchor.constraint(equalToConstant: barHeight)

    private var onBack: (() -> Void)?

    /// - Parameters:
    ///   - title: 标题文案（nil 即空标题，调用方事后给 titleLabel.text 赋值也行）。
    ///   - height: 顶栏高，默认 60。
    ///   栏底色固定 bg（与页面同色，静止态无横带；2026-12-13 合集页传 surface1 显浅灰带实证，不再开放传色）。
    ///   - onBack: 返回钮点按回调。
    init(title: String? = nil, height: CGFloat = defaultHeight, backLeadingInset: CGFloat = BearySpace.lg, titleTrailingInset: CGFloat = BearySpace.lg, adaptiveHeight: Bool = false, onBack: (() -> Void)? = nil) {
        self.barHeight = height
        self.onBack = onBack
        backButton = BearyGlassButton.navCircle(type: .system)
        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        backButton.tintColor = BearyColors.ink
        backButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        backButton.bearyAddPressFeedback()
        titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = adaptiveHeight ? 0 : 1
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.text = title
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        self.backgroundColor = BearyColors.bg
        addSubview(backButton)
        addSubview(titleLabel)
        backButton.addTarget(self, action: #selector(backButtonTapped), for: .touchUpInside)
        if adaptiveHeight {
            // 大字号长高：栏高下限 60、标题上下各留 6、封顶 88；常规字号 60，
            // 标题高+12 的内容等式只在标题撑过 60 时接管长高。
            heightConstraint.isActive = false
            let contentHeight = heightAnchor.constraint(equalTo: titleLabel.heightAnchor, constant: 12)
            // 999 钉常态高（750 与标签压缩阻力同级、高度欠定会漂，同年报塌宽族）。
            contentHeight.priority = UILayoutPriority(999)
            NSLayoutConstraint.activate([
                heightAnchor.constraint(greaterThanOrEqualToConstant: height),
                contentHeight,
                heightAnchor.constraint(lessThanOrEqualToConstant: 88),
                titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: BearySpace.tightGap),
                titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -BearySpace.tightGap),
            ])
        }
        if !adaptiveHeight { heightConstraint.isActive = true }
        NSLayoutConstraint.activate([
            backButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: backLeadingInset),
            backButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: backButton.trailingAnchor, constant: BearySpace.sm),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -titleTrailingInset),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 返回一条顶锚约束（不激活）：调用方按需在 safeArea／viewTop 间二选一开关。
    func topConstraint(in parent: UIView, anchor: TopAnchor) -> NSLayoutConstraint {
        switch anchor {
        case .safeArea:
            return topAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.topAnchor)
        case .viewTop:
            return topAnchor.constraint(equalTo: parent.topAnchor)
        }
    }

    @objc private func backButtonTapped() {
        onBack?()
    }
}
