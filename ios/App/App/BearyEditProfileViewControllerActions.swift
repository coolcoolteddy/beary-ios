import UIKit
import PhotosUI

// O-2 拆分：退出／键盘／头像／选图（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

extension BearyEditProfileViewController {

    /// 统一退出判断（保存三件套第 1 项）：关闭钮与边缘右滑共用的唯一退出口。
    /// - interactive=true（边缘手势）：返回 true 时手势继续驱动 dismiss，
    ///   本函数不直接调 onCancel；返回 false 时已拦截（已弹提示 / 确认，
    ///   确认放弃后走 onCancel）。判断发生在手势 .began（见 BearyEdgeDismiss
    ///   的 shouldAllowInteractiveDismiss），不是滑完再补确认。
    /// - interactive=false（关闭钮）：可退出时直接调 onCancel。
    /// 保存进行中：拦截，不弹放弃确认——请求已发出，放弃改动已无意义；
    /// 关闭钮保存中仍可点（不静默禁用），点按即弹“正在保存”提示。
    /// 已有弹层时不再叠弹（返回 false 拦截本次退出）。
    @discardableResult
    func requestExit(interactive: Bool) -> Bool {
        if isSaving {
            if presentedViewController == nil {
                presentSimpleAlert(message: NSLocalizedString("editprofile.saving_in_progress", comment: ""))
            }
            return false
        }
        guard hasUnsavedChanges else {
            if !interactive {
                onCancel?()
            }
            return true
        }
        if presentedViewController == nil {
            BearyConfirmSheet.show(from: self, title: NSLocalizedString("editprofile.discard_changes_title", comment: ""), message: nil, actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.discard.keep_editing", comment: ""), style: .cancel),
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.recover.discard", comment: ""), style: .destructive) { [weak self] in
                    self?.onCancel?()
                },
            ])
        }
        return false
    }

    @objc func closeButtonTapped() {
        // U1 + 三件套第 1 项：关闭钮走统一退出判断，不再自带一份检查。
        requestExit(interactive: false)
    }

    // U3：键盘顶起时调 inset（私信页口径：帧先转视图坐标，再算与滚动区
    // 底边——底锚安全区底——的实际遮挡；iPad 浮动键盘停在中部不贴底时
    // 不按全高垫，键盘高度／候选栏变化时 WillChangeFrame 跟随重算）。
    @objc func editKeyboardWillShow(_ notification: Notification) {
        applyEditKeyboardInset(notification)
    }

    @objc func editKeyboardWillChangeFrame(_ notification: Notification) {
        applyEditKeyboardInset(notification)
    }

    func applyEditKeyboardInset(_ notification: Notification) {
        guard let value = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let frameInView = view.convert(value.cgRectValue, from: nil)
        // 实际遮挡只算键盘与滚动区底边的交叠：浮动键盘底边未到滚动区底边
        // 时底部仍可见，不垫（旧算法只看键盘顶边到屏底的距离，浮动键盘
        // 停在中部也会算出几百 pt 的 inset）。
        // 2026-12-14 键盘批统一口径：inset = 遮挡 + 12（KeyboardInset 内算，
        // 滚动区底锚安全区即键盘高 − 安全区底 + 12）；浮动键盘不垫。
        let inset = KeyboardInset.bottom(forKeyboardFrame: frameInView, scrollView: scrollView, in: view)
        setEditKeyboardInset(inset, notification: notification, keyboardFrameInView: frameInView)
    }

    // inset／滚到输入框都跟键盘通知的时长和曲线走。
    func setEditKeyboardInset(_ inset: CGFloat, notification: Notification, keyboardFrameInView: CGRect?) {
        // 减动效：不做键盘跟随动画（时长归零直达终位，inset 仍正确）。
        let duration = UIAccessibility.isReduceMotionEnabled ? 0 : ((notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? BearyMotion.normal)
        let curveValue = (notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? UIView.AnimationCurve.easeInOut.rawValue
        let options = UIView.AnimationOptions(rawValue: UInt(curveValue << 16))
        // 当前输入框滚到距键盘顶 ≥24（统一口径，原只留 8）。
        var fieldRect: CGRect?
        if keyboardFrameInView != nil {
            for field in [nameField, signatureField] where field.isFirstResponder {
                fieldRect = field.convert(field.bounds, to: view)
                break
            }
        }
        UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState], animations: {
            self.scrollView.contentInset.bottom = inset
            self.scrollView.verticalScrollIndicatorInsets.bottom = inset
            if let fieldRect = fieldRect, let keyboardFrame = keyboardFrameInView {
                KeyboardInset.scrollRectAboveKeyboard(fieldRect, keyboardFrame: keyboardFrame, scrollView: self.scrollView)
            }
        })
    }

    @objc func editKeyboardWillHide(_ notification: Notification) {
        setEditKeyboardInset(0, notification: notification, keyboardFrameInView: nil)
    }

    @objc func avatarButtonTapped() {
        // 冻结期纵深防御：按钮已禁用，万一经其他路径触发仍直接拦住。
        guard !isSaving else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("editprofile.change_avatar_accessibility", comment: ""), message: nil, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.video.choose", comment: ""), style: .default) { [weak self] in
                self?.presentImagePicker()
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("editprofile.default_avatar", comment: ""), style: .default) { [weak self] in
                self?.presentWinkfoldAvatarPicker()
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    /// 2026-10-29 第 13 项：老式 UIImagePickerController 进程内加载图库才出界面，
    /// 是“点头像等一会才弹出”的根源（点按与 present 之间并无权限/网络异步，
    /// 慢在 picker 自身的图库加载）。改走 PHPickerViewController（编辑器与反馈页
    /// 同款）：系统外进程、点按即 present、无权限门；图片加载放选后做。
    /// 选后仍走现有 presentCropEditor（头像 1:1）与上传链路。
    func presentImagePicker() {
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        view.endEditing(true)
        present(picker, animated: BearyMotion.animated(true), completion: nil)
    }
}

extension BearyEditProfileViewController {
    func presentWinkfoldAvatarPicker() {
        guard !isSaving, presentedViewController == nil else { return }
        let picker = BearyWinkfoldAvatarPickerViewController()
        picker.onPick = { [weak self] image, data in
            guard let self = self, !self.isSaving else { return }
            self.pendingAvatarData = data
            self.avatarChanged = true
            self.applyAvatarFrame(isDefaultAvatar: true)
            self.avatarImageView.image = image
            self.setAnimatedAvatar(slug: BearyWinkfoldAvatars.doodlesSlug(forData: data))
        }
        let nav = UINavigationController(rootViewController: picker)
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: BearyMotion.animated(true))
    }
}
