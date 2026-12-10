import UIKit

// O-2 拆分：系统 sheet 关闭守卫（自 BearyDraftBoxViewController.swift 纯搬移，零行为变化）

// MARK: - 系统 sheet 关闭守卫（下滑／点遮罩）

/// 旧容器下把手下滑与遮罩点按走 closeBox → exitWithUndoGuard；系统 sheet 的
/// 下滑／点遮罩改由 presentationController delegate 守门（delegate 在
/// viewDidAppear 里挂上，见上）。有待撤销笔时先弹确认并拦下（return false），
/// 确认才放行（undoExitConfirmed 置位后第二次 shouldDismiss 不再拦截）；
/// 取消则箱子原样留着，撤销队列不动。确认框已在 shouldDismiss 里弹出，
/// didAttemptToDismiss 不再重复弹。文案与新建／点开路的确认框共用同一组 catalog key。
extension BearyDraftBoxViewController: UIAdaptivePresentationControllerDelegate {

    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        if !pendingUndos.isEmpty && !undoExitConfirmed {
            presentUndoExitConfirm()
            return false
        }
        return true
    }

    private func presentUndoExitConfirm() {
        // 确认框已在途时不再叠弹（用户连点遮罩／重复下滑时，第二次
        // shouldDismiss 仍回 false，箱子不动，等用户在确认框里决定）。
        if presentedViewController != nil { return }
        // 确认钮与说明走 catalog（与 exitWithUndoGuard 共用同一组 key，
        // 中文原文即旧硬编码文案原样，英文为本批草稿译法、非 Li 定版）。
        BearyConfirmSheet.show(from: self, title: "", message: NSLocalizedString("draftbox.undo_exit_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("draftbox.undo_exit_confirm", comment: ""), style: .destructive) { [weak self] in
                self?.undoExitConfirmed = true
                self?.dismissWithExitAnimation(completion: nil)
            },
        ])
    }
}
