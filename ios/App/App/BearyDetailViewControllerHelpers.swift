import UIKit

// O-2 拆分：noteMutualFriend＋图片条捏合 helpers＋通知 handlers（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController {

    /// 2026-12-06 本地优先收窄：互关裁决已删，本函数为空壳——
    /// SceneDelegate 的补拉链路仍在调它（互关结论已恒为 false），
    /// 接线方清理后删。
    func noteMutualFriend(_ mutual: Bool, forEntryId id: String?) {
        _ = mutual
        _ = id
    }

    func installImageStripPinch() {
        stripPinch.install(target: self, action: #selector(imageStripPinched(_:)), delegate: self, on: imagesScrollView)
    }

    /// 捏合跟手圆角（共享状态机入口）。
    func applyImageStripCornerRadius(progress: CGFloat) {
        stripPinch.applyCornerRadius(imageSlots, progress: progress)
    }

    @objc func imageStripPinched(_ gesture: UIPinchGestureRecognizer) {
        // 轮播档不捏合（整页滚动，间距恒 0；捏合只在横列档）。
        guard !imageCarousel.isActive else {
            stripPinch.cancelForBlockedPresentation(slots: imageSlots, stack: imagesStack, normalizeRow: !imageCarousel.isActive)
            return
        }
        stripPinch.handle(gesture, slots: imageSlots, stack: imagesStack, scrollView: imagesScrollView, visibleCount: imageSlots.filter { !$0.isHidden }.count, settleDuration: BearyMotion.normal)
    }

    func resetImageStripPinch() {
        imageCarousel.cancelInteractionForReset()
        stripPinch.reset(slots: imageSlots, stack: imagesStack, scrollView: imagesScrollView, scrollEnabled: !imageCarousel.isActive)
    }

    /// 图片排版切档：重绘图片区（renderImages 按新档排版，阅读位置不动）。
    @objc func handleImageLayoutChanged() {
        renderImages()
    }

    /// 登录后原页刷新（.bearyUserDidChange）：容器只在用户 id 真变时发
    /// 本通知（重复 /me 不发），到这里即身份已变。⋯ 显隐只认身份不认取数，
    /// 先立即刷一次（登录瞬间即出现）；回应状态须问服务端，走既有补拉
    /// retryFetchDetail——回包经 update(with:) 合并、按阅读锚点恢复位置，
    /// 回应行原位替换，不重开页面、不跳滚动。补拉失败走既有失败态
    /// （旧内容＋横幅重试）。
    @objc func handleUserChangedNotification() {
        guard isViewLoaded else { return }
        localBucketAuthorCache.removeAll()
        refreshAuthorActions()
        updateCommentsSection()
        // An offscreen detail must also withdraw its old comment projection.
        // Preserve the existing visible-page-only supplement request.
        guard view.window != nil else { return }
        // 游客本地日记：只在本地 −1 桶、服务端无此 id，登录后不补拉——
        // 否则 fetch 本地 id 必 404，走 showBecameInvisible 撤下全文。
        guard entry.authorId != BearySampleDiaries.guestAccountId else { return }
        retryFetchDetail()
    }
}
