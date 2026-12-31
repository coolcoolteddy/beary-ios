import XCTest
import UIKit
import ImageIO
import UniformTypeIdentifiers

final class BearyCameraPayloadTests: XCTestCase {
    private func fixture(gps: Bool = false) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2000, height: 200), format: format).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2000, height: 200))
        }
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: 6]
        if gps {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 0.0, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 0.0, kCGImagePropertyGPSLongitudeRef: "E"
            ] as [CFString: Any]
        }
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return bytes as Data
    }

    func testOriginalBytesAndOrientedBoundedPreview() throws {
        let bytes = try fixture()
        let capture = try XCTUnwrap(BearyCameraPayload.prepare(bytes))
        XCTAssertEqual(capture.data, bytes)
        XCTAssertEqual(capture.preview.size.height, 1600)
        XCTAssertLessThan(capture.preview.size.width, capture.preview.size.height)
        XCTAssertNil(BearyCameraPayload.prepare(Data([0, 1, 2])))
    }

    func testReviewSurvivesDuplicateInactiveEventsWithoutExposingPixels() throws {
        var review = BearyCameraReview()
        let value = try XCTUnwrap(BearyCameraPayload.prepare(fixture()))
        review.receive(value)
        XCTAssertTrue(review.suspend(valid: true))
        XCTAssertTrue(review.suspend(valid: true))
        XCTAssertNil(review.visible)
        // A crop callback may arrive before the scene returns.
        review.receive(value)
        XCTAssertNil(review.visible)
        XCTAssertTrue(review.resume(authorized: true))
        XCTAssertEqual(review.visible?.data, value.data)
        XCTAssertTrue(review.visible?.preview === value.preview)
        // Resign followed by actual background entry, then repeated activation.
        XCTAssertTrue(review.suspend(valid: true))
        XCTAssertTrue(review.suspend(valid: true))
        XCTAssertNil(review.visible)
        XCTAssertTrue(review.resume(authorized: true))
        XCTAssertTrue(review.resume(authorized: true))
        XCTAssertEqual(review.visible?.data, value.data)
    }

    func testInvalidReviewCannotReturnOnLaterActivation() throws {
        var review = BearyCameraReview()
        XCTAssertFalse(review.suspend(valid: true))
        let value = try XCTUnwrap(BearyCameraPayload.prepare(fixture()))
        review.receive(value)
        XCTAssertFalse(review.suspend(valid: false))
        XCTAssertNil(review.photo)
        review.receive(value)
        XCTAssertTrue(review.suspend(valid: true))
        XCTAssertFalse(review.resume(authorized: false))
        XCTAssertNil(review.photo)
        XCTAssertFalse(review.resume(authorized: true))
        XCTAssertNil(review.visible)
    }

    func testSyntheticCoordinatesRemoved() throws {
        func tags(_ data: Data) throws -> [CFString: Any] {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        }
        let bytes = try fixture(gps: true)
        XCTAssertNotNil(try tags(bytes)[kCGImagePropertyGPSDictionary])
        let clean = try XCTUnwrap(BearyCameraPayload.prepare(bytes))
        XCTAssertNil(try tags(clean.data)[kCGImagePropertyGPSDictionary])
    }

    func testDragNeedsTravelEntryAndReleaseInside() {
        let bin = CGRect(x: 0, y: 200, width: 320, height: 60)
        let hit = CGPoint(x: 60, y: 230)
        let out = CGPoint(x: 60, y: 180)
        var intent = BearyDropIntent(start: CGPoint(x: 20, y: 90))
        intent.update(CGPoint(x: 200, y: 95), in: bin)
        XCTAssertFalse(intent.vertical)
        XCTAssertFalse(intent.canRemove(at: hit, in: bin))
        intent.update(hit, in: bin)
        XCTAssertTrue(intent.canRemove(at: hit, in: bin))
        XCTAssertFalse(intent.canRemove(at: out, in: bin))
        intent.update(out, in: bin)
        XCTAssertFalse(intent.canRemove(at: hit, in: bin))
        var overlap = BearyDropIntent(start: hit)
        overlap.update(hit, in: bin)
        XCTAssertFalse(overlap.canRemove(at: hit, in: bin))
    }
}
