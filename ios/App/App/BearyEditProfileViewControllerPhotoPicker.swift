import UIKit
import PhotosUI

// O-2 拆分：图片选择（PHPicker 代理＋裁剪）（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

// MARK: - 图片选择

extension BearyEditProfileViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        // 取消（空结果）不弹任何提示；同时清掉本次目标，避免旧目标残留到
        // 之后到达的慢读图片上。已捕获目标的在途读取不受影响（目标已随
        // 各自闭包传递，不再读 pendingPickTarget）。
        guard let result = results.first else {
            pendingPickTarget = nil
            picker.dismiss(animated: BearyMotion.animated(true))
            return
        }
        // 审计第 4 项：打开相册时固定的目标在此同步取走并立即清掉，
        // 之后只随闭包传递；头像慢读期间再点开/取消封面选图，也改不动
        // 这次读取与裁剪的目标。
        guard let target = pendingPickTarget else {
            picker.dismiss(animated: BearyMotion.animated(true))
            return
        }
        pendingPickTarget = nil
        let provider = result.itemProvider
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            picker.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                self?.presentSimpleAlert(message: "图片读取失败")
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
                strongSelf.presentSimpleAlert(message: "图片读取失败")
                return
            }
            // 清单第 3 项（编辑资料部分）：选图后先过通用裁剪页，
            // 不再像以前那样直接用原图走压缩。裁剪确认才走原有换图/保存流程
            // （dataURL 压缩 + pending 标记 + 预览替换，保存仍走 PUT
            // /api/account/profile）；裁剪取消不回调、不碰任何待保存状态。
            // 裁剪走 Mantis（3.1.1，见下方 presentCropEditor）：
            // 头像 1:1、封面按本页预览比例，见下方 presentCropEditor。
            strongSelf.presentCropEditor(image: image, target: target)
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

    /// 选图 → 裁剪：头像方形窗（1:1），封面按本页封面预览比例
    /// （coverImageView 宽 / 160 高；布局未出时按内容列宽推算）。
    /// 取消：裁剪页自己 dismiss，不回调，本页状态全程不动。
    /// target 由 didFinishPicking 捕获后传入：裁剪比例与确认接收均用
    /// 这个传入值，不在到达/确认时刻重读可变状态。
    private func presentCropEditor(image: UIImage, target: PickTarget) {
        // 冻结期不接选图：选图加载是异步的，保存点按与图片到达之间有窗口；
        // 保存中到达的图片直接丢弃（不改待存标记、不换预览），存完可重选。
        guard !isSaving else { return }
        if presentedViewController != nil { return }
        let aspectRatio: CGFloat
        if target == .avatar {
            aspectRatio = 1
        } else {
            // F14：封面预览高已改 180，裁剪窗比例同步。
            let previewWidth = coverImageView.bounds.width
            if previewWidth > 0 {
                aspectRatio = previewWidth / BearyProfileCover.height
            } else {
                let columnWidth = min(max(view.bounds.width - 40, 0), 600)
                aspectRatio = columnWidth > 0 ? columnWidth / BearyProfileCover.height : 2
            }
        }
        // Mantis 裁剪（3.1.1）：固定比例、确认先退场再回调（#952 同款口径），
        // 回调体未动。
        let cropVC = BearyMantisCrop.makeCropViewController(image: image, aspectRatio: aspectRatio)
        let handler = BearyMantisCropHandler(onCrop: { [weak self] cropped in
            guard let strongSelf = self else { return }
            // 冻结期不接受裁剪确认：裁剪页确认时自己 dismiss，本页只须
            // 忽略回调，待存标记与预览都不动（与 presentCropEditor 的丢弃同口径）。
            guard !strongSelf.isSaving else { return }
            // 第八轮审计 06：压缩放后台，主线程只更新按钮与最终预览。
            // dataURLForAvatar/dataURLForCover 在主线程连续做缩放、JPEG 编码、
            // Base64（封面最坏三档全尺寸重绘＋编码），确认点按后界面会卡一下。
            // 压缩本身只碰像素数据（normalize/resize 各自新建
            // UIGraphicsImageRenderer，裁剪页的 cropWithGeometry 已是同款后台
            // 口径），可以离主线程；待存标记与预览仍在主线程落结果。
            strongSelf.imageCompressGeneration += 1
            let generation = strongSelf.imageCompressGeneration
            strongSelf.isCompressingImage = true
            strongSelf.updateSaveButtonState()
            strongSelf.imageCompressQueue.async { [weak strongSelf] in
                guard let strongSelf = strongSelf else { return }
                let dataURL = target == .avatar
                    ? strongSelf.dataURLForAvatar(image: cropped)
                    : strongSelf.dataURLForCover(image: cropped)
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
                    if target == .avatar {
                        guard let dataURL = dataURL else {
                            strongSelf.presentSimpleAlert(message: "头像太大了，换一张小一点的吧")
                            return
                        }
                        strongSelf.pendingAvatarDataURL = dataURL
                        strongSelf.avatarChanged = true
                        strongSelf.avatarImageView.image = cropped
                    } else {
                        guard let dataURL = dataURL else {
                            strongSelf.presentSimpleAlert(message: "这张图太大了，换一张小一点的吧")
                            return
                        }
                        strongSelf.pendingCoverDataURL = dataURL
                        strongSelf.coverChanged = true
                        strongSelf.coverRemoved = false
                        strongSelf.coverImageView.image = cropped
                        // 换自定义封面即清景深主题存量（个人页同款口径：生效封面
                        // 只认其一；不清则保存后个人页按存量重贴主题、新封面一直
                        // 被盖住）。与选主题即时写存量同款：取消也不恢复。
                        UserDefaults.standard.set(BearyProfileViewController.FestivalTheme.none.rawValue, forKey: strongSelf.festivalThemeDefaultsKey)
                        strongSelf.applyCoverBanner()
                    }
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
