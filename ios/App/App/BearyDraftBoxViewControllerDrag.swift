import UIKit

// O-2 拆分：卡片左滑拖动（自 BearyDraftBoxViewController.swift 纯搬移，零行为变化）

extension BearyDraftBoxViewController {

    /// 手势仲裁走 BearySwipeDrag 共享口径（与回收站同一份）。
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        BearySwipeDrag.shouldBegin(gestureRecognizer, scrollView: sheetScrollView, in: view)
    }

    @objc func draftCardDragged(_ sender: UIPanGestureRecognizer) {
        guard let card = sender.view as? UIButton,
              let draftValue = cardEntries.first(where: { $0.button === card })?.draftValue else { return }
        switch sender.state {
        case .began:
            if let previous = draftDraggingCard, previous !== card {
                previous.transform = .identity
            }
            draftDraggingCard = card
            // 入场错峰动画若还在跑（transform/alpha 在途），先停掉它：
            // 动画模型值本就是终值（alpha 1、transform identity），停动画
            // 不会闪回，手指接管后 transform 只由拖动写（回收站同款处理）。
            card.layer.removeAllAnimations()
        case .changed:
            let offset = BearySwipeDrag.clampedOffset(translationX: sender.translation(in: view).x)
            card.transform = CGAffineTransform(translationX: offset, y: 0)
        case .ended:
            draftDraggingCard = nil
            let offset = card.transform.tx
            if offset <= -BearySwipeDrag.threshold {
                // 拖过阈值执行删除：复用删除钮路径（删盘成功后删卡 + 6 秒撤销条），
                // 拖动 transform 不先复位——复位会让卡片先跳回原位再收起，
                // 直接交接给 deleteTapped，删盘成功后的收起动画里一并滑回原位，视觉上连续。
                guard let button = deleteEntries.button(forID: draftValue.draftId) else {
                    resetDraftDragCard(card)
                    return
                }
                deleteTapped(button)
            } else {
                // 未过阈值弹簧复位：松手速度归一化后传弹簧（松手速度 ÷ 回程
                // 距离），慢拖速度近 0 即约等于 0，快甩则带上真实松手速度。
                resetDraftDragCard(card, initialSpringVelocity: BearySwipeDrag.springVelocity(offset: offset, velocityX: sender.velocity(in: view).x))
            }
        case .cancelled, .failed:
            draftDraggingCard = nil
            resetDraftDragCard(card)
        default:
            break
        }
    }

    /// 拖动结束/取消后卡片归位走 BearySwipeDrag.reset 共享口径；
    /// completion 供拒删摇头接在归位后。
    func resetDraftDragCard(_ card: UIButton, initialSpringVelocity: CGFloat = 0, completion: (() -> Void)? = nil) {
        BearySwipeDrag.reset(card, initialSpringVelocity: initialSpringVelocity, completion: completion)
    }

}
