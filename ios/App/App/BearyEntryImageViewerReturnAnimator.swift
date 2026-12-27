import UIKit
import Photos
import ObjectiveC

// O-2 拆分：关场回到原处动画器（自 BearyEntryImageViewerViewController.swift 纯搬移，零行为变化）

/// 关场回到原处动画器（点按关闭、下甩关闭、灯箱内“查看日记”跳转关场
/// 全部走它，动画路径只有这一条，不留一种闪一种不闪）。
///
/// 闪的根因（旧 BearyImageViewerFadeAnimator 关场分支）：.fullScreen 模态
/// 在 present 完成后会把底层页从层级里移除；旧关场动画只把 fromView 的
/// alpha 淡到 0，却没有先把底层页（toView）加回 container——160ms 里
/// container 底层是窗口黑底，动画结束底层页才瞬间恢复，视觉上就是闪一下。
/// 本动画器关场第一步就把 toView 加到 fromView 之下、铺满 container，
/// 再淡 fromView／缩图，底层页全程在位，结束时不再有“突然出现”的一帧。
final class BearyImageViewerReturnAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private weak var viewer: BearyEntryImageViewerViewController?

    init(viewer: BearyEntryImageViewerViewController) {
        self.viewer = viewer
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        return BearyMotion.normal
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        let container = transitionContext.containerView
        guard let fromView = transitionContext.view(forKey: .from),
              let toView = transitionContext.view(forKey: .to) else {
            transitionContext.completeTransition(false)
            return
        }
        // 底层页先就位（见上闪的根因），再做一切动画。
        toView.frame = container.bounds
        container.addSubview(toView)
        container.addSubview(fromView)

        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        guard reduceMotion == false,
              let viewer = viewer,
              let origin = viewer.dismissOriginFrame(),
              let start = viewer.dismissStartInfo() else {
            // 兜底：减动效、无图、无原处、翻页后关场——走 0.26s 淡出，
            // 但 toView 已在位，同样不闪。
            UIView.animate(withDuration: reduceMotion ? 0 : BearyMotion.normal, animations: {
                fromView.alpha = 0
            }, completion: { _ in
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            })
            return
        }

        // 主路径：原图藏起，临时图从灯箱显示位缩回原处缩略图位；
        // 临时图盖在 fromView 之上，fromView 底色与自身 alpha 同步淡出，
        // 原处缩略图是被临时图盖着“长出来”的，结束前不会突然跳出来抢位。
        viewer.setDismissChromeHidden(true)
        viewer.setDismissImageHidden(true)
        let startRect = fromView.convert(start.rect, to: container)
        // 审计 8 第 3 项：动画只改外层裁切框的 frame，内层图保持原比例——
        // 外层 clipView 从等比显示矩形缩到正方形格子，内层图用
        // .scaleAspectFill 跟随裁切框（与真实格子同一口径，见
        // BearyProfilePhotoCell photoImageView），动画终点与真实格子
        // 显示同一块画面。旧写法是单个 .scaleToFill 临时图、frame 从
        // 等比矩形直变正方形，图中人脸全程被压扁／拉宽，临时图移除
        // 的那一帧才突然恢复正常。startRect 与目标矩形均为等比缩放
        // 后的矩形（dismissStartInfo 只含平移＋均匀缩放，无旋转），
        // aspectFill 在起点即等价于等比全图，途中只改裁切、不拉伸。
        let clipView = UIView()
        clipView.frame = startRect
        clipView.clipsToBounds = true
        // 灯箱内图无圆角，起点 0；动画中插值到源图圆角（普通 12、
        // 轮播／撑满 0），落地与真实源图同形。
        clipView.layer.cornerRadius = 0
        let tempImageView = UIImageView(image: start.image)
        if viewer.profilePages != nil { viewer.profileTransitionImage = tempImageView }
        tempImageView.frame = clipView.bounds
        tempImageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tempImageView.contentMode = .scaleAspectFill
        tempImageView.clipsToBounds = true
        clipView.addSubview(tempImageView)
        container.addSubview(clipView)
        let targetRect = container.convert(origin, from: nil)
        // 关场回原位走临界阻尼弹簧（阻尼 1.0，不超调）：此前阻尼 0.7 的回弹
        // 会短暂冲过目标矩形——临时图先比原处格子矮一截再弹回正常，真机报障
        // 即此（灯箱回页后照片先矮后正常）；临界阻尼单调趋近目标、无冲出，
        // 时长仍 0.26s（motion.normal），目标矩形不动，回 targetRect。
        // 规范 §6 仍写关场阻尼 0.7，本支改后须同步规范，见 PR 说明。
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: 1.0, initialSpringVelocity: 0, options: .curveEaseOut, animations: {
            fromView.alpha = 0
            clipView.frame = targetRect
            clipView.layer.cornerRadius = viewer.originCornerRadius
        }, completion: { _ in
            clipView.removeFromSuperview()
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        })
    }
}
