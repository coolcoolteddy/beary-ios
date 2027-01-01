// BearyRAWImage.swift
//
// ProRAW/DNG 支持（2026-12-11 Li 定做）：DNG 本质是 TIFF 系文件
// （magic 与 TIFF/CR2/NEF/ARW 共享），须以 IFD0 里的 DNGVersion tag
// （0xC612，BYTE×4）鉴别真 DNG。
//
// 三件套：
//   · isDNG：只读文件头（≤64KB），不解码像素、不整文件进内存；
//   · strippedGPSData / stripGPSInPlace：TIFF 层剥 GPS——指针条目、
//     GPS IFD 块、各条目指向的外部数据全部清零，文件其余字节一字不动
//     （先解码再重编码会丢 RAW，所以不走 BearyHDRGainMap.stripGPS）；
//   · decodedImage：Core Image CIRAWFilter 解 RAW 出 JPEG 预览，
//     详情/灯箱取 DNG 原图 key 时用（卡片走 _t 缩略图，不进这里）。
//
// 约定：DNG 校验只放 DNG，不放其他 RAW（TIFF/CR2/NEF/ARW 都拦）。
// 调用方须先判 mime == "image/dng" 再用本文件；返回 nil 时调用方
// 回落压缩（绝不发带定位的原图、绝不因解码失败而丢图）。

import CoreImage
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// DNG（ProRAW）小工具：鉴别、剥 GPS、解码预览。无状态，纯函数。
enum BearyRAWImage {

    /// 鉴别一段数据是不是 DNG：TIFF magic（小端 II*\0 或大端 MM\0*）
    /// ＋ IFD0 里有 DNGVersion tag（0xC612，BYTE，count 4）。
    /// 只读文件头：传整文件也只取前 64KB，不解码像素。
    /// 注意：IFD0 的像素尺寸可能是预览图的尺寸（主 RAW 在 SubIFD），
    /// 取尺寸一律走 CGImageSource（pixelSize(ofFile:)），不要手解析 TIFF。
    static func isDNG(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let littleEndian: Bool
        if data[0] == 0x49, data[1] == 0x49, data[2] == 0x2A, data[3] == 0x00 {
            littleEndian = true
        } else if data[0] == 0x4D, data[1] == 0x4D, data[2] == 0x00, data[3] == 0x2A {
            littleEndian = false
        } else {
            return false
        }
        let head = data.prefix(65536)
        let ifdOffset = readUInt32(head, offset: 4, littleEndian: littleEndian)
        guard ifdOffset > 0, Int(ifdOffset) + 2 <= head.count else { return false }
        let entryCount = Int(readUInt16(head, offset: Int(ifdOffset), littleEndian: littleEndian))
        guard entryCount > 0 else { return false }
        for i in 0..<entryCount {
            let entryOffset = Int(ifdOffset) + 2 + i * 12
            guard entryOffset + 12 <= head.count else { return false }
            let tag = readUInt16(head, offset: entryOffset, littleEndian: littleEndian)
            if tag != 0xC612 { continue }
            let type = readUInt16(head, offset: entryOffset + 2, littleEndian: littleEndian)
            let count = readUInt32(head, offset: entryOffset + 4, littleEndian: littleEndian)
            // DNGVersion：type 1（BYTE），count 4；内联值区即 4 字节版本。
            return type == 1 && count == 4
        }
        return false
    }

