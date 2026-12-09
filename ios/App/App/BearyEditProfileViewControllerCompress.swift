import UIKit

// O-2 拆分：图片压缩 dataURL（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

extension BearyEditProfileViewController {

    // MARK: - 图片压缩（头像 256px 口径）

    func dataURLForAvatar(image: UIImage) -> String? {
        guard let cropped = BearyImagePrep.squareCropped(image) else { return nil }
        for quality in [CGFloat(0.85), CGFloat(0.7), CGFloat(0.5)] {
            if let full = BearyImagePrep.jpegData(cropped, maxSide: 256, quality: quality) {
                let dataURL = BearyImagePrep.dataURL(full.data)
                if dataURL.count <= 200000 {
                    return dataURL
                }
            }
        }
        return nil
    }
}
