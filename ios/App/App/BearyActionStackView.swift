import UIKit

// O-2 拆分：操作行透传栈（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）


// MARK: - 操作行透传栈（A 批小修：actionStack 命中截断）

/// 普通 UIStackView、无高度约束、高度由 22pt 级子视图撑开时，子视图的
/// BearyHit44Button 扩后热区（上下各 11pt）会超出栈 bounds 而被截掉；
/// 本栈重写 point(inside:)：点落在栈内照常，落在外时只当它命中了某个
/// UIButton 子孙的扩后热区才放行（视觉尺寸与布局一字不动，只扩热区）。
final class BearyActionStackView: UIStackView {

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) {
            return true
        }
        for sub in arrangedSubviews {
            if self.hitExpandedButton(in: sub, point: point) {
                return true
            }
        }
        return false
    }

    /// 追加 1（B 法，今为兜底）：点赞—收藏间距改 BearySpace.xxl（24）后，
    /// 两钮 44pt 热区之间已留 4pt 间隙、不再重叠（见 actionStack 注释的算法），
    /// 本分支不再是重叠带的分流主路径；仅保留作舍入/边界点的确定性兜底——多钮
    /// 同时命中时按视觉中心最近者胜，单钮命中时走默认路径，spacer、公开行
    /// 等其他视图行为一字不动。旧行为注记：间距 16 时两 44pt 热区重叠 4pt，
    /// UIKit 默认按子视图逆序命中，重叠带一律落到右侧钮。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard self.point(inside: point, with: event) else { return nil }
        var claimants: [UIButton] = []
        collectClaimingButtons(in: self, point: point, event: event, into: &claimants)
        if claimants.count >= 2 {
            var best: UIButton?
            var bestDistance: CGFloat = .greatestFiniteMagnitude
            for button in claimants {
                let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: self)
                let distance = abs(center.x - point.x)
                if distance < bestDistance {
                    bestDistance = distance
                    best = button
                }
            }
            return best
        }
        return super.hitTest(point, with: event)
    }

    /// 递归收集扩后热区命中该点的 UIButton 子孙（隐藏/不可交互/透明者不算，
    /// 与 UIKit hitTest 的可达条件一致；isEnabled 不参与判定，禁用钮仍占位吞点，
    /// 与现行行为一致）。
    private func collectClaimingButtons(in view: UIView, point: CGPoint, event: UIEvent?, into out: inout [UIButton]) {
        for sub in view.subviews {
            guard sub.isHidden == false, sub.alpha >= 0.01, sub.isUserInteractionEnabled else { continue }
            if let button = sub as? UIButton {
                let local = sub.convert(point, from: self)
                if button.point(inside: local, with: event) {
                    out.append(button)
                }
            }
            collectClaimingButtons(in: sub, point: point, event: event, into: &out)
        }
    }

    private func hitExpandedButton(in view: UIView, point: CGPoint) -> Bool {
        if view.isHidden {
            return false
        }
        if let button = view as? UIButton {
            let local = view.convert(point, from: self)
            if button.point(inside: local, with: nil) {
                return true
            }
        }
        for sub in view.subviews {
            if self.hitExpandedButton(in: sub, point: point) {
                return true
            }
        }
        return false
    }
}