    /// 只读文件头（前 64KB）鉴别一个文件是不是 DNG，不整文件进内存。
    /// 文件不存在、读失败、不是 DNG 都返 false。
    static func isDNGFile(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 65536), !head.isEmpty else { return false }
        return isDNG(head)
    }

    /// TIFF 层剥 GPS（Python 规格 test_dng_gps_strip.py 的 Swift 移植，
    /// 已在真实 46MB Pentax DNG 上验证）：IFD0 里的 GPS 指针条目
    /// （0x8825）整 12 字节清零＋GPS IFD 块清零＋各条目指向的外部
    /// 数据清零；无 GPS 原样返回原数据；结构非法返 nil（调用方回落
    /// 压缩，绝不发带定位的原图）。
    ///
    /// 只改 GPS 相关的字节（实测 12 字节），其余一字不动、DNGVersion 仍在。
    static func strippedGPSData(_ data: Data) -> Data? {
        guard isDNG(data) else { return nil }
        var mutable = data
        // 闭包只改字节、不读 mutable 本身（Swift 独占访问规则：
        // withUnsafeMutableBytes 内再读 mutable 会报 overlapping access）；
        // 返回值：nil 结构非法；false 无 GPS（原样返回）；true 已剥 GPS。
        let stripped: Bool? = mutable.withUnsafeMutableBytes { rawBuffer -> Bool? in
            guard let base = rawBuffer.baseAddress else { return nil }
            let littleEndian = data[0] == 0x49
            let ifdOffset = Int(readUInt32(data, offset: 4, littleEndian: littleEndian))
            guard ifdOffset > 0, ifdOffset + 2 <= data.count else { return nil }
            let entryCount = Int(readUInt16(data, offset: ifdOffset, littleEndian: littleEndian))
            guard entryCount > 0, ifdOffset + 2 + entryCount * 12 <= data.count else { return nil }
            var gpsEntryOffset: Int?
            for i in 0..<entryCount {
                let entryOffset = ifdOffset + 2 + i * 12
                if readUInt16(data, offset: entryOffset, littleEndian: littleEndian) == 0x8825 {
                    gpsEntryOffset = entryOffset
                    break
                }
            }
            guard let gpsEntryOffset else { return false }
            let gpsIFDOffset = Int(readUInt32(data, offset: gpsEntryOffset + 8, littleEndian: littleEndian))
            // 指针条目整 12 字节清零（先取 GPS IFD 偏移，再清零）。
            zeroBytes(base: base, offset: gpsEntryOffset, count: 12)
            guard gpsIFDOffset > 0, gpsIFDOffset + 2 <= data.count else { return true }
            let gpsCount = Int(readUInt16(data, offset: gpsIFDOffset, littleEndian: littleEndian))
            guard gpsIFDOffset + 2 + gpsCount * 12 <= data.count else { return true }
            let gpsIFDSize = 2 + gpsCount * 12 + 4
            // GPS IFD 块整体清零（条目数＋各条目＋next IFD 指针）。
            zeroBytes(base: base, offset: gpsIFDOffset, count: gpsIFDSize)
            // 各条目指向的外部数据清零（只清指针指向的数据区，不清条目本身
            // ——条目本身已在上一步清零）。
            for i in 0..<gpsCount {
                let entryOffset = gpsIFDOffset + 2 + i * 12
                let type = readUInt16(data, offset: entryOffset + 2, littleEndian: littleEndian)
                let count = readUInt32(data, offset: entryOffset + 4, littleEndian: littleEndian)
                let valueOffset = Int(readUInt32(data, offset: entryOffset + 8, littleEndian: littleEndian))
                guard let typeSize = tiffTypeSize(type), count > 0,
                      count <= UInt32.max / UInt32(typeSize) else { continue }
                let byteCount = Int(count) * typeSize
                guard byteCount > 4, valueOffset > 0,
                      valueOffset + byteCount <= data.count else { continue }
                zeroBytes(base: base, offset: valueOffset, count: byteCount)
            }
            return true
        }
        switch stripped {
        case nil: return nil
        case false: return data
        case true: return mutable
        }
    }

    /// 暂存文件（.orig 副本）就地剥 GPS：读文件→剥→原样写回。
    /// 结构非法或写失败返 false（调用方回落压缩）。无 GPS 也返 true。
    static func stripGPSInPlace(url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let stripped = strippedGPSData(data) else { return false }
        do {
            try stripped.writeAtomically(to: url)
            return true
        } catch {
            return false
        }
    }

    /// 取 DNG 像素尺寸：走 CGImageSource（权威；IFD0 的宽高可能是
    /// 预览图的尺寸，主 RAW 在 SubIFD，手解析 TIFF 会取错）。
    /// 失败返 nil。只读文件头，不整文件进内存。
    static func pixelSize(ofFile url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    /// CIRAWFilter 解 RAW 生成 JPEG 预览：按目标宽一次渲染（不先解
    /// 全尺寸再缩放）。方向取 IFD0 的 Orientation tag（0x0112），
    /// 无 tag 时按 1（不旋转）。非 DNG 或解码失败返 nil。
    /// 调用方：详情/灯箱取 DNG 原图 key 时用；卡片走 _t 缩略图不进这里。
    static func decodedImage(data: Data, downsampleToWidth width: Int) -> UIImage? {
        guard isDNG(data) else { return nil }
        // draftMode 默认 false（全质量渲染），不另传 options。
        guard let filter = CIRAWFilter(imageData: data),
              let outputImage = filter.outputImage else { return nil }
        let fullWidth = outputImage.extent.width
        guard fullWidth > 0, width > 0 else { return nil }
        let scale = CGFloat(width) / fullWidth
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let orientation = orientation(of: data)
        return UIImage(cgImage: cgImage, scale: 1, orientation: orientation)
    }

    /// DNG 文件 → JPEG 缩略图（补传时随 init 上传，随分片入库 _t key；
    /// 卡片走这张缩略图，不解 DNG）。maxSide 为最长边像素。
    /// 非 DNG 或解码失败返 nil。
    static func thumbJPEGData(fileURL: URL, maxSide: Int) -> Data? {
        guard let data = try? Data(contentsOf: fileURL),
              let image = decodedImage(data: data, downsampleToWidth: maxSide) else { return nil }
        return image.jpegData(compressionQuality: 0.85)
    }

    // MARK: - TIFF 小工具（只读文件头，不解码）

    private static func readUInt16(_ data: Data, offset: Int, littleEndian: Bool) -> UInt16 {
        guard offset + 2 <= data.count else { return 0 }
        let low = UInt16(data[offset])
        let high = UInt16(data[offset + 1])
        return littleEndian ? low | (high << 8) : (low << 8) | high
    }

    private static func readUInt32(_ data: Data, offset: Int, littleEndian: Bool) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1])
        let b2 = UInt32(data[offset + 2])
        let b3 = UInt32(data[offset + 3])
        return littleEndian
            ? b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
            : (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    private static func zeroBytes(base: UnsafeMutableRawPointer, offset: Int, count: Int) {
        guard count > 0 else { return }
        memset(base.advanced(by: offset), 0, count)
    }

    /// TIFF 类型号 → 每个值的字节数（只列 GPS 条目可能用的类型）。
    private static func tiffTypeSize(_ type: UInt16) -> Int? {
        switch type {
        case 1, 2, 6, 7: return 1
        case 3, 8: return 2
        case 4, 9, 11: return 4
        case 5, 10, 12: return 8
        default: return nil
        }
    }

    /// IFD0 的 Orientation tag（0x0112，SHORT）：1 不旋转，3 转 180°，
    /// 6 顺时针 90°，8 逆时针 90°；无 tag 或非法值按 1。
    private static func orientation(of data: Data) -> UIImage.Orientation {
        let littleEndian = data[0] == 0x49
        let ifdOffset = Int(readUInt32(data, offset: 4, littleEndian: littleEndian))
        guard ifdOffset > 0, ifdOffset + 2 <= data.count else { return .up }
        let entryCount = Int(readUInt16(data, offset: ifdOffset, littleEndian: littleEndian))
        guard entryCount > 0, ifdOffset + 2 + entryCount * 12 <= data.count else { return .up }
        for i in 0..<entryCount {
            let entryOffset = ifdOffset + 2 + i * 12
            guard readUInt16(data, offset: entryOffset, littleEndian: littleEndian) == 0x0112 else { continue }
            let value = readUInt16(data, offset: entryOffset + 8, littleEndian: littleEndian)
            switch value {
            case 3: return .down
            case 6: return .right
            case 8: return .left
            default: return .up
            }
        }
        return .up
    }
}


