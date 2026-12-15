import UIKit

// O-2 拆分：回收站首屏骨架行（自 BearyTrashViewController.swift 纯搬移，零行为变化）

// MARK: - 回收站首屏骨架行

/// 回收站首屏骨架行：与真实回收站行同结构——surface1 卡片内两行摘要条、
/// 一行 meta 条、底下一行两个按钮条；扫光走共享 BearySkeletonShimmerView，
/// 与私信／通知骨架行同口径。无文字、不冒充内容，读屏跳过。
final class BearyTrashSkeletonRowView: UIView {

    private let summaryBar1 = BearySkeletonShimmerView.bar(height: 16)
    private let summaryBar2 = BearySkeletonShimmerView.bar(height: 16)
    private let metaBar = BearySkeletonShimmerView.bar(width: 120, height: 12)
    private let restoreBar = UIView()
    private let purgeBar = UIView()
    private lazy var shimmerView = BearySkeletonShimmerView(blocks: [summaryBar1, summaryBar2, metaBar, restoreBar, purgeBar])

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = BearyColors.surface1
        layer.cornerRadius = BearyCorners.single
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        isUserInteractionEnabled = false
        for bar in [restoreBar, purgeBar] {
            bar.backgroundColor = BearySkeletonShimmerView.baseColor()
            bar.layer.cornerRadius = BearyCorners.single
        }
        let spacerView = UIView()
        spacerView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttonsRow = UIStackView(arrangedSubviews: [restoreBar, spacerView, purgeBar])
        buttonsRow.axis = .horizontal
        buttonsRow.alignment = .center
        buttonsRow.spacing = BearySpace.sm
        summaryBar1.translatesAutoresizingMaskIntoConstraints = false
        summaryBar2.translatesAutoresizingMaskIntoConstraints = false
        metaBar.translatesAutoresizingMaskIntoConstraints = false
        restoreBar.translatesAutoresizingMaskIntoConstraints = false
        purgeBar.translatesAutoresizingMaskIntoConstraints = false
        buttonsRow.translatesAutoresizingMaskIntoConstraints = false
        shimmerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(summaryBar1)
        addSubview(summaryBar2)
        addSubview(metaBar)
        addSubview(buttonsRow)
        addSubview(shimmerView)
        NSLayoutConstraint.activate([
            // 与真实行同几何：内边距上 14／下 14、左右 16；摘要两行、meta 行、
            // 按钮行 44（间距 8／10／10 与 makeRowView 的 6／10 同量级）。
            summaryBar1.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.cardInset),
            summaryBar1.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            summaryBar1.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            summaryBar2.topAnchor.constraint(equalTo: summaryBar1.bottomAnchor, constant: 8),
            summaryBar2.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            summaryBar2.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.7, constant: -16),
            metaBar.topAnchor.constraint(equalTo: summaryBar2.bottomAnchor, constant: BearySpace.compactInset),
            metaBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            buttonsRow.topAnchor.constraint(equalTo: metaBar.bottomAnchor, constant: BearySpace.compactInset),
            buttonsRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            buttonsRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            buttonsRow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.cardInset),
            restoreBar.widthAnchor.constraint(equalToConstant: 84),
            restoreBar.heightAnchor.constraint(equalToConstant: 44),
            purgeBar.widthAnchor.constraint(equalToConstant: 104),
            purgeBar.heightAnchor.constraint(equalToConstant: 44),
            shimmerView.topAnchor.constraint(equalTo: topAnchor),
            shimmerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            shimmerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            shimmerView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 骨架显隐时由页里显式起停扫光（stack 内隐藏行不离窗口，
    /// didMoveToWindow 不会补停；显现时若布局未跑完，layoutSubviews 会补起）。
    func setShimmerActive(_ active: Bool) {
        if active {
            shimmerView.startShimmer()
        } else {
            shimmerView.stopShimmer()
        }
    }
}
