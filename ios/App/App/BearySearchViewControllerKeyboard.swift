import UIKit

// O-2 拆分：键盘弹出／收起＋底部内边距（自 BearySearchViewController.swift 纯搬移，零行为变化）
// 2026-12-14 键盘批：inset 改统一口径——键盘起时取 max(底栏占位, 遮挡+12)，
// 不再底栏 80 与键盘遮挡叠加多垫；跟随系统时长/曲线动画（原无动画直改）。

extension BearySearchViewController {

    @objc func keyboardWillShow(_ notification: Notification) {
        updateKeyboardBottomInset(from: notification)
    }

    @objc func keyboardWillChangeFrame(_ notification: Notification) {
        // WillShow 只在键盘初次弹起发一次；切换输入法（候选栏高度变）、
        // iPad 浮动键盘拖动、键盘高度变化只走 WillChangeFrame。不补它，
        // 底部留白就停在旧高度，末行要么被新键盘盖住、要么浮动键盘移走
        // 后仍留一片空白。本方法与 WillShow 同口径逐次重算、不累加。
        updateKeyboardBottomInset(from: notification)
    }

    @objc func keyboardWillHide(_ notification: Notification) {
        keyboardBottomInset = 0
        applyKeyboardBottomInset(note: notification)
    }

    /// 键盘帧统一换算（WillShow / WillChangeFrame 共用）：贴底键盘的 inset
    /// 走 KeyboardInset 统一口径（滚动区底到键盘顶的遮挡 + 12），浮动键盘
    /// 计 0（搜索框在顶部本就不会被盖住）。
    func updateKeyboardBottomInset(from notification: Notification) {
        guard let frameValue = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let frameInView = view.convert(frameValue.cgRectValue, from: nil)
        keyboardBottomInset = KeyboardInset.bottom(forKeyboardFrame: frameInView, scrollView: scrollView, in: view)
        applyKeyboardBottomInset(note: notification)
    }

    func applyKeyboardBottomInset(note: Notification) {
        let chrome = BearyChrome.chromeBottomInset(includesFab: false, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom)
        // 键盘盖住底栏时底栏占位不再叠加：取两者较大者，末行距键盘顶 12。
        let bottom = max(chrome, keyboardBottomInset)
        KeyboardInset.animate(note: note) { [weak self] in
            self?.scrollView.contentInset.bottom = bottom
            self?.scrollView.scrollIndicatorInsets.bottom = bottom
        }
    }
}
