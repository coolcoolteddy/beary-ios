import UIKit

// O-2 拆分：图片压缩 dataURL（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

extension BearyEditProfileViewController {

    // MARK: - 图片压缩（网页 edUploadCover / 头像 256px 口径）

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

    func dataURLForCover(image: UIImage) -> String? {
        let tries: [(CGFloat, CGFloat)] = [(1280, 0.8), (1024, 0.72), (880, 0.62)]
        for (maxWidth, quality) in tries {
            if let full = BearyImagePrep.jpegData(image, maxSide: maxWidth, quality: quality) {
                let dataURL = BearyImagePrep.dataURL(full.data)
                if dataURL.count <= 400000 {
                    return dataURL
                }
            }
        }
        return nil
    }
}
