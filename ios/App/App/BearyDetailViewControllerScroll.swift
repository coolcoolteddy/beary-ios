import UIKit

// O-2 拆分：UIScrollViewDelegate：图片条滚动转发（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === imagesScrollView else { return }
        imageCarousel.scrollViewDidScroll(scrollView)
    }
}
