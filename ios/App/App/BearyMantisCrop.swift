import UIKit
import Mantis

// MARK: - Mantis 裁剪接入（Mantis-spm 3.1.1，iOS 15+）
//
// 两处调用方（编辑资料头像/封面、编辑器选图）共用。裁剪行为口径：
// - 固定比例：头像 1:1、封面按本页预览比例，比例切换钮不出现
//   （presetFixedRatioType = .alwaysUsingOnePresetFixedRatio）。
// - 自由比例：写日记页／编辑日记用（makeFreeCropViewController）：初始不定
//   比例，裁剪框可自由拖动；工具栏比例钮由库自带，点按弹出原图／1:1／
//   3:2／5:3／4:3／5:4／7:5／16:9，选一个即锁定该比例，再点比例钮回到
//   自由拖动（presetFixedRatioType = .canUseMultiplePresetFixedRatio()，
//   defaultRatio 默认为 0 即初始自由；ratioOptions 默认 .all）。
// - 旋转拨盘隐藏，只保留双指缩放＋拖动。
// - 确认先退场再回调（#952 同款口径）：回调里若弹提示（编辑资料图超限）
//   不会被仍呈现的裁剪页吞掉；取消不回调、不碰调用方状态。
// - 裁剪失败留在页内、toast 重试，不退场。
// - 大图走 Mantis 自带的大图模式（maxImagePixelCount）：超限图显示用降采样、
//   裁剪走 CIImage 管线、出图仍保留原分辨率；只是库内防护，不宣称修掉
//   正在诊断的裁剪页黑屏问题。
// 旧裁剪页 BearyImageCropViewController.swift 已于 2026-11-08 删除（Li 定，T3-C4），
// 不再有兜底；Mantis 是唯一裁剪实现。
// 版本口径：钉在 3.1.1（upToNextMajorVersion，不会滑到要求 iOS 17 的
// 未来 4.x）；3.1.1 的 Package.swift 声明 iOS 15，与本 App 部署目标
// 15.0 一致，无须抬部署目标、无须 iOS 版本分流。

enum BearyMantisCrop {

    /// 按固定比例建一个 Mantis 裁剪页（fullScreen）。
    static func makeCropViewController(image: UIImage, aspectRatio: CGFloat) -> Mantis.CropViewController {
        var config = Mantis.Config()
        config.presetFixedRatioType = .alwaysUsingOnePresetFixedRatio(ratio: Double(aspectRatio > 0 ? aspectRatio : 1))
        config.cropViewConfig.showAttachedRotationControlView = false
        config.cropViewConfig.maxImagePixelCount = 4096 * 4096
        let cropViewController = Mantis.cropViewController(image: image, config: config)
        cropViewController.modalPresentationStyle = .fullScreen
        return cropViewController
    }

    /// 按自由比例建一个 Mantis 裁剪页（fullScreen）：写日记页／编辑日记用，
    /// 新写与编辑走同一条入口（BearyComposerViewController.presentCropEditor），
    /// 一次改完。初始不定比例、裁剪框可自由拖动，比例钮由库自带；
    /// 头像／封面不动，仍走上面的固定比例。
    static func makeFreeCropViewController(image: UIImage) -> Mantis.CropViewController {
        var config = Mantis.Config()
        config.presetFixedRatioType = .canUseMultiplePresetFixedRatio()
        config.cropViewConfig.showAttachedRotationControlView = false
        config.cropViewConfig.maxImagePixelCount = 4096 * 4096
        let cropViewController = Mantis.cropViewController(image: image, config: config)
        cropViewController.modalPresentationStyle = .fullScreen
        return cropViewController
    }
}

/// Mantis 裁剪回调转接：delegate 是 weak，调用方须强持有本对象直到
/// 回调跑完（见两处 presentCropEditor 的 mantisCropHandler 属性），
/// 回调结束由 onFinished 清掉持有。
final class BearyMantisCropHandler: NSObject, CropViewControllerDelegate {

    private let onCrop: (UIImage) -> Void
    /// 详细回调（编辑器实况同裁用）：多带 CropInfo／Transformation，
    /// 调用方据 cropRegion（显示空间归一化坐标）把同一裁剪框套到
    /// 实况视频上；给了详细回调就不再走 onCrop。头像／封面不给，
    /// 行为与从前一字不变。
    private let onCropDetailed: ((UIImage, CropInfo, Transformation) -> Void)?
    private let onFinished: () -> Void

    init(onCrop: @escaping (UIImage) -> Void,
         onCropDetailed: ((UIImage, CropInfo, Transformation) -> Void)? = nil,
         onFinished: @escaping () -> Void) {
        self.onCrop = onCrop
        self.onCropDetailed = onCropDetailed
        self.onFinished = onFinished
    }

    func cropViewControllerDidCrop(_ cropViewController: Mantis.CropViewController, cropped: UIImage, transformation: Transformation, cropInfo: CropInfo) {
        cropViewController.dismiss(animated: !UIAccessibility.isReduceMotionEnabled) { [weak self] in
            guard let strongSelf = self else { return }
            if let onCropDetailed = strongSelf.onCropDetailed {
                onCropDetailed(cropped, cropInfo, transformation)
            } else {
                strongSelf.onCrop(cropped)
            }
            strongSelf.onFinished()
        }
    }

    func cropViewControllerDidCancel(_ cropViewController: Mantis.CropViewController, original: UIImage) {
        cropViewController.dismiss(animated: !UIAccessibility.isReduceMotionEnabled) { [weak self] in
            self?.onFinished()
        }
    }

    func cropViewControllerDidFailToCrop(_ cropViewController: Mantis.CropViewController, original: UIImage) {
        BearyToast.show(in: cropViewController.view, message: NSLocalizedString("composer.crop_failed_retry", comment: ""))
    }
}
