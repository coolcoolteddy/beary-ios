import UIKit

/// 标签行横滑容器（时间线／卡片／详情／照片墙月份条共用）：chip 视觉高 28、走 BearyHit44Button 把命中扩到 44
/// （上下各 8），但容器与栈同为 28 高，默认 hitTest 会在容器 bounds 外截掉
/// 扩区（回应行 BearyEmoteFlowView 同款问题）。此处只放行命中某枚可见 chip
/// 扩后热区的点并直返该钮；横向不越容器可见框，整枚滑出框外被裁掉的 chip
/// 不认领；多枚同时命中（短 chip 横向扩区在 8pt 间距里重叠）按中心最近者胜。
/// 视觉尺寸与布局一字不动。
final class BearyTimelineTagsScrollView: UIScrollView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        return claimingButton(at: point, with: event) != nil
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isHidden == false, alpha >= 0.01, isUserInteractionEnabled else { return nil }
        if let button = claimingButton(at: point, with: event) { return button }
        return super.hitTest(point, with: event)
    }

    private func claimingButton(at point: CGPoint, with event: UIEvent?) -> UIButton? {
        // 横向只认可见框内：bounds 原点即 contentOffset，框外点（滑出被裁的
        // chip 扩区）不放行；纵向扩区由 chip 自身 point(inside:) 判定。
        guard point.x >= bounds.minX, point.x <= bounds.maxX else { return nil }
        var claimants: [UIButton] = []
        collectClaimingButtons(in: self, point: point, event: event, into: &claimants)
        guard claimants.count > 1 else { return claimants.first }
        var best: UIButton?
        var bestDistance: CGFloat = .greatestFiniteMagnitude
        for button in claimants {
            let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: self)
            let dx = center.x - point.x
            let dy = center.y - point.y
            let distance = dx * dx + dy * dy
            if distance < bestDistance {
                bestDistance = distance
                best = button
            }
        }
        return best
    }

    private func collectClaimingButtons(in view: UIView, point: CGPoint, event: UIEvent?, into out: inout [UIButton]) {
        for sub in view.subviews {
            guard sub.isHidden == false, sub.alpha >= 0.01, sub.isUserInteractionEnabled else { continue }
            if let button = sub as? UIButton {
                // 只认至少一部分在可见框内的 chip，整枚滑出框外被裁掉的不认领。
                let buttonRect = button.convert(button.bounds, to: self)
                if buttonRect.intersects(bounds) {
                    let local = button.convert(point, from: self)
                    if button.point(inside: local, with: event) {
                        out.append(button)
                    }
                }
            }
            collectClaimingButtons(in: sub, point: point, event: event, into: &out)
        }
    }
}
