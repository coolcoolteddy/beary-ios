import XCTest
import UIKit

final class BearyEditorIndentationTests: XCTestCase {
    private let fontSize: CGFloat = 16

    private func initial(_ text: String) -> NSMutableAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.4
        let styled = NSMutableAttributedString(string: text, attributes: [.paragraphStyle: paragraph])
        BearyEditorIndentation.apply(to: styled, fontSize: fontSize, enabled: true)
        return styled
    }

    private func assertIncrementalEqualsFull(_ original: String, replacing range: NSRange,
                                             with replacement: String, file: StaticString = #filePath, line: UInt = #line) {
        let incremental = initial(original)
        incremental.replaceCharacters(in: range, with: replacement)
        let full = NSMutableAttributedString(attributedString: incremental)
        let expectedText = incremental.string
        let edited = NSRange(location: range.location, length: (replacement as NSString).length)
        BearyEditorIndentation.apply(to: incremental, fontSize: fontSize, enabled: true, editedRange: edited)
        BearyEditorIndentation.apply(to: full, fontSize: fontSize, enabled: true)
        XCTAssertTrue(incremental.isEqual(to: full), file: file, line: line)
        XCTAssertEqual(incremental.string, expectedText, file: file, line: line)
    }

    func testTypingChangingListPrefixTouchesOnlyEditedLines() {
        let text = "first\nsecond\nthird\nfourth\nfifth"
        let styled = initial(text)
        let original = NSAttributedString(attributedString: styled)
        XCTAssertEqual(BearyEditorIndentation.apply(to: styled, fontSize: fontSize, enabled: true), 0)
        let range = (text as NSString).range(of: "third")
        styled.replaceCharacters(in: NSRange(location: range.location, length: 0), with: "# ")
        let edited = NSRange(location: range.location, length: 2)
        let affected = BearyEditorIndentation.affectedLines(in: styled.string as NSString, editedRange: edited)
        XCTAssertLessThan(affected.length, styled.length)
        BearyEditorIndentation.apply(to: styled, fontSize: fontSize, enabled: true, editedRange: edited)
        let first = (text as NSString).lineRange(for: NSRange(location: 0, length: 0))
        XCTAssertTrue(styled.attributedSubstring(from: first).isEqual(to: original.attributedSubstring(from: first)))
        XCTAssertEqual((styled.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.lineHeightMultiple, 1.4)
        assertIncrementalEqualsFull(text, replacing: NSRange(location: range.location, length: 0), with: "# ")
    }

    func testPasteSplitJoinDeleteAtEndAndUndo() {
        let text = "# heading\nordinary\n- list\nlast"
        let ns = text as NSString
        let middle = ns.range(of: "ordinary")
        assertIncrementalEqualsFull(text, replacing: NSRange(location: middle.location + 3, length: 0),
            with: "\n> quoted\nnew ")
        let newline = ns.range(of: "\n")
        assertIncrementalEqualsFull(text, replacing: newline, with: "")
        assertIncrementalEqualsFull(text, replacing: NSRange(location: ns.length - 1, length: 1), with: "")
        let edited = "# " + text
        assertIncrementalEqualsFull(edited, replacing: NSRange(location: 0, length: 2), with: "")
    }

    func testUTF16EmojiAndBoundaryRangeInvalidation() {
        let text = "first\nemoji \u{1F642} here\nlast"
        let ns = text as NSString
        let emoji = ns.range(of: "\u{1F642}")
        assertIncrementalEqualsFull(text, replacing: emoji, with: "\u{1F680}")
        XCTAssertEqual(BearyEditorIndentation.affectedLines(in: ns,
            editedRange: NSRange(location: NSNotFound, length: 0)), NSRange(location: 0, length: ns.length))
        XCTAssertEqual(BearyEditorIndentation.affectedLines(in: "" as NSString,
            editedRange: NSRange(location: 0, length: 0)), NSRange(location: 0, length: 0))
    }

    private final class StorageObserver: NSObject, NSTextStorageDelegate {
        var tracker = BearyIndentationEdits()
        var characterEdits = 0

        func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions,
                         range editedRange: NSRange, changeInLength delta: Int) {
            guard editedMask.contains(.editedCharacters) else { return }
            characterEdits += 1
            tracker.recordCharacters(in: editedRange)
        }
    }

    func testStorageRebuildCorrectsUntouchedParagraphsBeforeNextSingleEdit() {
        let text = "first\nordinary\n# list\nfourth\nlast"
        let storage = NSTextStorage(attributedString: initial(text))
        let observer = StorageObserver()
        storage.delegate = observer
        observer.tracker.didFormatFull(fontSize: fontSize)
        // Line-height rebuild overwrites the paragraph attributes with a new
        // style while text and selection are logically unchanged.
        let newStyle = NSMutableParagraphStyle()
        newStyle.lineHeightMultiple = 1.6
        let fullRange = NSRange(location: 0, length: storage.length)
        storage.addAttribute(.paragraphStyle, value: newStyle, range: fullRange)
        XCTAssertEqual(observer.characterEdits, 0)
        XCTAssertEqual((storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.firstLineHeadIndent, 0)
        let rebuilt = NSMutableAttributedString(attributedString: storage)
        BearyEditorIndentation.apply(to: rebuilt, fontSize: fontSize, enabled: true)
        storage.setAttributedString(rebuilt)
        // An explicit publication baseline, independent of callback delivery.
        observer.tracker.didFormatFull(fontSize: fontSize)
        let range = (text as NSString).range(of: "fourth")
        storage.replaceCharacters(in: NSRange(location: range.location, length: 0), with: "# ")
        let edited = observer.tracker.consume(fontSize: fontSize)
        XCTAssertNotNil(edited)
        let expected = NSMutableAttributedString(attributedString: storage)
        BearyEditorIndentation.apply(to: expected, fontSize: fontSize, enabled: true)
        BearyEditorIndentation.apply(to: storage, fontSize: fontSize, enabled: true, editedRange: edited)
        XCTAssertTrue(storage.isEqual(to: expected))
        XCTAssertEqual((storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.firstLineHeadIndent, fontSize * 2)
        XCTAssertEqual((storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.lineHeightMultiple, 1.6)
    }

    func testDisabledBaselineCannotAuthorizeEnabledIncrementalPass() {
        var tracker = BearyIndentationEdits()
        tracker.didFormatFull(fontSize: fontSize, enabled: false)
        tracker.recordCharacters(in: NSRange(location: 1, length: 1))
        XCTAssertNil(tracker.consume(fontSize: fontSize))
    }

    func testUnknownOrMultipleEditsAndIMEHaveOneSafeFullFallback() {
        var tracker = BearyIndentationEdits()
        let edit = NSRange(location: 2, length: 1)
        tracker.recordCharacters(in: edit)
        XCTAssertNil(tracker.consume(fontSize: fontSize))
        tracker.recordCharacters(in: edit)
        XCTAssertEqual(tracker.consume(fontSize: fontSize), edit)
        tracker.recordCharacters(in: edit)
        tracker.recordCharacters(in: NSRange(location: 3, length: 1))
        XCTAssertNil(tracker.consume(fontSize: fontSize))
        tracker.recordCharacters(in: edit)
        tracker.requireFullPass()
        XCTAssertNil(tracker.consume(fontSize: fontSize))
        tracker.recordCharacters(in: edit)
        XCTAssertNil(tracker.consume(fontSize: fontSize * 2))
        tracker.recordCharacters(in: edit)
        XCTAssertEqual(tracker.consume(fontSize: fontSize * 2), edit)
        tracker.reset()
        XCTAssertNil(tracker.consume(fontSize: fontSize))
    }
}
