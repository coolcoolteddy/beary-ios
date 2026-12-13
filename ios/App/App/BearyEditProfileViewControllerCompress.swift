import UIKit

// O-2 拆分：图片压缩 dataURL（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

extension BearyEditProfileViewController {

    // MARK: - 图片压缩（头像 256px 口径）

    /// 方裁＋256px JPEG 压缩，返回字节（头像本地化后存本地持久
    /// 目录，不再拼 dataURL 上送）。大小上限沿用旧 dataURL 口径：
    /// base64 后 ≤200000 字符，即字节 ≤150000。
    func jpegDataForAvatar(image: UIImage) -> Data? {
        guard let cropped = BearyImagePrep.squareCropped(image) else { return nil }
        for quality in [CGFloat(0.85), CGFloat(0.7), CGFloat(0.5)] {
            if let full = BearyImagePrep.jpegData(cropped, maxSide: 256, quality: quality),
               full.data.count <= 150000 {
                return full.data
            }
        }
        return nil
    }
}
