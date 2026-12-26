import XCTest
import UIKit

final class BearyFusionTests: XCTestCase {
    typealias Run = BearyFusionRun

    func testCatalogCapsDurationsAndOverflow() {
        let input = "🌹❤️🍕❄️💌🌷🍓🎈🌻☁️🎁🕯️🌙⭐☀️🌧️🎂🍒☕🎆💔🌿🍀🍡"
        let ms = [680,600,680,780,600,680,610,680,660,740,720,700,
                  740,660,720,780,760,730,760,900,760,710,680,650]
        XCTAssertEqual(Run.kinds.map(\.rawValue), input.map { String($0) })
        for (index, kind) in Run.kinds.enumerated() {
            let cap = index == 2 ? 8 : ([0, 7].contains(index) ? 5 : 3)
            XCTAssertEqual(kind.limit, cap)
            XCTAssertEqual(Int((kind.duration * 1000).rounded()), ms[index])
            let text = String(repeating: kind.rawValue, count: 2 * cap + 1)
            let singles = Run.units(text)
            XCTAssertEqual(singles.count, 2 * cap + 1)
            let result = Run.settled(singles, before: text.utf16.count)
            XCTAssertEqual(result.map(\.count), [cap, cap, 1])
            XCTAssertEqual(result, Run.resolved(singles))
        }
    }

    func testBothOrdersAndFirstMatchWins() throws {
        let cases = ["☀️☁", "☁️☀", "🌙⭐️", "⭐🌙", "☁🌧️", "🌧☁️", "💌❤", "❤️💌"]
        for (code, text) in cases.enumerated() {
            let group = try XCTUnwrap(Run.resolved(Run.units(text)).first)
            XCTAssertEqual(group.pair, code)
            XCTAssertEqual(group.duration, [0.76, 0.84, 0.80, 0.80][code / 2])
            XCTAssertEqual(group.range, NSRange(location: 0, length: text.utf16.count))
        }
        XCTAssertEqual(Run.resolved(Run.units("☀☁🌧")).map(\.pair), [0, nil])
        XCTAssertEqual(Run.resolved(Run.units("☁☁🌧")).map(\.count), [2, 1])
        let locked = Run.resolved(Run.units("☁🌧"))
        var shifted = try XCTUnwrap(locked.first)
        shifted.range.location += 1
        XCTAssertEqual(Run.resolved(Run.units("☀☁🌧", preserving: [shifted])).map(\.pair), [nil, 4])
        XCTAssertEqual(Run.resolved(Run.units("🌹 🌹\n🌹a🌹")).map(\.count), [1, 1, 1, 1])
    }

    func testUTF16SelectionEditAndUntrustedOffsets() throws {
        let prefix = "\u{4E2D}e\u{301}👩🏽‍💻🇨🇳"
        let text = prefix + "❤❤️" + "❤︎" // text selector stays outside the group
        let start = prefix.utf16.count
        let pair = NSRange(location: start, length: 3)
        let groups = Run.resolved(Run.units(text))
        XCTAssertEqual(groups.map(\.range), [pair])
        XCTAssertEqual(Run.expanded(NSRange(location: start + 1, length: 0), in: groups),
                       NSRange(location: start + 3, length: 0))
        XCTAssertEqual(Run.expanded(NSRange(location: start, length: 1), in: groups), pair)
        let invalid = [NSRange(location: -1, length: 2), NSRange(location: Int.max, length: 3),
                       NSRange(location: start, length: Int.max), NSRange(location: start, length: 2)]
        XCTAssertEqual(Run.validated(invalid + [pair, pair], in: text), groups)
        let moved = Run.afterEdit(groups, range: NSRange(location: 0, length: 2), delta: 2)
        XCTAssertEqual(moved.first?.range.location, start + 2)
        XCTAssertTrue(Run.afterEdit(groups, range: NSRange(location: start, length: 0), delta: -1).isEmpty)
        XCTAssertTrue(Run.units("❤️‍🔥👩‍❤️‍👩").isEmpty)
    }

