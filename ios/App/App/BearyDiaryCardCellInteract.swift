import UIKit

// O-2 拆分：交互（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

extension BearyDiaryCardCell {

    // MARK: - 交互

    /// F1：点图进查看器（带下标）；正文点按走行导航进详情（展开只走「展开全文」钮）。
    /// 重试图标可见时点按只走重试，不进查看器（钮是槽位子视图，父层手势可能同收该点按）。
    @objc func imageTapped(_ sender: UITapGestureRecognizer) {
        // 实况长按后的抬手点按：压住一次，不进灯箱（覆盖层在长按 began 时
        // 已置 3 秒窗，ended 后又延 0.35 秒；窗外点按照常进灯箱）。
        let tappedIndex = sender.view?.tag ?? -1
        if tappedIndex >= 0, tappedIndex < imageSlotLiveViews.count,
           let until = imageSlotLiveViews[tappedIndex].suppressTapUntil, until > Date() {
            return
        }
        if cardMode == .feed {
            if let iv = sender.view as? UIImageView,
               iv.subviews.contains(where: { ($0 as? BearyFeedRetryButton)?.isHidden == false }) {
                return
            }
            let index = sender.view?.tag ?? 0
            if index < 0 || index >= currentImageKeys.count { return }
            // 日记上锁：图片条点按先验锁，泡沫消散后才开灯箱。
            let frame = sender.view.map { $0.convert($0.bounds, to: nil) }
            let thumbnail = (sender.view as? UIImageView)?.image
            guardLockAccessThen { [weak self] in
                self?.onImageTapped?(index, frame, thumbnail)
            }
            return
        }
        // N7 主页图片条点按：下标取自槽位 tag，keys 为 configure 存下的本条图 key；
        // 手势截获此次点按，行点按进详情（didSelectRowAt）不再触发（时间线／首页同款守卫）；
        // 卡片其他区域无手势，仍走 didSelectRowAt 进详情。
        let index = sender.view?.tag ?? 0
        guard index >= 0, index < currentImageKeys.count else { return }
        // 日记上锁：图片条点按先验锁，泡沫消散后才开灯箱。
        let frame = sender.view.map { $0.convert($0.bounds, to: nil) }
        let thumbnail = (sender.view as? UIImageView)?.image
        guardLockAccessThen { [weak self] in
            guard let self = self else { return }
            self.onTapImages?(self.currentImageKeys, index, frame, thumbnail)
        }
    }


}
