import UIKit
import XCTest

/// 使用与 App 同源的资源目录，测试包不启动 App，不读取用户数据。
final class BearyIllustrationTests: XCTestCase {
    private let sizes: [BearyIllustration: CGFloat] = [
        .leaf: 52, .clipnote: 48, .foldmap: 48, .seed: 48, .search: 72,
        .notice: 72, .upgrade: 72, .reminder: 72, .backup: 72, .calendar: 72, .mcpRobot: 76, .theme: 88,
        .camera: 88, .suitcase: 88, .film: 88, .binder: 88, .compass: 88,
    ]

    @MainActor
    func testCatalogResolvesBothAppearancesAtPointSize() throws {
        let bundle = Bundle(for: BearyIllustrationTests.self)
        XCTAssertNotNil(bundle.url(forResource: "Assets", withExtension: "car"))
        XCTAssertEqual(Set(sizes.keys), Set(BearyIllustration.allCases))
        let deviceScale = UIWindow(frame: .zero).screen.scale
        for (art, side) in sizes {
            XCTAssertEqual(art.side, side)
            for scale: CGFloat in [1, 2, 3] {
                var images: [UIImage] = []
                for style: UIUserInterfaceStyle in [.light, .dark] {
                    let traits = UITraitCollection(traitsFrom: [
                        UITraitCollection(userInterfaceStyle: style), UITraitCollection(displayScale: scale),
                    ])
                    let image = try XCTUnwrap(art.image(for: traits, in: bundle), art.rawValue)
                    XCTAssertEqual(image.size, CGSize(width: side, height: side))
                    XCTAssertEqual(image.renderingMode, .alwaysOriginal)
                    // 设备切片可能只保留本机倍率。逐倍率原文件由交付清单另验。
                    if scale == deviceScale { XCTAssertEqual(image.scale, scale, art.rawValue) }
                    images.append(image)
                }
                try assertAppearancePair(light: images[0], dark: images[1], for: art)
            }
        }
    }

    private enum AppearanceMetric: Equatable {
        case red, green, blue, rgbSum, invertedRGBSum, seedBlue, sharedOriginal

        func score(_ rgb: [Int]) -> Int {
            switch self {
            case .red: return rgb[0]
            case .green: return rgb[1]
            case .blue, .seedBlue: return rgb[2]
            case .rgbSum, .invertedRGBSum, .sharedOriginal: return rgb.reduce(0, +)
            }
        }
    }

    private struct AppearancePoint {
        let x: Int
        let y: Int
        let metric: AppearanceMetric
        // Each row is the expected premultiplied RGB from the approved PNG at 1×, 2×, 3×.
        let light: [[Int]]
        let dark: [[Int]]
    }

