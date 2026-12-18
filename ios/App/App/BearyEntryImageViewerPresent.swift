import UIKit
import Photos

// O-2 拆分：灯箱打开共享入口（自 BearyEntryImageViewerViewController.swift 纯搬移，零行为变化）

// MARK: - 灯箱打开共享入口（第十一批第 1 项：详情／时间线／照片墙／列表／头像／封面／照片页共用）

extension UIViewController {

    /// 灯箱打开共享入口：空入参守卫＋已弹出守卫＋构造（无节流：关掉立刻再点不吞，已弹出守卫已防重复 present）＋.fullScreen＋BearyMotion.animated(true)。
    /// 各站变体经 configure 闭包（present 前执行）补：focusReturnElement、dismissOriginProvider、
    /// hasMorePages／onRequestMorePages、dismissOriginKeyProvider、onViewEntryAtKey／onViewEntryAtIndex、presentedViewer。
    func presentImageViewer(
        imageKeys: [String] = [],
        liveVideos: [String: String]? = nil,
        startIndex: Int,
        entryIds: [String?]? = nil,
        localImages: [UIImage] = [],
        thumbnail: UIImage? = nil,
        originFrame: CGRect? = nil,
        originCornerRadius: CGFloat = BearyCorners.single,
        configure: ((BearyEntryImageViewerViewController) -> Void)? = nil
    ) {
        guard !imageKeys.isEmpty || !localImages.isEmpty else { return }
        guard presentedViewController == nil else { return }
        let viewer: BearyEntryImageViewerViewController
        if !localImages.isEmpty {
            viewer = BearyEntryImageViewerViewController(imageKeys: imageKeys, localImages: localImages, startIndex: startIndex)
        } else {
            viewer = BearyEntryImageViewerViewController(imageKeys: imageKeys, liveVideos: liveVideos, startIndex: startIndex, entryIds: entryIds)
        }
        viewer.initialThumbnail = thumbnail
        viewer.originFrameInWindow = originFrame
        viewer.originCornerRadius = originCornerRadius
        viewer.modalPresentationStyle = .fullScreen
        configure?(viewer)
        present(viewer, animated: BearyMotion.animated(true), completion: nil)
    }
}
