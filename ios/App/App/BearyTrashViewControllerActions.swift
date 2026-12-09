import UIKit

// O-2 拆分：交互（关闭／重试／登录）（自 BearyTrashViewController.swift 纯搬移，零行为变化）

extension BearyTrashViewController {

    // MARK: - 交互

    @objc func closeTapped() {
        // 7-5：无 onClose 时默认 dismiss，不留无出口页（现行容器有接线，走原回调）。
        if let handler = onClose {
            handler()
        } else {
            dismiss(animated: UIAccessibility.isReduceMotionEnabled == false, completion: nil)
        }
    }

    @objc func retryTapped() {
        loadFirstPage()
    }

    /// 翻页失败尾部重试唯一入口：直接走已有翻页入口 loadMoreIfNeeded
    ///（只续拉下一页；入口内守门：加载中/静默刷新中/无更多页时不触发，
    /// 此时重试节保留；新一轮开始时入口先撤节，成功后节不再出现）。
    @objc func retryLoadMoreTapped() {
        loadMoreIfNeeded()
    }

    @objc func loginTapped() {
        onRequireLogin?()
    }
}
