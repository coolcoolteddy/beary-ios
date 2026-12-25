import UIKit
import XCTest

final class BearyMemoryPhotoLayoutTests: XCTestCase {
    func testWideImageUsesAspectHeight() {
        let height = BearyMemoryPhotoLayout.displayHeight(
            imageSize: CGSize(width: 400, height: 100), displayWidth: 160)
        XCTAssertEqual(height, 40, accuracy: 0.01)
    }

    func testTallImageCapsAt240() {
        let height = BearyMemoryPhotoLayout.displayHeight(
            imageSize: CGSize(width: 100, height: 400), displayWidth: 160)
        XCTAssertEqual(height, 240, accuracy: 0.01)
        XCTAssertEqual(BearyMemoryPhotoLayout.maxHeight, 240)
    }

    func testUnknownSizeKeepsPlaceholderHeight() {
        XCTAssertEqual(
            BearyMemoryPhotoLayout.displayHeight(imageSize: .zero, displayWidth: 160),
            BearyMemoryPhotoLayout.placeholderHeight)
        XCTAssertEqual(BearyMemoryPhotoLayout.placeholderHeight, 120)
    }

    func testRemoteCallbackHeightUsesLoadedImageSize() {
        let view = UIView()
        let placeholder = BearyMemoryPhotoLayout.replaceHeightConstraint(
            on: view, existing: nil, height: BearyMemoryPhotoLayout.placeholderHeight)
        XCTAssertEqual(placeholder.constant, 120, accuracy: 0.01)

        // Remote load finishes and the callback supplies the real size.
        let loaded = CGSize(width: 320, height: 180)
        let height = BearyMemoryPhotoLayout.displayHeight(imageSize: loaded, displayWidth: 160)
        let updated = BearyMemoryPhotoLayout.replaceHeightConstraint(
            on: view, existing: placeholder, height: height)
        XCTAssertFalse(placeholder.isActive)
        XCTAssertTrue(updated.isActive)
        XCTAssertEqual(updated.constant, 90, accuracy: 0.01)
    }

    func testEntrySwitchRemovesPreviousHeightConstraint() {
        let view = UIView()
        let first = BearyMemoryPhotoLayout.replaceHeightConstraint(on: view, existing: nil, height: 200)
        let second = BearyMemoryPhotoLayout.replaceHeightConstraint(
            on: view, existing: first, height: BearyMemoryPhotoLayout.placeholderHeight)
        XCTAssertFalse(first.isActive)
        XCTAssertTrue(second.isActive)
        let activeHeights = view.constraints.filter {
            $0.firstAttribute == .height && $0.isActive
        }
        XCTAssertEqual(activeHeights.count, 1)
        XCTAssertEqual(activeHeights.first?.constant, BearyMemoryPhotoLayout.placeholderHeight)
    }

    func testMemoryCardUsesFitAndCallbackHeight() throws {
        let random = try source("App/BearyProfileViewControllerRandom.swift")
        XCTAssertTrue(random.contains("onSuccess:"))
        XCTAssertTrue(random.contains("applyMemoryPhotoHeight"))
        XCTAssertTrue(random.contains("replaceHeightConstraint"))
        XCTAssertTrue(random.contains("randomPhotoKeys"))
        let modules = try source("App/BearyProfileViewControllerModules.swift")
        XCTAssertTrue(modules.contains("BearyMemoryPhotoLayout.placeholderHeight"))
        XCTAssertFalse(modules.contains("equalToConstant: 120"))
        let profile = try source("App/BearyProfileViewController.swift")
        guard let start = profile.range(of: "let randomThumbView"),
              let end = profile.range(of: "let randomContentStack") else {
            return XCTFail("missing memory photo views")
        }
        let section = String(profile[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(section.contains("scaleAspectFit"))
        XCTAssertFalse(section.contains("scaleAspectFill"))
    }

    private func source(_ relative: String) throws -> String {
        let url = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relative)
        return try String(contentsOf: url, encoding: .utf8)
    }
}
