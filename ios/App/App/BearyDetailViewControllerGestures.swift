import UIKit

// O-2 拆分：UIGestureRecognizerDelegate：捏合与平移共存（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 只放行本图片条捏合与条自身滚动平移的共存：捏合 began 即禁了条的
        // 滚动，故自家平移本就滑不动；外层列表/详情页的竖滑若也放行，
        // 两指捏合时手指稍带竖向漂移就会一边捏合一边滚页。先识别意图者胜：
        // 捏合先成立则外层平移失败，竖滑先成立则捏合失败，不再双轨并行。
        // 该 delegate 只挂在捏合手势上，不影响点赞、点图等其他手势。
        return otherGestureRecognizer is UIPanGestureRecognizer
            && otherGestureRecognizer.view === imagesScrollView
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // 评论行左滑只认横向主导：竖向为主时不开始，详情页纵滚照常。
        if gestureRecognizer.name == "commentSwipe",
           let pan = gestureRecognizer as? UIPanGestureRecognizer {
            // R2 L-04：先看已发生的位移方向（shouldBegin 时速度可能
            // 还没起来、接近 0 比较不稳），位移为零才回落速度。
            let translation = pan.translation(in: pan.view)
            if translation.x != 0 || translation.y != 0 {
                return abs(translation.x) > abs(translation.y)
            }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
        return true
    }
}
