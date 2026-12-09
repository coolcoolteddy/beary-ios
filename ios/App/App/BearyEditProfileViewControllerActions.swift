import UIKit
import PhotosUI

// O-2 拆分：退出／键盘／头像／链接／选图（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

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
        // 城市选择器打开时：先收起选择器，不触发退出判断（关闭钮被选择器盖住，
        // 边缘右滑到这里时同样先收选择器）。
        if cityPickerShowing {
            showCityPicker(false)
            return false
        }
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
            BearyConfirmSheet.show(from: self, title: "放弃未保存的改动？", message: nil, actions: [
                BearyConfirmSheet.Action(title: "继续编辑", style: .cancel),
                BearyConfirmSheet.Action(title: "放弃", style: .destructive) { [weak self] in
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
        let scrollBottom = scrollView.frame.maxY
        let reachesBottom = frameInView.maxY >= scrollBottom && frameInView.minY < scrollBottom
        let inset: CGFloat = reachesBottom ? max(0, scrollBottom - frameInView.minY) : 0
        setEditKeyboardInset(inset, notification: notification, keyboardFrameInView: frameInView)
    }

    // inset／滚到输入框都跟键盘通知的时长和曲线走。
    func setEditKeyboardInset(_ inset: CGFloat, notification: Notification, keyboardFrameInView: CGRect?) {
        let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        let curveValue = (notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? UIView.AnimationCurve.easeInOut.rawValue
        let options = UIView.AnimationOptions(rawValue: UInt(curveValue << 16))
        // 当前输入框被键盘盖住时滚到可见，不靠垫底空间。
        var fieldRect: CGRect?
        if let keyboardFrame = keyboardFrameInView {
            for field in [nameField, handleField, signatureField] where field.isFirstResponder {
                let fieldFrameInView = field.convert(field.bounds, to: view)
                if fieldFrameInView.intersects(keyboardFrame) {
                    fieldRect = scrollView.convert(fieldFrameInView, from: view).insetBy(dx: 0, dy: -8)
                }
                break
            }
        }
        UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState], animations: {
            self.scrollView.contentInset.bottom = inset
            self.scrollView.verticalScrollIndicatorInsets.bottom = inset
            if let fieldRect = fieldRect {
                self.scrollView.scrollRectToVisible(fieldRect, animated: false)
            }
        })
    }

    @objc func editKeyboardWillHide(_ notification: Notification) {
        setEditKeyboardInset(0, notification: notification, keyboardFrameInView: nil)
    }

    @objc func avatarButtonTapped() {
        // 冻结期纵深防御：按钮已禁用，万一经其他路径触发仍直接拦住。
        guard !isSaving else { return }
        presentImagePicker()
    }


    /// F12：主页链接复制（@handle 优先口径：有 handle 复制 @handle 链，无 handle
    /// 才回退 /u/id，两者皆无时请先登录；与个人主页分享口径一致）。
    @objc func copyLinkButtonTapped() {
        if !effectiveHandle.isEmpty {
            UIPasteboard.general.string = BearyRoute.userByHandle(effectiveHandle).webURL?.absoluteString
        } else if let id = fetchedUserId {
            UIPasteboard.general.string = BearyRoute.userById(id).webURL?.absoluteString
        } else if meFetchFailed {
            // 5-4：已登录但 /me 加载失败时不误报“请先登录”，给重试
            // （重新拉 /me 再刷新链接行，拿到 id/handle 即补复制）。
            // 原 alert 无标题，底 sheet 标题传空（只显说明＋按钮，不另起文案）。
            BearyConfirmSheet.show(from: self, title: "", message: "主页链接加载失败", actions: [
                BearyConfirmSheet.Action(title: "重试", style: .default) { [weak self] in
                    self?.refreshLinkRowFromMe(thenCopy: true)
                },
            ])
            return
        } else {
            presentSimpleAlert(message: BearyRepeatedCopy.loginRequired)
            return
        }
        BearyCopyFlash.flashCopied(on: copyLinkButton, originalTitle: NSLocalizedString("common.copy", comment: ""), announce: NSLocalizedString("editprofile.profile_link_copied", comment: ""))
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
        present(picker, animated: BearyMotion.animated(true), completion: nil)
    }
}
