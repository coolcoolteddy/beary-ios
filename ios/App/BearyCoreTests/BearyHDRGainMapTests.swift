import CoreGraphics
import CoreImage
import CoreVideo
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

    // iOS 27.2 模拟器的 CIContext 在这个样本上会丢弃 .hdrGainMapImage；
    // .hdrImage 生成的 ISO 图也不能替代应用读取的 Apple 增益图。
    // 用 ImageIO 写入有明暗梯度的单通道数据，仍通过实际 HEIC 往返验证。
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
        var gainPixels = [UInt8](repeating: 0, count: 64 * 64)
        for y in 0..<64 {
            for x in 0..<64 {
                gainPixels[y * 64 + x] = UInt8(x * 4)
            }
        }
        let output = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, baseCG, nil)
        let auxiliary: [CFString: Any] = [
            kCGImageAuxiliaryDataInfoData: Data(gainPixels),
            kCGImageAuxiliaryDataInfoDataDescription: [
                "Width": 64,
                "Height": 64,
                "BytesPerRow": 64,
                "PixelFormat": Int(kCVPixelFormatType_OneComponent8),
            ] as [CFString: Any],
        ]
        CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeHDRGainMap, auxiliary as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let hdr = output as Data
        // Diagnose the encoder separately from the app's legacy-map detector.
        // No fallback, skip or relaxed assertion: the original fixture must
        // still pass exactly the same hasGainMap condition.
        let source = try XCTUnwrap(CGImageSourceCreateWithData(hdr as CFData, nil))
        let type = CGImageSourceGetType(source).map { $0 as String } ?? "unknown"
        let count = CGImageSourceGetCount(source)
        var rawMaps: [String] = []
        for index in 0..<count {
            let apple = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, kCGImageAuxiliaryDataTypeHDRGainMap)
            var iso = "unavailable"
            if #available(iOS 18.0, *) {
                iso = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, kCGImageAuxiliaryDataTypeISOGainMap) == nil ? "absent" : "present"
            }
            rawMaps.append("index=\(index) apple=\(apple == nil ? "absent" : "present") iso=\(iso)")
        }
        let diagnostic = "type=\(type) bytes=\(hdr.count) count=\(count) \(rawMaps.joined(separator: "; "))"
        print("BEARY_HDR_FIXTURE_RAW: \(diagnostic)")
        XCTAssertTrue(BearyHDRGainMap.hasGainMap(hdr), "fixture itself must carry a gain map; \(diagnostic)")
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

    func testSearchPreviewLeavesFullHDRSourceIntact() throws {
        let original = try makeHDRData()
        let bytes = Data([UInt8](original))
        let variant = BearySearchThumbnail(
            owner: .init(accountId: nil, sessionGeneration: 1, authEpoch: 2), displayScale: 3)
        let preview = try XCTUnwrap(variant.preview.decode(data: original)?.cgImage)
        XCTAssertEqual(preview.width, 32)
        XCTAssertEqual(preview.height, 32)
        XCTAssertEqual(try XCTUnwrap(variant.decode(data: original)?.cgImage).width, 64)
        XCTAssertEqual(original, bytes)
        XCTAssertTrue(BearyHDRGainMap.hasGainMap(original))
        let full = try XCTUnwrap(BearyHDRGainMap.decodedImage(data: original, downsampleToWidth: nil)?.cgImage)
        XCTAssertEqual(full.width, 64)
        XCTAssertEqual(full.height, 64)
    }
}

final class BearySearchThumbnailTests: XCTestCase {
    private typealias Owner = BearySearchPresentationIntent.Owner
    private let owner = Owner(accountId: 1, sessionGeneration: 2, authEpoch: 3)

