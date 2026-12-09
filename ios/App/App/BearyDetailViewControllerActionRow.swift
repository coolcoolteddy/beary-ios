import UIKit

// O-2 拆分：点赞标题＋操作行刷新＋拒绝动效（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController {

    // MARK: - 操作行

    /// D1（审计五轮第 6 项，规范 §6）：点赞数变化时 0.18s opacity 交叉淡变
    /// （BearyMotion.localStateDuration，站内 contentLabel 同款 transitionCrossDissolve）；
    /// 数字未变、减动效开、或按钮未进窗口时直设终值；宽度与数字同 0.18s 走——
    /// 约束先改终值，再在同 dur 的 animate 里 layoutIfNeeded，栈内邻钮
    /// （收藏/分享）平滑滑到终位，不再瞬间横移；0 仍走现行分支
    /// （setTitle(nil)＋宽只剩图标宽），语义不动。
    func setLikeTitle(_ title: String?, width: CGFloat) {
        let oldWidth = likeButtonWidthConstraint?.constant ?? width
        likeButtonWidthConstraint?.constant = width
        guard likeButton.title(for: .normal) != title,
              !UIAccessibility.isReduceMotionEnabled,
              likeButton.window != nil else {
            likeButton.setTitle(title, for: .normal)
            return
        }
        UIView.transition(with: likeButton, duration: BearyMotion.localStateDuration, options: .transitionCrossDissolve, animations: {
            self.likeButton.setTitle(title, for: .normal)
        })
        // 宽度变化与数字淡变同 0.18s：约束已是终值，layoutIfNeeded 把栈内
        // 邻钮平滑推到终位；宽未变（同位数）时不另启动画。
        if oldWidth != width, let stackView = likeButton.superview {
            UIView.animate(withDuration: BearyMotion.localStateDuration, animations: {
                stackView.layoutIfNeeded()
            })
        }
    }


    /// 点赞点亮走红色，与现有先行反馈口径；数字只 setTitle，不重建行。
    /// 批 B 操作行（首页同款）：赞左、分享钉右缘，无回应钮。
    /// 2026-12-06 本地优先收窄：点赞计数全删，只留爱心开关（图标宽即按钮宽）。
    func refreshActionRow() {
        actionStack.isHidden = false

        let liked = entry.likedByMe ?? false
        let heartImage = BearyFeedIconCache.image(named: liked ? "icon_heart_fill" : "icon_heart", pointSize: 24)
            ?? BearyFeedIconCache.image(named: "icon_heart", pointSize: 24)
        likeButton.setImage(heartImage, for: .normal)
        // 计数已删：setTitle(nil) 后宽度只剩图标宽，不占数字位、不留残影。
        let imageWidth = heartImage?.size.width ?? 24
        setLikeTitle(nil, width: imageWidth)
        likeButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpacing.iconTextGap, bottom: 0, right: 0)
        likeButton.tintColor = liked ? BearyColors.likeRed : BearyColors.gray
        // H4：已赞计数走 destructiveText #C92A2A（卡片同款；爱心填色留 likeRed）。
        likeButton.setTitleColor(liked ? BearyColors.destructiveText : BearyColors.gray, for: .normal)
        likeButton.setTitleColor(liked ? BearyColors.destructiveText : BearyColors.gray, for: .highlighted)

        let labels = BearyActionAccessibility.labels(liked: liked)
        likeButton.accessibilityLabel = labels

        // 卡片互动门控同口径：2026-10-31 私密自互动口径——点赞为“公开 或 作者本人”
        // 时正常显示，非作者看非公开篇仍压暗。
        // 注意：非作者的非公开互动按钮不禁用（首页卡片禁用），点按仍走详情原有拒绝动效 + toast
        // （审计 P2-11 口径），有明确反馈而非静默无反应。
        // 2026-12-06 点赞是给自己的个人标记：作者本人点自己私密日记上的点赞
        // 与公开篇同款可用（服务端已放行作者本人点自己私密篇），不再禁用＋置灰。
        let publicOK = entry.isPublic == true
        let interactOK = publicOK || isAuthor
        likeButton.isEnabled = true
        likeButton.alpha = interactOK ? 1.0 : 0.4
    }

    func playDenyShake(on button: UIButton) {
        BearyIconMotion.playDenyShake(on: button, key: "bearyDetailDenyShake")
    }
}
