import UIKit

/// 「刷新失败 · 重试」常驻横条：时间线用。
/// 外观与各页旧自写版一致：底色 = bg 上叠 12% 语义红（不透明复合色，深浅模式
/// 各自按当前 trait 混合，与旧“red 0.12 透在 bg 上”的观感一致；覆盖式须不透明，
/// 否则列表内容会透过半透明条显出来）＋「刷新失败」14pt ink＋「重试」14 semibold ink。
/// 各页自留：顶约束（钉在哪）与重试回调（重拉哪）；最小高 44 由本条自己定。
final class RefreshFailedBanner: UIView {
    /// 重试点按时调用，时间线接自己的重拉（reloadTimeline）。
    var onRetry: (() -> Void)?

    /// 条当前是否在屏（含淡出中途，isHidden 落定前仍为真）。
    var isBannerVisible: Bool { !isHidden }

    private let messageLabel = UILabel()
    private let retryButton = UIButton(type: .system)

    /// - Parameter retryAccessibilityHint: 重试钮的无障碍提示，写自己的重拉对象
    ///   （如“重新拉取时间线，不改变当前列表位置”）。
    init(retryAccessibilityHint: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = UIColor { trait in
            let base = BearyColors.bg.resolvedColor(with: trait)
            let tint = BearyColors.red.resolvedColor(with: trait)
            var baseR: CGFloat = 0, baseG: CGFloat = 0, baseB: CGFloat = 0, baseA: CGFloat = 0
            var tintR: CGFloat = 0, tintG: CGFloat = 0, tintB: CGFloat = 0, tintA: CGFloat = 0
            base.getRed(&baseR, green: &baseG, blue: &baseB, alpha: &baseA)
            tint.getRed(&tintR, green: &tintG, blue: &tintB, alpha: &tintA)
            let a: CGFloat = 0.12
            return UIColor(red: tintR * a + baseR * (1 - a),
                           green: tintG * a + baseG * (1 - a),
                           blue: tintB * a + baseB * (1 - a),
                           alpha: 1)
        }
        isHidden = true
        alpha = 0
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.font = BearyDynamicType.buttonRegularFont()
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.textColor = BearyColors.ink
        messageLabel.numberOfLines = 1
        messageLabel.lineBreakMode = .byTruncatingTail
        // 窄屏大字号先截文案保重试钮完整（与统一浮条同口径）。
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        messageLabel.text = NSLocalizedString("common.refresh_failed", comment: "")
        addSubview(messageLabel)
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
        retryButton.titleLabel?.font = BearyDynamicType.buttonCompactFont()
        retryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        retryButton.setTitleColor(BearyColors.ink, for: .normal)
        retryButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        retryButton.accessibilityLabel = NSLocalizedString("common.retry", comment: "")
        retryButton.accessibilityHint = retryAccessibilityHint
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        retryButton.bearyAddPressFeedback()
        addSubview(retryButton)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            messageLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            // 文案上下钉边（照统一 toast/撤销条）：字体不封顶缩放，
            // AX 大字号时条高随内容长，44 只作下限，默认字号仍 44。
            messageLabel.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.compactInset),
            messageLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.compactInset),
            retryButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            retryButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            // 重试钮热区不出条（照撤销条）：上下夹在条内。
            retryButton.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            retryButton.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            retryButton.leadingAnchor.constraint(greaterThanOrEqualTo: messageLabel.trailingAnchor, constant: 8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 显隐：覆盖式只淡入淡出；`animated: false` 时直设终值
    /// （瞬时显隐，表顶约束由本页自己切换）。
    /// 收起动画被新显隐打断时 completion 的 finished 为 false，不藏条，防新显的条
    /// 被旧收起动画的 completion 误藏。
    func setVisible(_ visible: Bool, animated: Bool = true) {
        if visible {
            isHidden = false
            guard animated, BearyMotion.animated(true) else {
                alpha = 1
                return
            }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                self.alpha = 1
            })
        } else {
            guard animated, BearyMotion.animated(true) else {
                alpha = 0
                isHidden = true
                return
            }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                self.alpha = 0
            }, completion: { finished in
                if finished {
                    self.isHidden = true
                }
            })
        }
    }

    @objc private func retryTapped() {
        onRetry?()
    }
}
