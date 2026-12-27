import UIKit
import Photos
import ObjectiveC

// O-2 拆分：开场原位缩放动画器（自 BearyEntryImageViewerViewController.swift 纯搬移，零行为变化）

/// 开场原位缩放动画器（Li 2026-11-18 定）：点开图片时从被点缩略图
/// 在 window 下的矩形放大到满屏 aspectFit 位，与关场
/// BearyImageViewerReturnAnimator 对称；无原处／无图／减动效时
/// 走 normal 0.26s 淡入兜底（旧 BearyImageViewerFadeAnimator 行为，本类取代它）。
///
/// 交接细节：真图在缩放全程藏起、只由 container 里的临时快照做主角，
/// toView（底色遮罩＋chrome）同步淡入，背景随缩放渐暗；结束时临时图
/// 与真图同框同图，撤掉临时图即无缝交接，不闪。圆角从源图圆角
/// （普通 12、轮播／撑满 0）插值到 0 跟随缩放，与源图对齐。
final class BearyImageViewerZoomAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private weak var viewer: BearyEntryImageViewerViewController?

    init(viewer: BearyEntryImageViewerViewController) {
        self.viewer = viewer
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        return BearyMotion.normal
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        let container = transitionContext.containerView
        guard let toView = transitionContext.view(forKey: .to) else {
            transitionContext.completeTransition(false)
            return
        }
        toView.frame = container.bounds
        container.addSubview(toView)
        toView.layoutIfNeeded()

        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        guard reduceMotion == false,
              toView.bounds.width > 0, toView.bounds.height > 0,
              let viewer = viewer,
              let zoom = viewer.presentZoomInfo() else {
            // 兜底：减动效、无图、无原处——走 normal 0.26s 淡入，与旧开场一致。
            toView.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: .curveEaseOut, animations: {
                toView.alpha = 1
            }, completion: { _ in
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            })
            return
        }

        // 主路径：真图藏起，临时快照从原处矩形放大到满屏 aspectFit 位；
        // toView 同步淡入；结束时临时图与真图同框同图，撤掉即无缝交接。
        let image = zoom.image
        let fit = min(toView.bounds.width / image.size.width, toView.bounds.height / image.size.height)
        let targetRect = CGRect(
            x: (toView.bounds.width - image.size.width * fit) / 2,
            y: (toView.bounds.height - image.size.height * fit) / 2,
            width: image.size.width * fit,
            height: image.size.height * fit
        )
        viewer.setDismissImageHidden(true)
        toView.alpha = 0
        let tempView = UIImageView(image: image)
        if viewer.profilePages != nil { viewer.profileTransitionImage = tempView }
        // aspectFill＋裁剪（与关场 ReturnAnimator 同款）：原处框是卡片
        // 缩略图的裁剪框，aspectFit 会在框内留边、底下原缩略图透出来
        // 成双影；fill 全程盖住原图，框插值到 aspectFit 目标框时
        // 裁剪自然收完，落地与真图同框。
        tempView.contentMode = .scaleAspectFill
        tempView.clipsToBounds = true
        tempView.layer.cornerRadius = zoom.cornerRadius
        tempView.frame = container.convert(zoom.origin, from: nil)
        container.addSubview(tempView)
        // 与关场同款临界阻尼弹簧（阻尼 1.0，不超调）：临时图单调趋近
        // 目标矩形，不会先冲过满屏位再弹回。
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: 1.0, initialSpringVelocity: 0, options: .curveEaseOut, animations: {
            toView.alpha = 1
            tempView.frame = container.convert(targetRect, from: toView)
            tempView.layer.cornerRadius = 0
        }, completion: { _ in
            viewer.setDismissImageHidden(false)
            tempView.removeFromSuperview()
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        })
    }
}
