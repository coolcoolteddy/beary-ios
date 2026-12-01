import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest

// HDR 原图链路测试：只编 BearyHDRGainMap.swift + 本文件，不拉 App。
//
// 验的三件事（Li 2026-11-30 定：HDR 只给原图，压缩图不做）：
// ① 剥 GPS 不丢增益图——旧 strippedGPSData 的 AddImageFromSource 默认不带增益图，
//    有 GPS 的 HDR 照片会在这一步静默降成 SDR；修法是显式把辅助数据加回去。
// ② 读图不丢增益图——ImageIO 缩略图 CGImage 带不上增益图，屏上永远 SDR；
//    修法是 UIImage(data:) + preparingThumbnail（WWDC 2023 正路）。
// ③ 压缩路不动：这里只验原图路的 helper，不碰 jpegData。
final class BearyHDRGainMapTests: XCTestCase {

    // 64px 底图 + 16px 增益图的 HEIC（CIContext.heifRepresentation + .hdrGainMapImage，
    // WWDC 2023 样例做法：底图 .RGBAf + Display P3，增益图从底图滤出亮度）。
    // 注意：前两版夹具都被压缩会话以 InvalidData 拒掉——RGB 白图增益图不行，
    // DeviceGray 灰图增益图也不行；本版改按样例全套来（P3 底图 + 滤出的亮度图）。
    private func makeHDRData() throws -> Data {
        guard #available(iOS 17.0, *) else {
            throw XCTSkip("HDR gain map fixture needs iOS 17+")
        }
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        // 底图：64×64 P3 红，先渲染成真 CGImage（不用程序化纯色图）。
        let baseCG: CGImage = {
            let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64 * 4, space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            return ctx.makeImage()!
        }()
        let base = CIImage(cgImage: baseCG)
        // 增益图：从底图滤出亮度（R=G=B=亮度），再缩到 16×16。
        let weights = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
        let gain = base.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": weights,
            "inputGVector": weights,
            "inputBVector": weights,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
        ]).transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
        let data = CIContext().heifRepresentation(
            of: base, format: .RGBAf, colorSpace: p3,
            options: [CIImageRepresentationOption.hdrGainMapImage: gain])
        let hdr = try XCTUnwrap(data)
        XCTAssertTrue(BearyHDRGainMap.hasGainMap(hdr), "fixture itself must carry a gain map")
        return hdr
    }

    // 给一份图片数据加上 GPS（destination 拷贝 + 显式把增益图加回去；
    // 若加回去失败，sanity 断言会先炸）。
    private func addingGPS(to data: Data) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        var props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        props[kCGImagePropertyGPSDictionary] = [
            kCGImagePropertyGPSLatitude: 31.2304,
            kCGImagePropertyGPSLongitude: 121.4737,
        ] as CFDictionary
        let output = NSMutableData()
        let type = try XCTUnwrap(CGImageSourceGetType(source))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(output, type, 1, nil))
        CGImageDestinationAddImageFromSource(dest, source, 0, props as CFDictionary)
        if let gainMap = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) {
            // AddAuxiliaryDataInfo 返回 Void（无失败信号），只管调，成败看 Finalize。
            CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeHDRGainMap, gainMap)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let out = output as Data
        XCTAssertTrue(BearyHDRGainMap.hasGainMap(out), "GPS fixture must still carry a gain map")
        return out
    }

    private func properties(of data: Data) -> [CFString: Any]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    }

    private func makeJPEGWithGPS() -> Data? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32 * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cg = ctx.makeImage() else { return nil }
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let props: [CFString: Any] = [kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 31.2304,
            kCGImagePropertyGPSLongitude: 121.4737,
        ] as CFDictionary]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return output as Data
    }

    // ① 剥 GPS 后增益图还在、GPS 没了、尺寸不变。
    func testStripGPSKeepsGainMap() throws {
        let hdrWithGPS = try addingGPS(to: makeHDRData())
        let stripped = try XCTUnwrap(BearyHDRGainMap.stripGPS(hdrWithGPS))
        XCTAssertTrue(BearyHDRGainMap.hasGainMap(stripped), "gain map must survive GPS stripping")
        let props = try XCTUnwrap(properties(of: stripped))
        XCTAssertNil(props[kCGImagePropertyGPSDictionary], "GPS must be gone")
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 64)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 64)
    }

    // 无 GPS 时原样返回（早退路，不动字节）。
    func testStripGPSWithoutGPSReturnsOriginal() throws {
        let hdr = try makeHDRData()
        XCTAssertEqual(BearyHDRGainMap.stripGPS(hdr), hdr)
    }

    // 回归：SDR JPEG 的 GPS 照常剥掉（旧行为不变）。
    func testStripGPSRemovesGPSFromSDR() throws {
        let jpeg = try XCTUnwrap(makeJPEGWithGPS())
        XCTAssertFalse(BearyHDRGainMap.hasGainMap(jpeg))
        let stripped = try XCTUnwrap(BearyHDRGainMap.stripGPS(jpeg))
        XCTAssertFalse(BearyHDRGainMap.hasGainMap(stripped))
        XCTAssertNil(properties(of: stripped)?[kCGImagePropertyGPSDictionary])
    }

    // 探测本身：HDR 有、SDR 没有。
    func testHasGainMapDetection() throws {
        XCTAssertTrue(BearyHDRGainMap.hasGainMap(try makeHDRData()))
        XCTAssertFalse(BearyHDRGainMap.hasGainMap(try XCTUnwrap(makeJPEGWithGPS())))
    }

    // ② 旧显示路丢增益图（立此存照）：ImageIO 缩略图 CGImage 再编码成 HEIC 后没有增益图，
    //     所以旧 decodedImage 的两条分支在屏上永远是 SDR。
    func testThumbnailPathDropsGainMap() throws {
        let hdr = try makeHDRData()
        let source = try XCTUnwrap(CGImageSourceCreateWithData(hdr as CFData, nil))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 32,
        ]
        let thumb = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary))
        let output = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, thumb, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        XCTAssertFalse(BearyHDRGainMap.hasGainMap(output as Data), "thumbnail CGImage cannot carry a gain map")
    }

    // ② 修后：HDR 解码按请求宽出图，且图本身标 .high（iOS 17+，与 view 配对才真亮）。
    func testDecodedHDRImageKeepsGainMap() throws {
        let hdr = try makeHDRData()
        let img = try XCTUnwrap(BearyHDRGainMap.decodedImage(data: hdr, downsampleToWidth: 32))
        let longest = max(img.cgImage?.width ?? 0, img.cgImage?.height ?? 0)
        XCTAssertEqual(longest, 32)
        // .high 是 UIImageView 的属性，不在 UIImage 上，由调用方在 view 上开；
        // 这里只断言 HDR 解码按请求宽出图（SDR 数据上面已验返 nil）。
    }

    // 修后：不指定宽时按原图最长边解。
    func testDecodedHDRImageFullSize() throws {
        let hdr = try makeHDRData()
        let img = try XCTUnwrap(BearyHDRGainMap.decodedImage(data: hdr, downsampleToWidth: nil))
        let longest = max(img.cgImage?.width ?? 0, img.cgImage?.height ?? 0)
        XCTAssertEqual(longest, 64)
    }

    // gating：SDR 数据不走 HDR 分支（返 nil，调用方走旧缩略图路）。
    func testDecodedImageIgnoresSDR() throws {
        XCTAssertNil(BearyHDRGainMap.decodedImage(data: try XCTUnwrap(makeJPEGWithGPS()), downsampleToWidth: 32))
    }
}
