import Foundation
import XCTest

final class BearyImportSegmentSourceTests: XCTestCase {
    private typealias Span = BearyImportSegmentSource.Span
    private let zone = TimeZone(secondsFromGMT: 0)!

    func testCompleteOrderedNonoverlappingRangesAllowOnlyBlankGaps() {
        let lines = ["2026-01-02", "first", "", "2026-01-03", "second", " "]
        let first = Span(startLine: 1, endLine: 2)
        let second = Span(startLine: 4, endLine: 5)
        XCTAssertEqual(BearyImportSegmentSource.validatedRanges(lines: lines,
            spans: [first, second], visibleLineCount: lines.count), [0..<2, 3..<5])
        XCTAssertNil(BearyImportSegmentSource.validatedRanges(lines: lines,
            spans: [first], visibleLineCount: lines.count))
        XCTAssertNil(BearyImportSegmentSource.validatedRanges(lines: lines,
            spans: [first, second], visibleLineCount: 5))
        XCTAssertNil(BearyImportSegmentSource.validatedRanges(lines: lines,
            spans: [second, first], visibleLineCount: lines.count))
        XCTAssertNil(BearyImportSegmentSource.validatedRanges(lines: lines,
            spans: [first, Span(startLine: 2, endLine: 5)], visibleLineCount: lines.count))
        XCTAssertNil(BearyImportSegmentSource.validatedRanges(lines: lines,
            spans: [Span(startLine: 1, endLine: 1), second], visibleLineCount: lines.count))
        XCTAssertNil(BearyImportSegmentSource.validatedRanges(lines: lines,
            spans: [Span(startLine: 0, endLine: 5)], visibleLineCount: lines.count))
        XCTAssertNil(BearyImportSegmentSource.validatedRanges(lines: lines,
            spans: [Span(startLine: Int.max, endLine: Int.max)], visibleLineCount: lines.count))
    }

    func testCoordinateParsingNeverCoercesModelValues() {
        XCTAssertEqual(BearyImportSegmentSource.exactPositiveIndex(NSNumber(value: 5)), 5)
        XCTAssertEqual(BearyImportSegmentSource.exactPositiveIndex(NSNumber(value: 5.0)), 5)
        for invalid in [NSNumber(value: true), NSNumber(value: false), NSNumber(value: 1.5),
                             NSNumber(value: 0), NSNumber(value: -1), NSNumber(value: Double.infinity),
                             NSNumber(value: Double.nan), NSNumber(value: Double(Int.max) * 2), "5"] as [Any] {
            XCTAssertNil(BearyImportSegmentSource.exactPositiveIndex(invalid))
        }
        XCTAssertNil(BearyImportSegmentSource.exactPositiveIndex(nil))
    }

    private func build(_ lines: [String], dateRole: String = "heading", titleRole: String? = "heading",
                       bodyRole: String = "body-line", tagsRole: String? = nil,
                       locationRole: String? = nil, timeZone: TimeZone? = nil) -> BearyImportSegmentSource.LocalDraft? {
        BearyImportSegmentSource.buildChunk(lines: lines, dateRole: dateRole, titleRole: titleRole,
            bodyRole: bodyRole, tagsRole: tagsRole, locationRole: locationRole,
            timeZone: timeZone ?? zone, maxTagLength: 20)
    }

    func testFinalBuilderOutputUsesOnlyOriginalValuesAndEachMappedRole() throws {
        let lines = ["# 2026-02-03 21:30 original title", "original body", "another line", "#one #two", "location: original place"]
        let fields = try XCTUnwrap(build(lines, tagsRole: "tag-line", locationRole: "location-line"))
        XCTAssertEqual(fields.title, "original title")
        XCTAssertEqual(fields.content, "original body\nanother line")
        XCTAssertEqual(fields.tags, ["one", "two"])
        XCTAssertEqual(fields.locationName, "original place")
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-02-03T21:30:00Z"))
        XCTAssertEqual(fields.createdAtMs, Int(date.timeIntervalSince1970 * 1000))
        XCTAssertNil(build(["# original title", "original body"]))
        XCTAssertNil(build(["# 2026-02-31 original title", "original body"]))
        XCTAssertNil(build(["# 2026-02-03 original title", "body", "# 2026-02-04 second", "body"]))
        XCTAssertNil(build(["2026-02-03", "2026-02-03", "body"], dateRole: "date-line", titleRole: nil))
        XCTAssertNil(build(lines, dateRole: "invented-role", tagsRole: "tag-line", locationRole: "location-line"))
    }

    func testYearContextComesOnlyFromPurePrecedingOriginalStructure() throws {
        let fields = try XCTUnwrap(build(["# 2026\u{5E74}", "# 2\u{6708}", "02/03", "original body"],
            dateRole: "date-line", titleRole: nil))
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-02-03T12:00:00Z"))
        XCTAssertEqual(fields.createdAtMs, Int(date.timeIntervalSince1970 * 1000))
        XCTAssertEqual(fields.content, "original body")
        XCTAssertNil(build(["02/03", "original body", "# 2026\u{5E74}"], dateRole: "date-line", titleRole: nil))
        XCTAssertNil(build(["# 2026\u{5E74}", "02/03"], dateRole: "date-line", titleRole: nil))
        XCTAssertNil(build(["# 2026\u{5E74} secret prefix", "02/03", "original body"], dateRole: "date-line", titleRole: nil))
        XCTAssertNil(build(["# 2026\u{5E74}", "# 3\u{6708}", "02/03", "original body"], dateRole: "date-line", titleRole: nil))
        XCTAssertNil(build(["# 2026-02-03", "original prose", "> quote"], titleRole: nil, bodyRole: "quote-line"))
    }

