import UIKit
import ImageIO
import UniformTypeIdentifiers

struct BearyCameraPayload {
    let data: Data
    let preview: UIImage

    private static func sensitive(_ value: Any) -> Bool {
        if let array = value as? [Any] { return array.contains(where: sensitive) }
        guard let fields = value as? [String: Any] else { return false }
        return fields.contains { key, child in
            ["gps", "location", "latitude", "longitude"].contains { key.lowercased().contains($0) }
                || sensitive(child)
        }
    }

    static func prepare(_ raw: Data) -> Self? {
        guard let input = CGImageSourceCreateWithData(raw as CFData, nil),
              let type = CGImageSourceGetType(input),
              [UTType.heic.identifier, UTType.jpeg.identifier].contains(type as String),
              let before = CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any],
              let data = BearyHDRGainMap.stripGPS(raw),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let actual = CGImageSourceGetType(source), (actual as String) == (type as String),
              let after = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              !sensitive(after),
              BearyHDRGainMap.hasGainMap(raw) == BearyHDRGainMap.hasGainMap(data) else { return nil }
        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
           let xml = CGImageMetadataCreateXMPData(metadata, nil) {
            guard let text = String(data: xml as Data, encoding: .utf8),
                  !["gpslatitude", "gpslongitude", "location", "gpsaltitude"].contains(where: {
                      text.localizedCaseInsensitiveContains($0)
                  }) else { return nil }
        }
        for key in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDepth,
                    kCGImagePropertyOrientation, kCGImagePropertyProfileName, kCGImagePropertyColorModel] {
            if let value = before[key] as? NSObject, !value.isEqual(after[key]) { return nil }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return Self(data: data, preview: UIImage(cgImage: image))
    }
}

struct BearyDropIntent {
    let start: CGPoint
    private(set) var vertical = false
    private(set) var armed = false

    mutating func update(_ point: CGPoint, in target: CGRect) {
        vertical = vertical || point.y - start.y > 24
        armed = vertical && target.contains(point) && point.y - start.y > 24
    }

    func canRemove(at point: CGPoint, in target: CGRect) -> Bool {
        armed && target.contains(point) && point.y - start.y > 24
    }
}

// A suspended review has no displayable or insertable pixels. Only the
// owning camera can resume it after rechecking the foreground and scope.
struct BearyCameraReview {
    private(set) var photo: BearyCameraPayload?
    private(set) var suspended = false
    var visible: BearyCameraPayload? { suspended ? nil : photo }

    mutating func receive(_ value: BearyCameraPayload) { photo = value }

    mutating func suspend(valid: Bool) -> Bool {
        guard valid, photo != nil else { self = Self(); return false }
        suspended = true
        return true
    }

    mutating func resume(authorized: Bool) -> Bool {
        guard authorized, photo != nil else { self = Self(); return false }
        suspended = false
        return true
    }
}
