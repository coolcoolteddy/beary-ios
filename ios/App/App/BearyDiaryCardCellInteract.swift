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
        if cardMode == .feed, let iv = sender.view as? UIImageView,
           iv.subviews.contains(where: { ($0 as? BearyFeedRetryButton)?.isHidden == false }) { return }
        guard currentImageKeys.indices.contains(tappedIndex) else { return }
        let key = currentImageKeys[tappedIndex]
        guardLockAccessThen { [weak self] in
            guard let self, self.currentImageKeys.indices.contains(tappedIndex),
                  self.currentImageKeys[tappedIndex] == key else { return }
            // Unlock may switch the strip to a grid. Resolve the actual slot after layout.
            let origin = self.imageSlotOrigin(at: tappedIndex)
            let thumbnail = (origin?.element as? UIImageView)?.image
            if self.cardMode == .feed {
                self.onImageTapped?(tappedIndex, origin?.frame, thumbnail)
            } else {
                self.onTapImages?(self.currentImageKeys, tappedIndex, origin?.frame, thumbnail)
            }
        }
    }


}