    private func appearancePoints(for art: BearyIllustration) -> [AppearancePoint] {
        switch art {
        case .search:
            return [
                AppearancePoint(x: 41, y: 29, metric: .red,
                                light: [[186, 214, 216], [187, 215, 217], [184, 209, 209]],
                                dark: [[82, 128, 138], [83, 128, 138], [79, 121, 129]]),
            ]
        case .leaf:
            return [
                AppearancePoint(x: 30, y: 12, metric: .rgbSum,
                                light: [[247, 232, 184], [250, 231, 182], [253, 233, 184]],
                                dark: [[229, 213, 170], [231, 213, 168], [234, 215, 169]]),
            ]
        case .clipnote:
            return [
                AppearancePoint(x: 31, y: 19, metric: .rgbSum,
                                light: [[205, 192, 154], [165, 165, 144], [251, 230, 173]],
                                dark: [[181, 171, 139], [145, 146, 129], [232, 211, 157]]),
            ]
        case .foldmap:
            return [
                AppearancePoint(x: 31, y: 38, metric: .green,
                                light: [[242, 160, 87], [236, 155, 86], [220, 149, 86]],
                                dark: [[220, 110, 49], [215, 111, 52], [200, 103, 51]]),
            ]
        case .seed:
            return [
                AppearancePoint(x: 16, y: 17, metric: .seedBlue,
                                light: [[192, 198, 97], [194, 200, 98], [186, 198, 86]],
                                dark: [[195, 199, 101], [197, 201, 102], [189, 200, 90]]),
                AppearancePoint(x: 19, y: 19, metric: .seedBlue,
                                light: [[185, 193, 88], [193, 197, 90], [178, 188, 78]],
                                dark: [[188, 195, 92], [196, 199, 94], [180, 190, 82]]),
            ]
        case .notice:
            return [
                AppearancePoint(x: 37, y: 24, metric: .green,
                                light: [[255, 255, 221], [255, 255, 225], [255, 250, 210]],
                                dark: [[237, 228, 194], [236, 228, 197], [234, 223, 184]]),
            ]
        case .upgrade:
            return [
                AppearancePoint(x: 26, y: 58, metric: .green,
                                light: [[255, 255, 221], [252, 246, 207], [253, 248, 208]],
                                dark: [[236, 228, 194], [232, 221, 184], [233, 223, 185]]),
            ]
        case .reminder:
            return [
                AppearancePoint(x: 23, y: 43, metric: .green,
                                light: [[252, 249, 213], [251, 248, 212], [254, 250, 213]],
                                dark: [[230, 221, 187], [229, 220, 187], [233, 222, 187]]),
            ]
        case .mcpRobot:
            return [
                AppearancePoint(x: 39, y: 44, metric: .invertedRGBSum,
                                light: [[46, 84, 145], [38, 77, 139], [30, 68, 132]],
                                dark: [[54, 97, 155], [46, 90, 149], [38, 81, 142]]),
            ]
        case .theme:
            return [
                AppearancePoint(x: 30, y: 61, metric: .rgbSum,
                                light: [[252, 241, 209], [252, 240, 209], [253, 241, 208]],
                                dark: [[140, 130, 125], [140, 130, 124], [140, 130, 124]]),
            ]
        case .calendar:
            return [
                AppearancePoint(x: 35, y: 54, metric: .rgbSum,
                                light: [[250, 230, 197], [247, 227, 191], [245, 223, 187]],
                                dark: [[239, 216, 174], [238, 212, 166], [236, 209, 162]]),
            ]
        case .camera:
            return [
                AppearancePoint(x: 72, y: 40, metric: .sharedOriginal,
                                light: [[247, 120, 1], [247, 119, 6], [248, 119, 3]],
                                dark: [[247, 120, 1], [247, 119, 6], [248, 119, 3]]),
            ]
        case .suitcase:
            return [
                AppearancePoint(x: 56, y: 64, metric: .sharedOriginal,
                                light: [[247, 98, 4], [246, 87, 0], [248, 100, 0]],
                                dark: [[247, 98, 4], [246, 87, 0], [248, 100, 0]]),
            ]
        case .film:
            return [
                AppearancePoint(x: 68, y: 33, metric: .sharedOriginal,
                                light: [[238, 99, 3], [238, 96, 0], [236, 99, 5]],
                                dark: [[238, 99, 3], [238, 96, 0], [236, 99, 5]]),
            ]
        case .binder:
            return [
                AppearancePoint(x: 52, y: 32, metric: .sharedOriginal,
                                light: [[244, 164, 17], [246, 171, 29], [243, 166, 23]],
                                dark: [[244, 164, 17], [246, 171, 29], [243, 166, 23]]),
            ]
        case .compass:
            return [
                AppearancePoint(x: 42, y: 42, metric: .sharedOriginal,
                                light: [[236, 102, 9], [235, 101, 7], [239, 105, 12]],
                                dark: [[236, 102, 9], [235, 101, 7], [239, 105, 12]]),
            ]
        case .backup:
            return [
                AppearancePoint(x: 21, y: 15, metric: .red,
                                light: [[218, 229, 213], [213, 224, 210], [218, 229, 211]],
                                dark: [[171, 190, 183], [167, 186, 181], [171, 190, 181]]),
            ]
        }
    }