    func testCompleteCoordinateCoverageCannotMovePreAnchorTailToNextDate() throws {
        let lines = ["# 2026-01-01", "first", "tail of first", "# 2026-01-02", "second"]
        let badRanges = try XCTUnwrap(BearyImportSegmentSource.validatedRanges(lines: lines,
            spans: [Span(startLine: 1, endLine: 2), Span(startLine: 3, endLine: 5)], visibleLineCount: lines.count))
        XCTAssertNotNil(build(Array(lines[badRanges[0]])))
        XCTAssertNil(build(Array(lines[badRanges[1]])))
        let correct = try XCTUnwrap(BearyImportSegmentSource.validatedRanges(lines: lines,
            spans: [Span(startLine: 1, endLine: 3), Span(startLine: 4, endLine: 5)], visibleLineCount: lines.count))
        XCTAssertEqual(build(Array(lines[correct[0]]))?.content, "first\ntail of first")
        XCTAssertEqual(build(Array(lines[correct[1]]))?.content, "second")
    }

    func testAmbiguousUnmappedAndRepeatedSubstantiveLinesRequireManualMapping() {
        XCTAssertNil(build(["# 2026-02-03 hidden title", "body"], titleRole: nil))
        XCTAssertNil(build(["# 2026-02-03 hidden title", "# second title", "body"]))
        XCTAssertNil(build(["# 2026-02-03", "# first title", "# second title", "body"]))
        XCTAssertNil(build(["# 2026-02-03", "# unconsumed heading", "body"], titleRole: nil))
        XCTAssertNil(build(["# 2026-02-03", "body", "#tag"], titleRole: nil))
        XCTAssertNil(build(["# 2026-02-03", "body", "#one", "#two"], tagsRole: "tag-line"))
        XCTAssertNil(build(["# 2026-02-03", "body", "tags: ambiguous words"], tagsRole: "tag-line"))
        XCTAssertEqual(build(["# 2026-02-03", "body", "tags: one, two"], tagsRole: "tag-line")?.tags, ["one", "two"])
        XCTAssertNil(build(["# 2026-02-03", "body", "location: first", "location: second"], locationRole: "location-line"))
        XCTAssertNil(build(["# 2026-02-03", "body", "time: 08:02 secret tail"]))
        XCTAssertNil(build(["# 2026-02-03 08:02", "time: 08:03", "body"]))
        XCTAssertNil(build(["# 2026-02-03 08:02:17", "body"]))
        XCTAssertNil(build(["# 2026-02-03", "body", "> unconsumed quote"]))
        XCTAssertNil(build(["2026-02-03", "body"], dateRole: "heading"))
        XCTAssertNil(build(["# 2026-02-03", "body"], dateRole: "date-line"))
        XCTAssertNil(build(["# 2026-12-011", "body"]))
        XCTAssertEqual(build(["# 2026-02-03", "# source title", "body"])?.title, "source title")
    }

    func testOnlyMarkedStructuralDividersCanPrecedeDateAnchor() throws {
        for numericLine in ["2026", "- 2026", "* 2026", "2026\u{5E74}", "2026-02"] {
            XCTAssertNil(build([numericLine, "# 2026-02-03", "body"]), numericLine)
            let draft = try XCTUnwrap(build(["# 2026-02-03", numericLine, "body"]), numericLine)
            XCTAssertEqual(draft.content, numericLine + "\nbody", numericLine)
        }
        let draft = try XCTUnwrap(build(["# 2026", "# 2\u{6708}", "02/03", "body"],
            dateRole: "date-line", titleRole: nil))
        XCTAssertEqual(draft.content, "body")
    }

    func testOnlySourceHeadingBeforeBodyCanBecomeTitle() {
        XCTAssertNil(build(["# 2026-02-03", "body before", "# late heading", "body after"]))
        XCTAssertNil(build(["# 2026-02-03", "body before", "# ending heading"]))
        let draft = build(["# 2026-02-03", "# opening title", "body"])
        XCTAssertEqual(draft?.title, "opening title")
        XCTAssertEqual(draft?.content, "body")
    }

    func testExplicitSourceZoneCannotBeRelabeledAsTitle() {
        for zoneText in ["+0800", "+08:00", "-05:30", "Z", "UTC", "GMT+08:00"] {
            for dateLine in ["# 2026-02-03 08:02 " + zoneText,
                             "# 2026-02-03T08:02:00" + zoneText,
                             "# 2026-02-03 " + zoneText + " source title"] {
                XCTAssertNil(build([dateLine, "body"]), dateLine)
            }
        }
        XCTAssertEqual(build(["# 2026-02-03 08:02 source title", "body"])?.title, "source title")
    }

}