    @MainActor func testTextKitStorageAndBackspaceBoundaries() async throws {
        let view = BearyFusionLayout.makeView { UITextView(frame: CGRect(x: 0, y: 0, width: 320, height: 160),
                                                           textContainer: $0) }
        let layout = try XCTUnwrap(view.layoutManager as? BearyFusionLayout)
        let fusion = BearyBodyFusion(view: view)
        let font = BearyDynamicType.diaryBodyFont().withSize(17)
        let raw = "\u{4E2D}\u{6587}🌹🌹❤❤️"
        view.text = raw
        view.selectedRange = NSRange(location: raw.utf16.count, length: 0)
        fusion.changed(font: font, composing: false)
        XCTAssertEqual(layout.runs.map(\.count), [1, 1, 1, 1])
        XCTAssertNil(fusion.deletion(at: raw.utf16.count))
        fusion.restore(font: font)
        layout.ensureLayout(for: view.textContainer)
        XCTAssertEqual(layout.runs.map(\.count), [2, 2])
        XCTAssertEqual(layout.cell(at: 2)?.bounds.width, 24)
        XCTAssertEqual(fusion.deletion(at: 6), NSRange(location: 2, length: 4))
        XCTAssertEqual(fusion.deletion(at: 9), NSRange(location: 6, length: 3))
        XCTAssertNil(view.textStorage.attribute(.attachment, at: 2, effectiveRange: nil))
        XCTAssertEqual(Array(view.textStorage.string.utf16), Array(raw.utf16))
        fusion.changed(font: font, composing: true)
        XCTAssertTrue(layout.runs.isEmpty)
        XCTAssertEqual(Array(view.textStorage.string.utf16), Array(raw.utf16))
        fusion.restore(font: font)
        view.selectedRange = NSRange(location: 4, length: 0)
        fusion.selectionChanged()
        XCTAssertEqual(view.selectedRange.location, 6)
        fusion.cancel()
        XCTAssertEqual(Array(view.textStorage.string.utf16), Array(raw.utf16))
    }

    @MainActor func testDeletionRequiresCurrentPermitEvenWithRestoredGroup() throws {
        let view = BearyFusionLayout.makeView { UITextView(frame: .zero, textContainer: $0) }
        let layout = try XCTUnwrap(view.layoutManager as? BearyFusionLayout)
        let fusion = BearyBodyFusion(view: view)
        let font = BearyDynamicType.diaryBodyFont()
        let raw = "🌹🌹"
        var permitted = true
        fusion.permitted = { permitted }
        view.text = raw
        fusion.restore(font: font)
        view.selectedRange = NSRange(location: raw.utf16.count, length: 0)
        XCTAssertEqual(layout.runs.map(\.count), [2])
        XCTAssertEqual(fusion.deletion(at: raw.utf16.count), NSRange(location: 0, length: 4))

        permitted = false
        fusion.cancel()
        XCTAssertEqual(layout.runs.map(\.count), [2])
        XCTAssertNil(fusion.deletion(at: raw.utf16.count))
        XCTAssertEqual(Array(view.textStorage.string.utf16), Array(raw.utf16))
        fusion.restore(font: font)
        XCTAssertNil(fusion.deletion(at: raw.utf16.count))
        // No synthetic group range is handed to UIKit after revocation.
        view.deleteBackward()
        XCTAssertEqual(Array(view.textStorage.string.utf16), Array(raw.dropLast().utf16))

        view.text = raw
        fusion.restore(font: font)
        permitted = true
        XCTAssertEqual(fusion.deletion(at: raw.utf16.count), NSRange(location: 0, length: 4))
    }