/// Shared original-image wire format and privacy checks (App and hostless core tests).
enum BearyOriginalImageData {
    /// 按 magic bytes 认图片格式（与服务端 sniffImageFormat 同口径）：
    /// jpeg / png / webp / heic / heif / avif / gif / tiff / bmp / dng；认不出返 nil（调用方暂存重试，不回落压缩）。
    /// DNG 先认（TIFF magic ＋ IFD0 的 DNGVersion tag；只认 magic 会把
    /// TIFF/CR2/NEF/ARW 也放进来；BearyRAWImage.isDNG 只读文件头）。
    static func mimeType(of data: Data) -> String? {
        if BearyRAWImage.isDNG(data) { return "image/dng" }
        guard data.count >= 12 else { return nil }
        let bytes = [UInt8](data.prefix(12))
        if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF { return "image/jpeg" }
        if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 { return "image/png" }
        if bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 { return "image/gif" }
        if (bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00)
            || (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A) { return "image/tiff" }
        if bytes[0] == 0x42 && bytes[1] == 0x4D { return "image/bmp" }
        if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 { return "image/webp" }
        if bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            let brand = String(bytes: bytes[8...11], encoding: .ascii) ?? ""
            if ["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "heif"].contains(brand) { return "image/heic" }
            if ["mif1", "mif2"].contains(brand) { return "image/heif" }
            if ["avif"].contains(brand) { return "image/avif" }
        }
        return nil
    }

