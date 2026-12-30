import SwiftUI

/// An unmodified string, with optional ink. Pass a Dynamic Type scaled em height.
/// Inherits foreground style and uses the caller's font for whole-string fallback.
struct BearyInkNumerals: View {
    let value: String
    let height: CGFloat
    let emphasized: Bool
    @Environment(\.layoutDirection) private var direction
    @Environment(\.dynamicTypeSize) private var size

    init(_ value: String, height: CGFloat, emphasized: Bool = false) {
        self.value = value
        self.height = height
        self.emphasized = emphasized
    }

    struct Run {
        struct Glyph {
            let path: Path
            let origin: CGPoint
            let scale, stroke: CGFloat
        }
        let glyphs: [Glyph]
        let width: CGFloat

        init?(_ value: String, height: CGFloat, emphasized: Bool,
              direction: LayoutDirection, size: DynamicTypeSize) {
            guard direction == .leftToRight, !size.isAccessibilitySize,
                  height.isFinite, height > 0 else { return nil }
            let box = BearyInkNumeralPaths.viewBox
            var result: [Glyph] = []
            var x: CGFloat = 0
            var hasDigit = false
            // Inspect scalars, never localized numbers, grapheme prefixes or normalized strings.
            for scalar in value.unicodeScalars {
                let yen = scalar == "¥"
                guard (!yen || result.isEmpty), let path = BearyInkNumeralPaths.paths[scalar] else { return nil }
                let w = height * (yen ? 0.43 : 0.625)
                let h = height * (yen ? 0.59 : 0.86)
                let scale = min(w / box.width, h / box.height)
                let origin = CGPoint(x: x + w / 2 - box.midX * scale,
                                     y: height / 2 - box.midY * scale + (yen ? 0.125 * height : 0))
                result.append(Glyph(path: path, origin: origin, scale: scale,
                                    stroke: yen ? 11.5 : (emphasized ? 12.6 : 10.8)))
                x += w + 1 + (yen ? 2 : 0)
                if !yen { hasDigit = true }
            }
            guard hasDigit else { return nil }
            glyphs = result
            width = x - 1
        }
    }

    private var fallback: some View {
        Text(verbatim: value).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        if let run = Run(value, height: height, emphasized: emphasized, direction: direction, size: size) {
            ViewThatFits(in: .horizontal) {
                Canvas { context, _ in
                    for glyph in run.glyphs {
                        var pen = context
                        pen.translateBy(x: glyph.origin.x, y: glyph.origin.y)
                        pen.scaleBy(x: glyph.scale, y: glyph.scale)
                        pen.stroke(glyph.path, with: .foreground,
                                   style: StrokeStyle(lineWidth: glyph.stroke, lineCap: .round, lineJoin: .round))
                    }
                }
                .frame(width: run.width, height: height)
                fallback
            }
        } else {
            fallback
        }
    }

    var body: some View {
        content.accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: value))
    }
}