    @MainActor func testInvalidDataOrImageNeverHidesOrGroupsSource() throws {
        XCTAssertTrue(FusionArt.decodeMotion(Data()).isEmpty)
        XCTAssertTrue(FusionArt.decodeMotion(Data(repeating: 0, count: 3_314_095)).isEmpty)
        XCTAssertFalse(BearyFusionLayout.visible(UIImage()))
        let clear = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { _ in }
        XCTAssertFalse(BearyFusionLayout.visible(clear))
        let view = BearyFusionLayout.makeView { UITextView(frame: .zero, textContainer: $0) }
        let layout = try XCTUnwrap(view.layoutManager as? BearyFusionLayout)
        let font = BearyDynamicType.diaryBodyFont()
        let fusion = BearyBodyFusion(view: view)
        for raw in ["☁️☀", "🎈🎈🎈🎈🎈"] {
            view.text = raw
            var invalid = try XCTUnwrap(Run.resolved(Run.units(raw)).first)
            if invalid.pair != nil { invalid.pair = 99 } else { invalid.count = 6 }
            layout.display([invalid], font: font, dark: false)
            XCTAssertNil(layout.cell(at: 0))
            XCTAssertTrue(layout.runs.isEmpty)
            XCTAssertNil(fusion.deletion(at: raw.utf16.count))
            XCTAssertEqual(Array(view.textStorage.string.utf16), Array(raw.utf16))
            view.selectedRange = NSRange(location: raw.utf16.count, length: 0)
            view.deleteBackward()
            XCTAssertEqual(Array(view.textStorage.string.utf16), Array(raw.dropLast().utf16))
        }
    }

    @MainActor func testLiteralObjectCharacterAndAccessibilityPreserveExactScalars() throws {
        let font = BearyDynamicType.diaryBodyFont()
        let raw = "\u{FFFC}❤❤️❤\u{FE0E}"
        let source = NSAttributedString(string: raw)
        let label = BearyFusionLayout.label(source, font: font, dark: false)
        let item = try XCTUnwrap(label.attribute(.attachment, at: 1, effectiveRange: nil) as? NSTextAttachment)
        XCTAssertEqual(Array((item.accessibilityLabel ?? "").utf16), Array("❤❤️".utf16))
        XCTAssertEqual(Array(source.string.utf16), Array(raw.utf16))
        XCTAssertNil(source.attribute(.attachment, at: 0, effectiveRange: nil))
        let view = BearyFusionLayout.makeView { UITextView(frame: .zero, textContainer: $0) }
        let fusion = BearyBodyFusion(view: view)
        view.attributedText = source
        fusion.restore(font: font)
        XCTAssertEqual(fusion.deletion(at: 4), NSRange(location: 1, length: 3))
        XCTAssertEqual(Array(view.textStorage.string.utf16), Array(raw.utf16))
    }

    @MainActor func testNeighbourAttachmentPositionDuringOriginalRoseFrames() throws {
        let view = BearyFusionLayout.makeView { UITextView(frame: CGRect(x: 0, y: 0, width: 320, height: 120),
                                                           textContainer: $0) }
        let layout = try XCTUnwrap(view.layoutManager as? BearyFusionLayout)
        let font = BearyDynamicType.diaryBodyFont().withSize(17)
        let text = NSMutableAttributedString(string: "🌹🌹", attributes: [.font: font])
        let neighbour = NSTextAttachment()
        neighbour.bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        text.append(NSAttributedString(attachment: neighbour))
        view.attributedText = text
        layout.display(Run.resolved(Run.units(text.string)), font: font, dark: false)
        let group = try XCTUnwrap(layout.runs.first)
        let finalCell = try XCTUnwrap(layout.cell(at: 0))
        let art = try XCTUnwrap(layout.art)
        layout.reserveSlots(for: group, previous: 1, cell: finalCell)
        let frame = try XCTUnwrap(layout.cell(at: 0))
        XCTAssertEqual(frame.bounds.width, 48)
        func position() -> CGPoint {
            layout.ensureLayout(for: view.textContainer)
            return layout.origin(at: layout.glyphIndexForCharacter(at: 4), item: neighbour, offset: .zero)
        }
        let initial = position()
        for t: CGFloat in [0, 0.25, 0.5, 0.75, 0.99] {
            frame.image = art.image(.rose, from: 1, to: 2, progress: t, inline: true)
            layout.invalidateDisplay(forCharacterRange: group.range)
            XCTAssertEqual(position(), initial)
            XCTAssertEqual(frame.bounds.width, 48)
        }
        layout.setCell(finalCell, at: 0)
        XCTAssertEqual(layout.cell(at: 0)?.bounds.width, 24)
        XCTAssertEqual(Array(view.textStorage.string.utf16), Array(text.string.utf16))
    }
}
