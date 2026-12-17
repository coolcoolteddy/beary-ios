import UIKit

// O-2 拆分：月份节标题（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

/// 体验检查第 11 项：月份节标题（与本文件同文件，不新增文件）——
/// 样式沿用表情选择器“最近使用”节标题口径：13 半粗 scaled、灰字、
/// 左 inset 与网格 sectionInset 左边（BearySpace.lg）对齐；不新增图标与按钮。
final class BearyProfilePhotosMonthHeaderView: UICollectionReusableView {

    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.secondarySemiboldFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.gray
        titleLabel.numberOfLines = 0
        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.lg),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -BearySpace.lg),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: BearySpace.sm),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -BearySpace.sm),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String) {
        titleLabel.text = title
    }
}
