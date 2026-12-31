import UIKit
import XCTest

/// 使用与 App 同源的资源目录，测试包不启动 App，不读取用户数据。
final class BearyIllustrationTests: XCTestCase {
    private let sizes: [BearyIllustration: CGFloat] = [
        .leaf: 52, .clipnote: 48, .foldmap: 48, .seed: 48, .search: 72,
        .notice: 72, .upgrade: 72, .reminder: 72, .backup: 72, .mcpRobot: 76,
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
                var samples: [Int] = []
                for style: UIUserInterfaceStyle in [.light, .dark] {
                    let traits = UITraitCollection(traitsFrom: [
                        UITraitCollection(userInterfaceStyle: style), UITraitCollection(displayScale: scale),
                    ])
                    let image = try XCTUnwrap(art.image(for: traits, in: bundle), art.rawValue)
                    XCTAssertEqual(image.size, CGSize(width: side, height: side))
                    XCTAssertEqual(image.renderingMode, .alwaysOriginal)
                    // 设备切片可能只保留本机倍率。逐倍率原文件由交付清单另验。
                    if scale == deviceScale { XCTAssertEqual(image.scale, scale, art.rawValue) }
                    samples.append(try appearanceSample(image, for: art))
                }
                let delta = samples[0] - samples[1]
                XCTAssertGreaterThan(art == .search || art == .clipnote ? delta : -delta, 20, art.rawValue)
            }
        }
    }

    // 批准原图中 1×/2×/3× 均能区分外观的点。比较预乘颜色方向，防止深浅反接。
    private func appearanceSample(_ image: UIImage, for art: BearyIllustration) throws -> Int {
        let sample: (x: Int, y: Int, channel: Int)
        switch art {
        case .search: sample = (37, 15, 0)
        case .leaf: sample = (33, 10, 1)
        case .clipnote: sample = (33, 30, 2)
        case .foldmap: sample = (27, 8, 0)
        case .seed: sample = (30, 15, 1)
        case .notice: sample = (44, 20, 0)
        case .upgrade: sample = (40, 36, 0)
        case .reminder: sample = (50, 22, 0)
        case .backup: sample = (20, 53, 1)
        case .mcpRobot: sample = (39, 44, 0)
        }
        let scale = Int(image.scale)
        let rect = CGRect(x: CGFloat(sample.x * scale + scale / 2), y: CGFloat(sample.y * scale + scale / 2), width: 1, height: 1)
        let pixel = try XCTUnwrap(image.cgImage?.cropping(to: rect))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return try withExtendedLifetime(context) {
            let bytes = try XCTUnwrap(context.data)
            // The approved robot has subtle per-channel palette changes (maximum 14).
            // Its stable almost-opaque pixel differs by 31 across RGB combined at every scale.
            if art == .mcpRobot {
                return (0..<3).reduce(0) { $0 + Int(bytes.load(fromByteOffset: $1, as: UInt8.self)) }
            }
            return Int(bytes.load(fromByteOffset: sample.channel, as: UInt8.self))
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
            let light = try appearanceSample(XCTUnwrap(view.image), for: art)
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
            let dark = try appearanceSample(XCTUnwrap(view.image), for: art)
            XCTAssertGreaterThan(art == .search || art == .clipnote ? light - dark : dark - light, 20, art.rawValue)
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
