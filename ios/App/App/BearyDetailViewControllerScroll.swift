import UIKit

// O-2 拆分：UIScrollViewDelegate：图片条滚动转发
// 页标题日期时间常驻顶栏中间（2026-12-17 Li 定），不再随滚动淡入淡出。

extension BearyDetailViewController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === imagesScrollView {
            imageCarousel.scrollViewDidScroll(scrollView)
            // 图片位置实时上报同步时间线卡（返回落同图）；程序定页／
            // 定偏移同样上报，同步端同值守卫不回环。
            let position = currentImageStripPosition
            onImageStripPositionChanged?(position.page, position.offset)
        }
    }
}
