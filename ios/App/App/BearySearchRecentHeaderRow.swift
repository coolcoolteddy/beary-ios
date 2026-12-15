import UIKit

// O-2 拆分：最近搜索标题行（清除热区扩出）（自 BearySearchViewController.swift 纯搬移，零行为变化）

final class BearySearchRecentHeaderRow: UIStackView {
    weak var clearButton: UIButton?

    private func expandedClearRect() -> CGRect? {
        guard let button = clearButton else { return nil }
        // frame 与 bounds 同宽高，扩量按 frame 算与原 bounds 口径一致。
        return BearyHit44.expandedRect(for: button.frame)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        guard let rect = expandedClearRect() else { return false }
        return rect.contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let button = clearButton, let rect = expandedClearRect(), rect.contains(point) {
            let local = convert(point, to: button)
            if button.point(inside: local, with: event) { return button }
        }
        return super.hitTest(point, with: event)
    }
}
