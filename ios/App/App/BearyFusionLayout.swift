import UIKit

/// TextKit 1 display only. The attachment lives beside the glyph cache, never in
/// NSTextStorage. Native undo, dictation, annotations and realtime offsets therefore
/// continue to address the original UTF-16 string, even mid-animation.
final class BearyFusionLayout: NSLayoutManager, NSLayoutManagerDelegate {
    typealias Run = BearyFusionRun
    private(set) var runs: [Run] = []
    private var cache = [String: NSTextAttachment]()
    private var starts: [Int: NSTextAttachment] = [:]
    private var hidden = IndexSet()
    private var side: CGFloat = 0
    private var dark = false
    @MainActor private(set) var art: FusionArt?

    @MainActor static func makeView<T: UITextView>(_ create: (NSTextContainer) -> T) -> T {
        _ = FusionArt.motionLoad
        let storage = NSTextStorage()
        let layout = BearyFusionLayout()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: .zero)
        layout.addTextContainer(container)
        let view = withExtendedLifetime(storage) { create(container) }
        layout.delegate = layout
        return view
    }

    @MainActor static func size(_ font: UIFont) -> CGFloat {
        (font.pointSize * 24 / 17).rounded()
    }

    @MainActor private static let renderers: NSCache<NSString, FusionArt> = {
        let cache = NSCache<NSString, FusionArt>()
        cache.countLimit = 4
        return cache
    }()
    @MainActor private static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 192
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    @MainActor private static func renderer(width: CGFloat, dark: Bool) -> FusionArt {
        _ = FusionArt.motionLoad
        let key = "\(width)-\(dark)" as NSString
        if let cached = renderers.object(forKey: key) { return cached }
        let art = FusionArt(size: width, dark: dark)
        renderers.setObject(art, forKey: key)
        return art
    }

    // An empty or fully transparent render must never hide a source grapheme.
    // Check only on a cache miss, at a bounded resolution independent of font size.
    @MainActor static func visible(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else { return false }
        var rgba = [UInt8](repeating: 0, count: 16 * 16 * 4)
        return rgba.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            guard let context = CGContext(data: bytes.baseAddress, width: 16, height: 16,
                                          bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            return stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] != 0 }
        }
    }

    @MainActor private static func attachment(_ run: Run, art: FusionArt, font: UIFont, dark: Bool) -> NSTextAttachment? {
        let key = "\(size(font))-\(dark)-\(run.kind.rawValue)-\(run.count)-\(run.slice)-\(run.pair ?? -1)" as NSString
        let image: UIImage
        if let cached = images.object(forKey: key) {
            image = cached
        } else {
            image = run.pair.map { art.pairImage($0) }
                ?? art.image(run.kind, from: 0, to: run.count, progress: 1, sliceIndex: run.slice)
            guard visible(image), let cg = image.cgImage else { return nil }
            images.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        }
        let item = NSTextAttachment()
        let width = size(font)
        item.bounds = CGRect(x: 0, y: (font.capHeight - width) / 2, width: width, height: width)
        item.image = image
        return item
    }

    /// Nonselectable feed labels may use real attachments on a disposable display copy.
    @MainActor static func label(_ source: NSAttributedString, font: UIFont, dark: Bool) -> NSAttributedString {
        let items = Run.resolved(Run.units(source.string))
        guard !items.isEmpty else { return source }
        let art = renderer(width: size(font), dark: dark)
        let result = NSMutableAttributedString(attributedString: source)
        let raw = source.string as NSString
        result.beginEditing()
        for run in items.reversed() {
            guard let item = attachment(run, art: art, font: font, dark: dark) else { continue }
            item.accessibilityLabel = raw.substring(with: run.range)
            let value = NSMutableAttributedString(attachment: item)
            value.addAttributes(source.attributes(at: run.range.location, effectiveRange: nil),
                                range: NSRange(location: 0, length: 1))
            result.replaceCharacters(in: run.range, with: value)
        }
        result.endEditing()
        return result
    }

    @MainActor func display(_ items: [Run], font: UIFont, dark: Bool) {
        guard let storage = textStorage else { return }
        let width = Self.size(font)
        guard runs != items || side != width || dark != self.dark else { return }
        let old = runs
        if side != width || self.dark != dark {
            side = width
            self.dark = dark
            art = nil
            cache.removeAll()
        }
        starts.removeAll(keepingCapacity: true)
        hidden.removeAll()
        runs.removeAll(keepingCapacity: true)
        if !items.isEmpty {
            if art == nil { art = Self.renderer(width: width, dark: dark) }
            if let art {
                for run in items where NSMaxRange(run.range) <= storage.length {
                    let key = "\(run.kind.rawValue)-\(run.count)-\(run.slice)-\(run.pair ?? -1)"
                    guard let item = cache[key] ?? Self.attachment(run, art: art, font: font, dark: dark) else { continue }
                    cache[key] = item
                    starts[run.range.location] = item
                    hidden.insert(integersIn: (run.range.location + 1)..<NSMaxRange(run.range))
                    runs.append(run)
                }
            }
        }
        guard !old.isEmpty || !runs.isEmpty, storage.length > 0 else { return }
        let all = NSRange(location: 0, length: storage.length)
        invalidateGlyphs(forCharacterRange: all, changeInLength: 0, actualCharacterRange: nil)
        invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
        invalidateDisplay(forCharacterRange: all)
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes indexes: UnsafePointer<Int>, font: UIFont,
                       forGlyphRange range: NSRange) -> Int {
        guard !starts.isEmpty else { return 0 }
        var properties = Array(UnsafeBufferPointer(start: props, count: range.length))
        var changed = false
        for i in properties.indices {
            let index = indexes[i]
            if starts[index] != nil {
                properties[i] = (i > 0 && indexes[i - 1] == index) ? .null : .controlCharacter
            } else if hidden.contains(index) {
                properties[i] = .null
            } else { continue }
            changed = true
        }
        guard changed else { return 0 }
        layoutManager.setGlyphs(glyphs, properties: properties, characterIndexes: indexes,
                                font: font, forGlyphRange: range)
        return range.length
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
        starts[index] == nil ? action : .whitespace
    }

    func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int,
                       for textContainer: NSTextContainer, proposedLineFragment proposedRect: CGRect,
                       glyphPosition position: CGPoint, characterIndex index: Int) -> CGRect {
        guard let item = starts[index] else { return .zero }
        return CGRect(origin: position, size: item.bounds.size)
    }

    func origin(at glyph: Int, item: NSTextAttachment, offset: CGPoint) -> CGPoint {
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let point = location(forGlyphAt: glyph)
        return CGPoint(x: offset.x + line.minX + point.x,
                       y: offset.y + line.minY + point.y - item.bounds.maxY)
    }

    override func drawGlyphs(forGlyphRange range: NSRange, at point: CGPoint) {
        super.drawGlyphs(forGlyphRange: range, at: point)
        guard !starts.isEmpty else { return }
        for glyph in range.location..<NSMaxRange(range) {
            let index = characterIndexForGlyph(at: glyph)
            guard let item = starts[index], glyphIndexForCharacter(at: index) == glyph else { continue }
            item.image?.draw(at: origin(at: glyph, item: item, offset: point))
        }
    }

    func cell(at index: Int) -> NSTextAttachment? { starts[index] }

    func reserveSlots(for run: Run, previous: Int, cell: NSTextAttachment) {
        let frame = NSTextAttachment()
        frame.bounds = cell.bounds
        frame.bounds.size.width *= CGFloat(1 + run.count - previous)
        setCell(frame, at: run.range.location)
        ensureLayout(forCharacterRange: run.range)
    }

    func setCell(_ item: NSTextAttachment, at index: Int) {
        guard index < (textStorage?.length ?? 0) else { return }
        let resized = starts[index]?.bounds != item.bounds
        starts[index] = item
        let range = NSRange(location: index, length: 1)
        if resized { invalidateLayout(forCharacterRange: range, actualCharacterRange: nil) }
        invalidateDisplay(forCharacterRange: range)
    }
}
