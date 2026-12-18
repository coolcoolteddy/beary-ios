import UIKit

// O-2 拆分：淡入上移动画（自 SceneDelegate.swift 纯搬移，零行为变化）

// 94 包：淡入 + 上移模态过渡（他人主页/设置页/回收站/诊断页共用，
// 与草稿箱入场同款手感：0.26s easeOut 淡入上移；只做动画不改帧，
// 全屏页仍按 .fullScreen 布局）。减动效时瞬时完成。
final class BearyFadeRiseTransitioningDelegate: NSObject, UIViewControllerTransitioningDelegate {
    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        return BearyFadeRiseAnimator(isPresenting: true)
    }
    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        return BearyFadeRiseAnimator(isPresenting: false)
    }
}

private final class BearyFadeRiseAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let isPresenting: Bool
    init(isPresenting: Bool) {
        self.isPresenting = isPresenting
        super.init()
    }
    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        return UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal
    }
    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        let container = transitionContext.containerView
        if isPresenting {
            guard let toVC = transitionContext.viewController(forKey: .to),
                  let toView = transitionContext.view(forKey: .to) else {
                transitionContext.completeTransition(false)
                return
            }
            toView.frame = transitionContext.finalFrame(for: toVC)
            container.addSubview(toView)
            if UIAccessibility.isReduceMotionEnabled {
                // 117 终态偏离兜底：减动效路径此前直接完成、不复位；这里同样清掉残留位移。
                toView.transform = .identity
                toView.frame = transitionContext.finalFrame(for: toVC)
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
                return
            }
            toView.alpha = 0
            toView.transform = CGAffineTransform(translationX: 0, y: 16)
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: .curveEaseOut, animations: {
                toView.alpha = 1
                toView.transform = .identity
            }, completion: { _ in
                // 116 子页空白守卫配套：转场被打断时动画终值未必落位，
                // 残留位移/帧会让整页顶栏停在屏中部；完成时强制复位一次，
                // 动画已结束故无视觉跳变，取消时视图亦即将移除。
                toView.transform = .identity
                toView.frame = transitionContext.finalFrame(for: toVC)
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            })
        } else {
            guard let fromView = transitionContext.view(forKey: .from) else {
                transitionContext.completeTransition(false)
                return
            }
            // 退场先把 toView 插到 fromView 下方：全屏呈现后 toView 已
            // 不在层级里，不插则 fromView 淡出全程露出窗口底，退场
            // 完成系统才把 toView 放回来，闪一帧底色。
            if let toVC = transitionContext.viewController(forKey: .to),
               let toView = transitionContext.view(forKey: .to) {
                toView.transform = .identity
                toView.frame = transitionContext.finalFrame(for: toVC)
                toView.alpha = 1
                container.insertSubview(toView, belowSubview: fromView)
            }
            if UIAccessibility.isReduceMotionEnabled {
                fromView.removeFromSuperview()
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
                return
            }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: .curveEaseIn, animations: {
                fromView.alpha = 0
                fromView.transform = CGAffineTransform(translationX: 0, y: 16)
            }, completion: { _ in
                fromView.removeFromSuperview()
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            })
        }
    }
}
