import UIKit

// O-2 拆分：键盘弹出／收起＋底部内边距（自 BearySearchViewController.swift 纯搬移，零行为变化）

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
        applyKeyboardBottomInset()
    }

    /// 键盘帧统一换算（WillShow / WillChangeFrame 共用）：
    /// 底栏占位与安全区由 chromeBottomInset 一次算清，键盘只补安全区之上的
    /// 遮挡部分（帧底边贴视图底边才计，浮动键盘不贴底计 0），安全区不重复计。
    func updateKeyboardBottomInset(from notification: Notification) {
        guard let frameValue = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        // 聊天/登录同款：先转窗口坐标再算实际遮挡；贴底键盘按遮挡垫底，
        // 浮动键盘（底边未贴视图底边）不垫空白——搜索框在顶部本就不会被盖住。
        let frameInView = view.convert(frameValue.cgRectValue, from: nil)
        if frameInView.maxY >= view.bounds.height - 1 {
            keyboardBottomInset = max(0, view.bounds.height - frameInView.minY - view.safeAreaInsets.bottom)
        } else {
            keyboardBottomInset = 0
        }
        applyKeyboardBottomInset()
    }

    func applyKeyboardBottomInset() {
        let chrome = BearyChrome.chromeBottomInset(includesFab: false, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom)
        scrollView.contentInset.bottom = chrome + keyboardBottomInset
        scrollView.scrollIndicatorInsets.bottom = chrome + keyboardBottomInset
    }
}
