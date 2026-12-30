import SwiftUI

/// Original absolute Bézier commands from Numerals/index.html (2026-12-28).
/// Coordinates stay in the approved SVG viewBox, including the -4 x origin.
enum BearyInkNumeralPaths {
    static let viewBox = CGRect(x: -4, y: 0, width: 74, height: 102)
    static let paths: [Unicode.Scalar: Path] = [
        "0": Path { p in
            p.move(to: .init(x: 35, y: 7))
            p.addCurve(to: .init(x: 8, y: 54), control1: .init(x: 13, y: 5), control2: .init(x: 7, y: 29))
            p.addCurve(to: .init(x: 34, y: 94), control1: .init(x: 9, y: 81), control2: .init(x: 17, y: 95))
            p.addCurve(to: .init(x: 59, y: 46), control1: .init(x: 54, y: 93), control2: .init(x: 60, y: 71))
            p.addCurve(to: .init(x: 35, y: 7), control1: .init(x: 58, y: 22), control2: .init(x: 51, y: 8))
            p.closeSubpath()
        },
        "1": Path { p in
            p.move(to: .init(x: 12, y: 26))
            p.addQuadCurve(to: .init(x: 35, y: 7), control: .init(x: 25, y: 18))
            p.addQuadCurve(to: .init(x: 36, y: 93), control: .init(x: 37, y: 46))
            p.move(to: .init(x: 15, y: 94))
            p.addQuadCurve(to: .init(x: 55, y: 94), control: .init(x: 34, y: 93))
        },
        "2": Path { p in
            p.move(to: .init(x: 9, y: 26))
            p.addCurve(to: .init(x: 56, y: 24), control1: .init(x: 13, y: 1), control2: .init(x: 53, y: 0))
            p.addCurve(to: .init(x: 9, y: 88), control1: .init(x: 60, y: 47), control2: .init(x: 24, y: 62))
            p.addQuadCurve(to: .init(x: 16, y: 94), control: .init(x: 5, y: 95))
            p.addLine(to: .init(x: 59, y: 93))
        },
        "3": Path { p in
            p.move(to: .init(x: 10, y: 18))
            p.addCurve(to: .init(x: 53, y: 25), control1: .init(x: 20, y: 2), control2: .init(x: 54, y: 3))
            p.addQuadCurve(to: .init(x: 29, y: 47), control: .init(x: 53, y: 43))
            p.addCurve(to: .init(x: 32, y: 94), control1: .init(x: 69, y: 45), control2: .init(x: 66, y: 94))
            p.addQuadCurve(to: .init(x: 8, y: 81), control: .init(x: 15, y: 94))
        },
        "4": Path { p in
            p.move(to: .init(x: 39, y: 8))
            p.addQuadCurve(to: .init(x: 7, y: 64), control: .init(x: 25, y: 28))
            p.addQuadCurve(to: .init(x: 62, y: 63), control: .init(x: 30, y: 66))
            p.move(to: .init(x: 48, y: 27))
            p.addQuadCurve(to: .init(x: 48, y: 94), control: .init(x: 47, y: 58))
        },
        "5": Path { p in
            p.move(to: .init(x: 54, y: 8))
            p.addQuadCurve(to: .init(x: 14, y: 9), control: .init(x: 29, y: 7))
            p.addLine(to: .init(x: 11, y: 45))
            p.addCurve(to: .init(x: 57, y: 64), control1: .init(x: 30, y: 35), control2: .init(x: 56, y: 39))
            p.addCurve(to: .init(x: 8, y: 83), control1: .init(x: 59, y: 94), control2: .init(x: 25, y: 104))
        },
        "6": Path { p in
            p.move(to: .init(x: 51, y: 11))
            p.addCurve(to: .init(x: 8, y: 64), control1: .init(x: 26, y: -4), control2: .init(x: 5, y: 25))
            p.addCurve(to: .init(x: 58, y: 67), control1: .init(x: 10, y: 107), control2: .init(x: 60, y: 102))
            p.addCurve(to: .init(x: 9, y: 58), control1: .init(x: 57, y: 39), control2: .init(x: 23, y: 35))
        },
        "7": Path { p in
            p.move(to: .init(x: 7, y: 10))
            p.addQuadCurve(to: .init(x: 59, y: 9), control: .init(x: 30, y: 6))
            p.addQuadCurve(to: .init(x: 24, y: 94), control: .init(x: 31, y: 54))
        },
        "8": Path { p in
            p.move(to: .init(x: 33, y: 49))
            p.addCurve(to: .init(x: 33, y: 7), control1: .init(x: 1, y: 39), control2: .init(x: 7, y: 7))
            p.addCurve(to: .init(x: 33, y: 49), control1: .init(x: 61, y: 7), control2: .init(x: 63, y: 37))
            p.addCurve(to: .init(x: 34, y: 94), control1: .init(x: -3, y: 62), control2: .init(x: 3, y: 95))
            p.addCurve(to: .init(x: 33, y: 49), control1: .init(x: 65, y: 94), control2: .init(x: 67, y: 62))
            p.closeSubpath()
        },
        "9": Path { p in
            p.move(to: .init(x: 14, y: 89))
            p.addCurve(to: .init(x: 57, y: 39), control1: .init(x: 38, y: 106), control2: .init(x: 61, y: 80))
            p.addCurve(to: .init(x: 8, y: 34), control1: .init(x: 56, y: -4), control2: .init(x: 7, y: -1))
            p.addCurve(to: .init(x: 57, y: 43), control1: .init(x: 9, y: 62), control2: .init(x: 42, y: 66))
        },
        "¥": Path { p in
            p.move(to: .init(x: 7, y: 10))
            p.addLine(to: .init(x: 33, y: 48))
            p.addLine(to: .init(x: 59, y: 9))
            p.move(to: .init(x: 12, y: 50))
            p.addLine(to: .init(x: 54, y: 50))
            p.move(to: .init(x: 12, y: 67))
            p.addLine(to: .init(x: 54, y: 67))
            p.move(to: .init(x: 33, y: 48))
            p.addLine(to: .init(x: 33, y: 93))
        },
    ]
}
