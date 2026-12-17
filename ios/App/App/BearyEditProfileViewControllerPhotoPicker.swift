import UIKit
import PhotosUI

// O-2 拆分：图片选择（PHPicker 代理＋裁剪）（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

// MARK: - 图片选择

extension BearyEditProfileViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        // 取消（空结果）不弹任何提示。
        guard let result = results.first else {
            picker.dismiss(animated: BearyMotion.animated(true))
            return
        }
        let provider = result.itemProvider
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            picker.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                self?.presentSimpleAlert(message: NSLocalizedString("editprofile.image_read_failed", comment: ""))
            }
            return
        }
        // 审计第 3 项：相册退场与图片读取并行进行，两者都完成才呈现裁剪页。
        // 旧代码 dismiss 无 completion、随后立即异步读图：快图先于退场结束
        // 到达时，退场中的相册仍算 presentedViewController，裁剪页被
        // presentCropEditor 的检查静默丢弃且无重试、无提示。本处用完成
        // 回调协调，不加固定延迟；裁剪页自身的 presented 检查仍保留，
        // 只不再因“正在退场的相册”误杀。
        var dismissFinished = false
        var loadFinished = false
        var loadedImage: UIImage?
        let deliver: () -> Void = { [weak self] in
            guard dismissFinished, loadFinished else { return }
            guard let strongSelf = self else { return }
            guard let image = loadedImage else {
                strongSelf.presentSimpleAlert(message: NSLocalizedString("editprofile.image_read_failed", comment: ""))
                return
            }
            // 清单第 3 项（编辑资料部分）：选图后先过通用裁剪页，
            // 不再像以前那样直接用原图走压缩。裁剪确认才走原有换图/保存流程
            // （dataURL 压缩 + pending 标记 + 预览替换，保存仍走 PUT
            // /api/account/profile）；裁剪取消不回调、不碰任何待保存状态。
            // 裁剪走 Mantis（3.1.1，见下方 presentCropEditor）：头像 1:1。
            strongSelf.presentCropEditor(image: image)
        }
        picker.dismiss(animated: BearyMotion.animated(true)) {
            dismissFinished = true
            deliver()
        }
        provider.loadObject(ofClass: UIImage.self) { object, _ in
            DispatchQueue.main.async {
                loadFinished = true
                loadedImage = object as? UIImage
                deliver()
            }
        }
    }

    /// 选图 → 裁剪：头像方形窗（1:1）。
    /// 取消：裁剪页自己 dismiss，不回调，本页状态全程不动。
    private func presentCropEditor(image: UIImage) {
        // 冻结期不接选图：选图加载是异步的，保存点按与图片到达之间有窗口；
        // 保存中到达的图片直接丢弃（不改待存标记、不换预览），存完可重选。
        guard !isSaving else { return }
        if presentedViewController != nil { return }
        let aspectRatio: CGFloat = 1
        // Mantis 裁剪（3.1.1）：固定比例、确认先退场再回调（#952 同款口径），
        // 回调体未动。
        let cropVC = BearyMantisCrop.makeCropViewController(image: image, aspectRatio: aspectRatio)
        let handler = BearyMantisCropHandler(onCrop: { [weak self] cropped in
            guard let strongSelf = self else { return }
            // 冻结期不接受裁剪确认：裁剪页确认时自己 dismiss，本页只须
            // 忽略回调，待存标记与预览都不动（与 presentCropEditor 的丢弃同口径）。
            guard !strongSelf.isSaving else { return }
            // 第八轮审计 06：压缩放后台，主线程只更新按钮与最终预览。
            // jpegDataForAvatar 在主线程连续做缩放、JPEG 编码，
            // 确认点按后界面会卡一下。
            // 压缩本身只碰像素数据（normalize/resize 各自新建
            // UIGraphicsImageRenderer，裁剪页的 cropWithGeometry 已是同款后台
            // 口径），可以离主线程；待存标记与预览仍在主线程落结果。
            strongSelf.imageCompressGeneration += 1
            let generation = strongSelf.imageCompressGeneration
            strongSelf.isCompressingImage = true
            strongSelf.updateSaveButtonState()
            strongSelf.imageCompressQueue.async { [weak strongSelf] in
                guard let strongSelf = strongSelf else { return }
                let jpegData = strongSelf.jpegDataForAvatar(image: cropped)
                DispatchQueue.main.async { [weak strongSelf] in
                    guard let strongSelf = strongSelf else { return }
                    // 只让最后一次确认的压缩结果落地；已过期的压缩直接丢弃，
                    // isCompressingImage 由在途的最新一次压缩复位。
                    guard generation == strongSelf.imageCompressGeneration else { return }
                    strongSelf.isCompressingImage = false
                    strongSelf.updateSaveButtonState()
                    // 保存冻结期：压缩完成时已在保存中，按冻结口径丢弃
                    // （与 presentCropEditor 的丢弃同口径），不改待存标记、不换预览。
                    guard !strongSelf.isSaving else { return }
                    guard let jpegData = jpegData else {
                        strongSelf.presentSimpleAlert(message: NSLocalizedString("editprofile.avatar_too_large", comment: ""))
                        return
                    }
                    strongSelf.pendingAvatarData = jpegData
                    strongSelf.avatarChanged = true
                    strongSelf.applyAvatarFrame(isDefaultAvatar: false)
                    strongSelf.setAnimatedAvatar(slug: nil)
                    strongSelf.avatarImageView.image = cropped
                }
            }
        }, onFinished: { [weak self] in
            self?.mantisCropHandler = nil
        })
        mantisCropHandler = handler
        cropVC.delegate = handler
        present(cropVC, animated: BearyMotion.animated(true))
    }
}
