import UIKit

/// 滚动收栏进度跟踪（Li 2026-12-21 定根本修法：顶栏＋吸顶条合成
/// 整体、位置由滚动实时驱动，不再各跑动画）。滚动位移 1:1 换算成
/// 收起进度（60pt 行程走满 0→1），手指停哪栏停哪；松手后由容器
/// 吸附到最近的显／藏终态。近顶进度封顶为离顶距离占比，回顶过程
/// 栏随位置自然展开，不等到顶才整块弹回。返回新进度，nil=不变。
struct BearyChromeScrollTracker {
    static func cap(distance: CGFloat) -> CGFloat {
        distance <= 1 ? 0 : min(distance / 60, 1)
    }

    static func settle(progress: CGFloat, distance: CGFloat) -> CGFloat {
        cap(distance: distance) == 1 && progress >= 0.5 ? 1 : 0
    }

    private var lastOffset: CGFloat?

    mutating func reset() {
        lastOffset = nil
    }

    mutating func rebase(offsetY: CGFloat) {
        lastOffset = offsetY
    }

    /// userScrolling=false（程序化跳位／布局纠正）不按位移推进，
    /// 越过近顶上限就直接展开。同步锚点恢复可能没有结束回调。
    mutating func update(offsetY: CGFloat, topInset: CGFloat,
                         userScrolling: Bool,
                         currentProgress: CGFloat) -> CGFloat? {
        defer { lastOffset = offsetY }
        let distanceFromTop = offsetY + topInset
        let cap = Self.cap(distance: distanceFromTop)
        if cap == 0 {
            return currentProgress == 0 ? nil : 0
        }
        // 近顶封顶：离顶不足一个行程时，收起量不得超过离顶距离。
        if currentProgress > cap {
            return userScrolling ? cap : 0
        }
        guard userScrolling, let last = lastOffset else { return nil }
        let delta = offsetY - last
        guard delta != 0 else { return nil }
        let progress = min(max(currentProgress + delta / 60, 0), cap)
        return progress == currentProgress ? nil : progress
    }
}
