import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// HDR（增益图）原图链路的小帮手。
///
/// 只依赖 Foundation／ImageIO／CoreGraphics／UIKit，不依赖任何 App 内类型，
/// 单元测试 target 可直接把它编进来，不拉整个 App（见 BearyHDRGainMapTests）。
///
/// 背景（Li 2026-11-30 定：HDR 只给原图，压缩图不做）：
/// iPhone 拍的 HDR 照片 = SDR 底图 ＋ 一张增益图（辅助数据
/// kCGImageAuxiliaryDataTypeHDRGainMap）。链路里有两处会静默丢掉它：
/// ① 剥 GPS 用的 CGImageDestinationAddImageFromSource 默认不带增益图
///    （kCGImageDestinationPreserveGainMap 默认 false），且它会把源图元数据
///    原样合并进来、只删 key 删不掉 GPS（测试实证：剥完 GPS 字典原样还在）——
///    所以剥 GPS 改走先解码再 AddImage，增益图显式加回去；
/// ② 图片加载用的 ImageIO 缩略图是纯 CGImage，带不上增益图，屏上永远 SDR。
/// 压缩路（BearyImagePrep.jpegData，1600px JPEG）本来就丢增益图，不动它。
enum BearyHDRGainMap {

    /// 该份图片数据是否带 HDR 增益图。只读容器头，不解码像素。
    static func hasGainMap(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil
    }

    /// 剥 GPS 并保留增益图（原图上传路专用，BearyImagePrep.strippedGPSData 的实现）。
    /// 做法：先解码再 AddImage，只删 GPS 字典、其余元数据原样保留；
    /// 再把增益图辅助数据从源里拷出来、显式加回去
    /// （CGImageDestinationAddAuxiliaryDataInfo）。
    /// 无 GPS 时原样返回；剥失败返 nil——调用方回落压缩，绝不发带定位的原图。
    static func stripGPS(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        guard let type = CGImageSourceGetType(source) else { return nil }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        guard properties[kCGImagePropertyGPSDictionary] != nil else { return data }
        var mutableProperties = properties
        mutableProperties.removeValue(forKey: kCGImagePropertyGPSDictionary)
        // 注意：AddImageFromSource 会把源图的元数据（含 GPS）原样合并进来，
        // 只从 properties 里删 key 删不掉 GPS——测试实证：剥完 GPS 字典原样还在
        // （Latitude/Longitude/Refs 全在）。所以这里必须先解码再 AddImage：
        // 解出的 CGImage 不带任何元数据，传入的 cleaned properties 就是最终的
        // 全部元数据。代价是像素重编码（仅走有 GPS 的图；无 GPS 仍原样返回），
        // 质量取 1.0 尽量保真；增益图按原样显式加回去。
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let gainMap = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap)
        let output = NSMutableData()
        let destOptions: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 1.0]
        guard let destination = CGImageDestinationCreateWithData(output, type, 1, destOptions as CFDictionary) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, mutableProperties as CFDictionary)
        if let gainMap = gainMap {
            CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, gainMap)
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// 带增益图的解码（图片加载路专用，BearyImageLoader.decodedImage 的 HDR 分支）。
    /// UIImage(data:) + preparingThumbnail(of:) 是 WWDC 2023 给的 HDR 缩略图正路：
    /// preparingThumbnail 会保留增益图，ImageIO 缩略图不会。
    /// downsampleToWidth 非 nil 时该值是目标像素宽（不是最长边）：目标框
    /// 按原图宽高比算高，竖图高度不被压到槽宽（2026-12-21 原图发糊同修，
    /// 与 SDR 路同口径，长图高封顶 4096）；为 nil 时按原图最长边即时
    /// 解码，不回主线程懒解（与旧路 H2 同口径）。
    /// 无增益图或解码失败返 nil，调用方走旧缩略图路，SDR 行为一字不动。
    /// 注意：.high 是 UIImageView 的属性（iOS 17+），不在 UIImage 上——
    /// 调用方（bearySetImage／bearySetImageWithBlurUp／灯箱）在 view 上开 .high，
    /// 这里只负责把带增益图的图交给它。
    static func decodedImage(data: Data, downsampleToWidth: CGFloat?) -> UIImage? {
        guard hasGainMap(data) else { return nil }
        guard let image = UIImage(data: data) else { return nil }
        let target: CGSize
        if let width = downsampleToWidth {
            let aspect = image.size.width > 0 ? image.size.height / image.size.width : 1
            target = CGSize(width: width, height: min(4096, max(1, ceil(width * aspect))))
        } else {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let pw = props[kCGImagePropertyPixelWidth] as? Int,
                  let ph = props[kCGImagePropertyPixelHeight] as? Int,
                  max(pw, ph) > 0 else { return image }
            let edge = CGFloat(max(pw, ph))
            target = CGSize(width: edge, height: edge)
        }
        if let thumb = image.preparingThumbnail(of: target) {
            return thumb
        }
        return image
    }
}