    // Clipnote and leaf have no single channel with a stable >20 difference.
    // Their RGB sum retains that threshold; each actual colour is also independently
    // checked against the approved bitmap so a different hue or a reversed pair fails.
    // Seed deliberately has a subtler palette change. Two separate blue-channel
    // fingerprints differ by four levels at every actual scale. Disjoint ±1 ranges
    // for light and dark preserve separation without manufacturing colour contrast.
    private func assertAppearancePair(light: UIImage, dark: UIImage, for art: BearyIllustration,
                                      file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(light.scale, dark.scale, art.rawValue, file: file, line: line)
        let scale = Int(light.scale)
        guard (1...3).contains(scale), light.scale == dark.scale else {
            XCTFail("Unexpected actual asset scale for " + art.rawValue, file: file, line: line)
            return
        }
        let lightAlpha = try alphaPlane(light)
        let darkAlpha = try alphaPlane(dark)
        XCTAssertTrue(lightAlpha == darkAlpha, "Alpha must match at every pixel: " + art.rawValue,
                      file: file, line: line)
        let points = appearancePoints(for: art)
        if points.allSatisfy({ $0.metric == .sharedOriginal }) {
            // Approved shared originals have no alternate dark palette.
            // Verify the entire resolved bitmap, not just the sample point.
            XCTAssertEqual(try rgbaPlane(light), try rgbaPlane(dark), art.rawValue,
                           file: file, line: line)
        }
        for point in points {
            let lightRGB = try appearanceSample(light, at: point)
            let darkRGB = try appearanceSample(dark, at: point)
            for channel in 0..<3 {
                // Accommodate normal 8-bit rounding, not changed pigment or fallback assets.
                let tolerance = point.metric == .seedBlue && channel == 2 ? 1 : 2
                XCTAssertLessThanOrEqual(abs(lightRGB[channel] - point.light[scale - 1][channel]),
                                          tolerance, "Unexpected light pigment: " + art.rawValue,
                                          file: file, line: line)
                XCTAssertLessThanOrEqual(abs(darkRGB[channel] - point.dark[scale - 1][channel]),
                                          tolerance, "Unexpected dark pigment: " + art.rawValue,
                                          file: file, line: line)
            }
            let delta = point.metric.score(lightRGB) - point.metric.score(darkRGB)
            if point.metric == .sharedOriginal {
                XCTAssertEqual(lightRGB, darkRGB, art.rawValue, file: file, line: line)
            } else if point.metric == .seedBlue {
                XCTAssertGreaterThan(-delta, 0, art.rawValue, file: file, line: line)
            } else if point.metric == .invertedRGBSum {
                // Robot's approved dark rendition is slightly brighter across RGB.
                XCTAssertGreaterThan(-delta, 20, art.rawValue, file: file, line: line)
            } else {
                XCTAssertGreaterThan(delta, 20, art.rawValue, file: file, line: line)
            }
        }
    }

    private func appearanceSample(_ image: UIImage, at point: AppearancePoint) throws -> [Int] {
        let scale = Int(image.scale)
        let rect = CGRect(x: CGFloat(point.x * scale + scale / 2),
                          y: CGFloat(point.y * scale + scale / 2), width: 1, height: 1)
        let pixel = try XCTUnwrap(image.cgImage?.cropping(to: rect))
        let context = try rgbaContext(width: 1, height: 1)
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return try withExtendedLifetime(context) {
            let bytes = try XCTUnwrap(context.data)
            return (0..<3).map { Int(bytes.load(fromByteOffset: $0, as: UInt8.self)) }
        }
    }

    private func rgbaContext(width: Int, height: Int) throws -> CGContext {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 4 * width,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        context.setBlendMode(.copy)
        return context
    }

    private func rgbaPlane(_ image: UIImage) throws -> Data {
        let cgImage = try XCTUnwrap(image.cgImage)
        let context = try rgbaContext(width: cgImage.width, height: cgImage.height)
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
        return try withExtendedLifetime(context) {
            Data(bytes: try XCTUnwrap(context.data), count: cgImage.width * cgImage.height * 4)
        }
    }

    private func alphaPlane(_ image: UIImage) throws -> Data {
        let cgImage = try XCTUnwrap(image.cgImage)
        let context = try rgbaContext(width: cgImage.width, height: cgImage.height)
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
        return try withExtendedLifetime(context) {
            let bytes = try XCTUnwrap(context.data)
            return Data((0..<(cgImage.width * cgImage.height)).map {
                bytes.load(fromByteOffset: 4 * $0 + 3, as: UInt8.self)
            })
        }
    }