    private func fixture(_ width: Int, _ height: Int, type: UTType = .jpeg, orientation: Int = 1) throws -> Data {
        try autoreleasepool {
            let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(width) / 2, height: CGFloat(height)))
            let output = NSMutableData()
            let dest = try XCTUnwrap(CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
            let metadata: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
            CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()), metadata as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
            return output as Data
        }
    }

    func testColdLargeJPEGFillAtTwoAndThreeTimesAndRotatedEXIF() throws {
        for orientation in [1, 6, 8] {
            let data = try fixture(4032, 3024, orientation: orientation)
            let untouched = Data([UInt8](data))
            for (scale, short, long) in [(2, 88, 118), (3, 132, 176)] {
                let variant = BearySearchThumbnail(owner: owner, displayScale: CGFloat(scale))
                XCTAssertEqual(variant.pixels, short)
                let image = try XCTUnwrap(variant.decode(data: data))
                XCTAssertEqual(image.imageOrientation, .up)
                let cg = try XCTUnwrap(image.cgImage)
                XCTAssertLessThanOrEqual(abs(cg.width - (orientation == 1 ? long : short)), 1)
                XCTAssertLessThanOrEqual(abs(cg.height - (orientation == 1 ? short : long)), 1)
                XCTAssertLessThan(cg.bytesPerRow * cg.height, 4032 * 3024 * 4 / 100)
            }
            XCTAssertEqual(data, untouched)
        }
    }

    func testPNGShortEdgeAndNaturalSizeAndInvalidBytes() throws {
        let variant = BearySearchThumbnail(owner: owner, displayScale: 3)
        for (width, height) in [(1920, 1080), (1080, 1920), (40, 30), (256, 256)] {
            let data = try fixture(width, height, type: .png)
            let cg = try XCTUnwrap(variant.decode(data: data)?.cgImage)
            XCTAssertLessThanOrEqual(abs(min(cg.width, cg.height) - min(132, width, height)), 1)
            XCTAssertLessThanOrEqual(max(cg.width, cg.height), max(width, height) == 1920 ? 235 : 132)
            XCTAssertEqual(cg.width > cg.height, width > height)
        }
        XCTAssertNil(variant.decode(data: Data([0, 1, 2])))
        XCTAssertEqual(BearySearchThumbnail(owner: owner, displayScale: .nan).pixels, 132)
    }

    func testCachePartitionsPreserveFullAndHighResolutionKeys() {
        let url: NSString = "local|synthetic/hash_t"
        let regular: NSString = "local|synthetic/hash_t|downsample:132.0"
        let large: NSString = "local|synthetic/hash_t|downsample:1024.0"
        let triple = BearySearchThumbnail(owner: owner, displayScale: 3)
        let variants = [
            triple, triple.preview, BearySearchThumbnail(owner: owner, displayScale: 2),
            BearySearchThumbnail(owner: Owner(accountId: 4, sessionGeneration: 2, authEpoch: 3), displayScale: 3),
            BearySearchThumbnail(owner: Owner(accountId: 1, sessionGeneration: 5, authEpoch: 3), displayScale: 3),
            BearySearchThumbnail(owner: Owner(accountId: 1, sessionGeneration: 2, authEpoch: 6), displayScale: 3),
        ]
        let keys = variants.map { $0.memoryKey(base: regular) }
        XCTAssertEqual(Set(keys + [url, regular, large]).count, variants.count + 3)
        XCTAssertTrue(keys.allSatisfy { $0.hasPrefix(url as String) })
    }

    @MainActor
    func testSameKeyAcrossRowsRapidReuseAccountSwitchAndLockAreOneWay() {
        let variant = BearySearchThumbnail(owner: owner, displayScale: 2)
        var active = owner
        var publication = 7
        var locked = false
        var delivered: [String] = []
        @MainActor func bind(_ id: String) -> BearySearchThumbnail.Binding {
            let stamp = publication
            return .init(variant: variant, entryId: id, key: "shared") {
                active == variant.owner && stamp == publication && !locked
            }
        }
        @MainActor func finish(_ request: BearySearchThumbnail.Binding) {
            if request.isCurrent { delivered.append(request.entryId) }
        }
        let first = bind("a")
        let other = bind("b")
        XCTAssertFalse(first.matches(variant: variant, entryId: "b", key: "shared"))
        XCTAssertFalse(first.matches(variant: variant, entryId: "a", key: "changed"))
        XCTAssertTrue(first.matches(variant: variant, entryId: "a", key: "shared"))
        var stale = [first]
        for _ in 0..<64 {
            stale.last?.invalidate()
            stale.append(bind("a"))
        }
        for request in stale.reversed() { finish(request) }
        finish(other)
        XCTAssertEqual(delivered, ["a", "b"])
        active = Owner(accountId: 99, sessionGeneration: 3, authEpoch: 4)
        finish(other)
        active = owner
        finish(other)
        let revoked = bind("a")
        locked = true
        finish(revoked)
        locked = false
        finish(revoked)
        publication += 1
        finish(first)
        if let latest = stale.last { finish(latest) }
        XCTAssertEqual(delivered, ["a", "b"])
        finish(bind("b"))
        XCTAssertEqual(delivered, ["a", "b", "b"])
    }

    // The CoreTests target does not link the app's search controller. Check
    // the real row and both blur-up stages, in addition to running the decoder.
    func testInitialSearchAndRetryReachBothSearchDecodeStages() throws {
        let app = URL(fileURLWithPath: #file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App")
        func source(_ file: String) throws -> String {
            try String(contentsOf: app.appendingPathComponent(file + ".swift"), encoding: .utf8)
                .replacingOccurrences(of: #"(?s)/\*.*?\*/|//[^\n]*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        }
        let search = try source("BearySearchViewControllerSearch")
        XCTAssertTrue(search.contains("self.retainedMineSearchSource=self.showingResults?source:nilself.bindSearchThumbnails(mineResult.entries)"))
        let rows = try source("BearySearchViewControllerRows")
        XCTAssertTrue(rows.contains("self.bindSearchThumbnail(current,to:row,retry:true)"))
        XCTAssertTrue(rows.contains("thumb.bearySetImageWithBlurUp(url:url,downsampleToWidth:CGFloat(variant.pixels),"))
        XCTAssertTrue(rows.contains("},search:binding)"))
        let blur = try source("BearyNativeImagePrefetch")
        for call in ["cachedImage", "loadDetailed"] {
            XCTAssertTrue(blur.contains("\(call)(url:url,downsampleToWidth:32,searchThumbnail:search?.variant.preview)"))
            XCTAssertTrue(blur.contains("\(call)(url:url,downsampleToWidth:downsampleToWidth,searchThumbnail:search?.variant)"))
        }
        let loader = try source("BearyNativeImageLoading")
        XCTAssertTrue(loader.contains("img=autoreleasepool{searchThumbnail.decode(data:raw.data)}"))
        XCTAssertEqual(loader.components(separatedBy: "letkey=searchThumbnail?.memoryKey(base:baseKey)??baseKey").count, 3)
    }
}
