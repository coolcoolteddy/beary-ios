import ImageIO
import UIKit

/// A 44 pt square uses aspect fill. The short side, not necessarily the width,
/// must span the slot. Only the search row asks the loader for this variant.
struct BearySearchThumbnail: Equatable {
    static let points: CGFloat = 44
    let owner: BearySearchPresentationIntent.Owner
    private(set) var pixels: Int

    init(owner: BearySearchPresentationIntent.Owner, displayScale: CGFloat) {
        self.owner = owner
        let scale = displayScale.isFinite && displayScale > 0 ? min(displayScale, 3) : 3
        pixels = max(1, Int(ceil(Self.points * scale)))
    }

    var preview: Self {
        var copy = self
        copy.pixels = min(32, pixels)
        return copy
    }

    /// Keep the loader's eviction prefix. Sharing a verified hash between
    /// rows is fine; sharing their permission to present it is not.
    func memoryKey(base: NSString) -> NSString {
        let account = owner.accountId.map(String.init) ?? "none"
        return "\(base)|search-fill:\(pixels):\(account):\(owner.sessionGeneration):\(owner.authEpoch)" as NSString
    }

    /// Called on the existing two-slot decode queue. Do not fall through to
    /// the full decoder on bad metadata or thumbnail failure.
    func decode(data: Data) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return nil }

        // Swapping the axes for EXIF 5...8 leaves this ratio unchanged.
        let long = max(width, height)
        let short = min(width, height)
        let edge = min(long, Int(min(4096, ceil(Double(pixels) * Double(long) / Double(short)))))
        if BearyRAWImage.isDNG(data) {
            let rawWidth = max(1, Int(ceil(Double(edge) * Double(width) / Double(long))))
            if let raw = BearyRAWImage.decodedImage(data: data, downsampleToWidth: rawWidth),
               let cg = raw.cgImage, max(cg.width, cg.height) <= edge + 1 { return raw }
        }
        if BearyHDRGainMap.hasGainMap(data) {
            // UIKit keeps the auxiliary gain map. Never return the full-size
            // UIImage as a fallback if preparing the preview fails.
            let side = CGFloat(edge)
            guard let image = UIImage(data: data),
                  let preview = image.preparingThumbnail(of: CGSize(width: side, height: side)),
                  let cg = preview.cgImage, max(cg.width, cg.height) <= edge else { return nil }
            return preview
        }
        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary),
              max(image.width, image.height) <= edge else { return nil }
        return UIImage(cgImage: image)
    }

    /// Each subscription owns its own lifetime, even for an equal URL on
    /// another row or a new generation of the same row.
    @MainActor final class Binding {
        let variant: BearySearchThumbnail
        let entryId: String
        let key: String
        private var authorized: (() -> Bool)?

        init(variant: BearySearchThumbnail, entryId: String, key: String, authorized: @escaping () -> Bool) {
            self.variant = variant
            self.entryId = entryId
            self.key = key
            self.authorized = authorized
        }

        var isCurrent: Bool {
            guard authorized?() == true else {
                invalidate()
                return false
            }
            return true
        }

        func matches(variant: BearySearchThumbnail, entryId: String, key: String) -> Bool {
            self.variant == variant && self.entryId == entryId && self.key == key && isCurrent
        }

        func invalidate() { authorized = nil }
    }
}