    /// 原图可接受的格式集（原画质定版扩围）：jpeg / png / webp /
    /// heic / heif / avif / gif / tiff / bmp ＋ dng（ProRAW）。
    /// TIFF 系 RAW（CR2/NEF/ARW 等）按 tiff 原样存、原样发，字节
    /// 不丢；认不出的格式仍原样存 .orig 暂存，发布时停单重试，
    /// 绝不回落压缩（见各发布组装处）。
    /// 编辑器与发布中心两处起传共用，改一处即同步）。
    static let originalUploadMimeTypes: Set<String> = ["image/jpeg", "image/png", "image/webp", "image/heic", "image/heif", "image/avif", "image/gif", "image/tiff", "image/bmp", "image/dng"]

    /// 原图像素尺寸（不解码像素，只读图片头；读不到返 nil）。
    /// DNG 也走这条——IFD0 的宽高可能是预览图的尺寸，主 RAW 在
    /// SubIFD，不要手解析 TIFF 取尺寸（见 BearyRAWImage）。
    /// 回的是显示方向尺寸：竖拍原图像素横置、orientation 5-8 须
    /// 换位，与 UIImage.size／导入 originalPhoto 同口径——imgDims
    /// 存显示宽高比，首帧定宽才不会把竖图按横图定宽。
    static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return pixelSize(from: source)
    }

    /// 本机媒体文件像素尺寸（只读文件头、不整文件进内存）：
    /// 入库补 dims 时量已落盘的哈希媒体用，口径同 pixelSize(of:)。
    static func pixelSize(ofFileAt url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return pixelSize(from: source)
    }

    private static func pixelSize(from source: CGImageSource) -> (width: Int, height: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    /// 原图剥 GPS（只删定位，保留其他元数据；无 GPS 原样返回；剥失败返 nil）。
    /// 口径同 #1426 实况视频（只删位置项、失败绝不发带 GPS 的原始字节）：
    /// 注意：旧实现用 AddImageFromSource 拷源数据、不重编码像素，但它会把源图
    /// 元数据原样合并进来，只删 key 删不掉 GPS（测试实证：剥完 GPS 字典原样还在）；
    /// 新实现改走先解码再 AddImage，只删 GPS 字典，其余元数据原样保留，增益图显式加回去。
    /// 代价是像素重编码（仅有 GPS 的图走这条路，无 GPS 原样返回），质量取 1.0。
    /// HEIC 剥不了 GPS 时返 nil——调用方回落压缩，绝不发带定位的原图。
    /// DNG 不走这条（先解码再重编码会丢 RAW）：走 BearyRAWImage 的
    /// TIFF 层剥（指针条目＋GPS IFD＋外部数据清零，其余字节一字不动）。
    static func strippedGPSData(_ data: Data) -> Data? {
        if BearyRAWImage.isDNG(data) { return BearyRAWImage.strippedGPSData(data) }
        // 实现见 BearyHDRGainMap.stripGPS：旧实现在这里既丢增益图
        // （AddImageFromSource 默认不带它），又没真删掉 GPS；
        // 新实现解码再写盘、增益图显式加回去，其余口径（只删 GPS、无 GPS 原样返回、
        // 剥失败返 nil）一字不动。
        return BearyHDRGainMap.stripGPS(data)
    }
}