    @MainActor
    func testStaticDecorationAndReuse() throws {
        let bundle = Bundle(for: BearyIllustrationTests.self)
        let slot = BearyEmptyIllustration()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let host = UIViewController()
        window.rootViewController = host
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let root = try XCTUnwrap(host.view)
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(wrap)
        let width = wrap.widthAnchor.constraint(equalToConstant: 112)
        let height = wrap.heightAnchor.constraint(equalToConstant: 96)
        NSLayoutConstraint.activate([
            width, height,
            wrap.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            wrap.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        window.isHidden = false

        @MainActor func layout(width w: CGFloat, height h: CGFloat) {
            width.constant = w
            height.constant = h
            window.setNeedsLayout()
            root.setNeedsLayout()
            wrap.setNeedsLayout()
            window.layoutIfNeeded()
            root.layoutIfNeeded()
            wrap.layoutIfNeeded()
            XCTAssertTrue(wrap.window === window)
            XCTAssertEqual(wrap.bounds.size, CGSize(width: w, height: h))
        }

        for (art, side) in sizes {
            window.overrideUserInterfaceStyle = .light
            layout(width: 112, height: 96)
            slot.update(art, in: wrap, bundle: bundle)
            let view = try XCTUnwrap(wrap.subviews.first as? UIImageView)
            slot.update(art, in: wrap, bundle: bundle)
            layout(width: 112, height: 96)
            XCTAssertTrue(view.window === window)
            XCTAssertEqual(view.traitCollection.userInterfaceStyle, .light)
            let light = try XCTUnwrap(view.image)
            XCTAssertEqual(wrap.subviews.count, 1)
            XCTAssertTrue(view === wrap.subviews.first)
            XCTAssertEqual(view.center, CGPoint(x: wrap.bounds.midX, y: wrap.bounds.midY))
            XCTAssertEqual(view.bounds.size, CGSize(width: side, height: side))
            XCTAssertEqual(view.contentMode, .scaleAspectFit)
            XCTAssertFalse(view.isAccessibilityElement)
            XCTAssertTrue(view.accessibilityElementsHidden)
            XCTAssertFalse(view.isUserInteractionEnabled)
            XCTAssertFalse(view.isAnimating)
            XCTAssertNil(view.layer.animationKeys())

            window.overrideUserInterfaceStyle = .dark
            layout(width: 144, height: 128)
            XCTAssertTrue(view === wrap.subviews.first)
            XCTAssertEqual(view.center, CGPoint(x: 72, y: 64))
            XCTAssertEqual(view.bounds.size, CGSize(width: side, height: side))
            XCTAssertEqual(view.traitCollection.userInterfaceStyle, .dark)
            let dark = try XCTUnwrap(view.image)
            try assertAppearancePair(light: light, dark: dark, for: art)
        }
        slot.update(nil, in: wrap, bundle: bundle)
        XCTAssertFalse(slot.isInstalled)
        XCTAssertTrue(wrap.subviews.isEmpty)
    }

    func testMCPRobotOnlyForVerifiedFirstConnection() {
        XCTAssertEqual(BearyIllustration.mcpFirstConnection(confirmedEmpty: true, isCreating: false, hasFreshKey: false), .mcpRobot)
        XCTAssertNil(BearyIllustration.mcpFirstConnection(confirmedEmpty: false, isCreating: false, hasFreshKey: false))
        XCTAssertNil(BearyIllustration.mcpFirstConnection(confirmedEmpty: true, isCreating: true, hasFreshKey: false))
        XCTAssertNil(BearyIllustration.mcpFirstConnection(confirmedEmpty: true, isCreating: false, hasFreshKey: true))
    }

    func testOnlyNonBlankNoResultsQueriesOptIn() {
        XCTAssertNil(BearyIllustration.searchResult(for: ""))
        XCTAssertNil(BearyIllustration.searchResult(for: " \n　"))
        XCTAssertEqual(BearyIllustration.searchResult(for: " \u{6D4B}\u{8BD5} "), .search)
    }

    func testMapRequiresCompletedLoadWithEntriesButNoGroups() {
        XCTAssertEqual(BearyIllustration.mapResult(complete: true, loading: false, hasEntries: true, hasGroups: false), .foldmap)
        // 初始投影、截断、部分存档、失败与重试均未确认完整回包。
        XCTAssertNil(BearyIllustration.mapResult(complete: false, loading: false, hasEntries: true, hasGroups: false))
        XCTAssertNil(BearyIllustration.mapResult(complete: true, loading: true, hasEntries: true, hasGroups: false))
        XCTAssertNil(BearyIllustration.mapResult(complete: true, loading: false, hasEntries: false, hasGroups: false))
        XCTAssertNil(BearyIllustration.mapResult(complete: true, loading: false, hasEntries: true, hasGroups: true))
    }
}
