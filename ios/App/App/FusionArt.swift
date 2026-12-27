import UIKit
import CryptoKit

enum Motif: String {
    case broken = "💔", sprig = "🌿", clover = "🍀", dango = "🍡"
    case cake = "🎂", cherry = "🍒", coffee = "☕", firework = "🎆"
    case moon = "🌙", star = "⭐", sun = "☀️", rain = "🌧️"
    case sunflower = "🌻", cloud = "☁️", gift = "🎁", candle = "🕯️"
    case letter = "💌", tulip = "🌷", berry = "🍓", balloon = "🎈"
    case rose = "🌹", heart = "❤️", pizza = "🍕", snow = "❄️"
    var limit: Int { self == .pizza ? 8 : (self == .rose || self == .balloon ? 5 : 3) }
    var duration: Double { if let k = secondIndex { return [0.60,0.68,0.61,0.68,0.66,0.74,0.72,0.70,0.74,0.66,0.72,0.78,0.76,0.73,0.76,0.90,0.76,0.71,0.68,0.65][k] }; return self == .snow ? 0.78 : (self == .heart ? 0.60 : 0.68) }
    func matches(_ c: Character) -> Bool { String(c) == rawValue || (self == .coffee && c == "☕️") || (self == .star && c == "⭐️") || (self == .sun && c == "☀") || (self == .rain && c == "🌧") || (self == .cloud && c == "☁") || (self == .candle && c == "🕯") || (self == .snow && c == "❄") || (self == .heart && c == "❤") }
}

private func ease(_ t: CGFloat) -> CGFloat {
    let u = min(1, max(0, t))
    return u * u * (3 - 2 * u)
}
private func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
private func color(_ hex: Int) -> UIColor {
    UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

@MainActor final class FusionArt {
    private let variants4 = [2,1,0,1]
    private let variants5 = [0,1,1,1]
    private let variants6 = [2,1,0,0]
    private var selected2: [Int] { [1,1,0,1,2,1,1,1] + variants4 + variants5 + variants6 }
    private let static2 = NSCache<NSNumber, UIImage>()
    private let renderer: UIGraphicsImageRenderer
    private let snowDark: Bool
    private let size: CGFloat
    private let ink, paper, shade: UIColor
    init(size: CGFloat, dark: Bool) {
        self.snowDark = dark
        self.size = size
        renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        ink = color(dark ? 0xffeede : 0x281c1b)
        paper = color(dark ? 0x292529 : 0xffffff)
        shade = color(dark ? 0x7f6554 : 0xeed2b4)
        static2.countLimit = 96
    }
    private static let roses: [[[CGFloat]]] = [[],[[310,200,1,0.02]],[[217,183,0.77,-0.49],[386,255,0.68,0.28]],[[229,154,0.63,-0.43],[400,221,0.58,0.28],[276,301,0.67,-0.15]],[[240,146,0.60,-0.35],[403,200,0.58,0.22],[309,289,0.64,-0.08],[146,253,0.49,-0.58]],[[223,143,0.59,-0.38],[378,134,0.54,0.19],[304,281,0.66,-0.08],[139,252,0.50,-0.56],[455,236,0.49,0.32]]]
    private let hearts: [[[CGFloat]]] = [[],[[300,291,1,-0.045]],[[228,253,0.73,-0.235],[401,361,0.59,0.24]],[[228,344,0.735,-0.14],[436,286,0.376,0.215],[337,116,0.263,0.14]]]
        private static let outlines: [CGPath] = {
        var paths: [CGPath] = []
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addQuadCurve(to: .init(x: 45, y: -68), control: .init(x: -1, y: -48))
            p.addQuadCurve(to: .init(x: 100, y: -75), control: .init(x: 72, y: -82))
            p.addCurve(to: .init(x: 38, y: -10), control1: .init(x: 84, y: -58), control2: .init(x: 88, y: -13))
            p.addQuadCurve(to: .init(x: 0, y: 0), control: .init(x: 12, y: -8))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addQuadCurve(to: .init(x: 111, y: -69), control: .init(x: 24, y: -74))
            p.addCurve(to: .init(x: 35, y: -7), control1: .init(x: 88, y: -8), control2: .init(x: 71, y: -7))
            p.addQuadCurve(to: .init(x: 0, y: 0), control: .init(x: 15, y: -6))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 203, y: 225))
            p.addQuadCurve(to: .init(x: 251, y: 322), control: .init(x: 186, y: 302))
            p.addLine(to: .init(x: 264, y: 352))
            p.addQuadCurve(to: .init(x: 291, y: 337), control: .init(x: 278, y: 341))
            p.addQuadCurve(to: .init(x: 381, y: 292), control: .init(x: 353, y: 354))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 202, y: 233))
            p.addCurve(to: .init(x: 242, y: 130), control1: .init(x: 148, y: 191), control2: .init(x: 190, y: 116))
            p.addCurve(to: .init(x: 374, y: 138), control1: .init(x: 269, y: 88), control2: .init(x: 355, y: 90))
            p.addCurve(to: .init(x: 372, y: 290), control1: .init(x: 438, y: 146), control2: .init(x: 464, y: 256))
            p.addQuadCurve(to: .init(x: 311, y: 307), control: .init(x: 337, y: 310))
            p.addQuadCurve(to: .init(x: 256, y: 287), control: .init(x: 290, y: 275))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 242, y: 130))
            p.addQuadCurve(to: .init(x: 302, y: 209), control: .init(x: 226, y: 189))
            p.addQuadCurve(to: .init(x: 374, y: 138), control: .init(x: 375, y: 227))
            p.move(to: .init(x: 305, y: 305))
            p.addQuadCurve(to: .init(x: 268, y: 201), control: .init(x: 315, y: 254))
            p.move(to: .init(x: 303, y: 263))
            p.addQuadCurve(to: .init(x: 375, y: 199), control: .init(x: 314, y: 216))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 259, y: 191))
            p.addCurve(to: .init(x: 346, y: 164), control1: .init(x: 254, y: 120), control2: .init(x: 352, y: 119))
            p.addQuadCurve(to: .init(x: 310, y: 177), control: .init(x: 342, y: 193))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 203, y: 233))
            p.addCurve(to: .init(x: 252, y: 132), control1: .init(x: 173, y: 197), control2: .init(x: 186, y: 119))
            p.addCurve(to: .init(x: 373, y: 137), control1: .init(x: 275, y: 97), control2: .init(x: 346, y: 81))
            p.addCurve(to: .init(x: 408, y: 263), control1: .init(x: 437, y: 121), control2: .init(x: 454, y: 209))
            p.addQuadCurve(to: .init(x: 311, y: 307), control: .init(x: 377, y: 300))
            p.addQuadCurve(to: .init(x: 256, y: 287), control: .init(x: 285, y: 265))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 252, y: 132))
            p.addQuadCurve(to: .init(x: 344, y: 205), control: .init(x: 339, y: 143))
            p.addQuadCurve(to: .init(x: 311, y: 307), control: .init(x: 349, y: 259))
            p.move(to: .init(x: 373, y: 137))
            p.addQuadCurve(to: .init(x: 344, y: 205), control: .init(x: 350, y: 155))
            p.move(to: .init(x: 196, y: 183))
            p.addQuadCurve(to: .init(x: 322, y: 278), control: .init(x: 277, y: 168))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 236, y: 131))
            p.addCurve(to: .init(x: 357, y: 125), control1: .init(x: 256, y: 78), control2: .init(x: 323, y: 76))
            p.addCurve(to: .init(x: 424, y: 195), control1: .init(x: 408, y: 114), control2: .init(x: 445, y: 154))
            p.addCurve(to: .init(x: 311, y: 307), control1: .init(x: 468, y: 240), control2: .init(x: 430, y: 309))
            p.addQuadCurve(to: .init(x: 256, y: 287), control: .init(x: 298, y: 269))
            p.addCurve(to: .init(x: 179, y: 179), control1: .init(x: 241, y: 257), control2: .init(x: 173, y: 239))
            p.addQuadCurve(to: .init(x: 236, y: 131), control: .init(x: 185, y: 133))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 236, y: 131))
            p.addCurve(to: .init(x: 321, y: 305), control1: .init(x: 221, y: 202), control2: .init(x: 326, y: 204))
            p.move(to: .init(x: 305, y: 240))
            p.addQuadCurve(to: .init(x: 424, y: 195), control: .init(x: 404, y: 222))
            p.move(to: .init(x: 357, y: 125))
            p.addQuadCurve(to: .init(x: 294, y: 180), control: .init(x: 266, y: 115))
            p.addQuadCurve(to: .init(x: 361, y: 176), control: .init(x: 331, y: 214))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 272, y: 205))
            p.addLine(to: .init(x: 282, y: 151))
            p.addQuadCurve(to: .init(x: 360, y: 222), control: .init(x: 294, y: 195))
            p.addLine(to: .init(x: 305, y: 240))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 236, y: 131))
            p.addCurve(to: .init(x: 321, y: 305), control1: .init(x: 221, y: 202), control2: .init(x: 326, y: 204))
            p.move(to: .init(x: 269, y: 201))
            p.addQuadCurve(to: .init(x: 280, y: 154), control: .init(x: 268, y: 178))
            p.move(to: .init(x: 305, y: 240))
            p.addCurve(to: .init(x: 424, y: 195), control1: .init(x: 327, y: 217), control2: .init(x: 402, y: 239))
            p.move(to: .init(x: 357, y: 125))
            p.addLine(to: .init(x: 342, y: 131))
            p.addCurve(to: .init(x: 312, y: 196), control1: .init(x: 304, y: 101), control2: .init(x: 242, y: 139))
            p.addCurve(to: .init(x: 351, y: 155), control1: .init(x: 364, y: 227), control2: .init(x: 410, y: 157))
            p.addCurve(to: .init(x: 340, y: 173), control1: .init(x: 327, y: 128), control2: .init(x: 302, y: 170))
            p.move(to: .init(x: 310, y: 194))
            p.addLine(to: .init(x: 357, y: 224))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -17, y: 0))
            p.addCurve(to: .init(x: 17, y: 0), control1: .init(x: -18, y: -23), control2: .init(x: 19, y: -23))
            p.addCurve(to: .init(x: -17, y: 0), control1: .init(x: 18, y: 23), control2: .init(x: -17, y: 23))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -125))
            p.addCurve(to: .init(x: -107, y: -187), control1: .init(x: -9, y: -125), control2: .init(x: -34, y: -187))
            p.addCurve(to: .init(x: -232, y: -55), control1: .init(x: -184, y: -187), control2: .init(x: -232, y: -131))
            p.addCurve(to: .init(x: -21, y: 205), control1: .init(x: -232, y: 50), control2: .init(x: -101, y: 157))
            p.addQuadCurve(to: .init(x: 20, y: 204), control: .init(x: -1, y: 217))
            p.addCurve(to: .init(x: 232, y: -59), control1: .init(x: 112, y: 146), control2: .init(x: 232, y: 49))
            p.addCurve(to: .init(x: 107, y: -189), control1: .init(x: 232, y: -134), control2: .init(x: 181, y: -189))
            p.addCurve(to: .init(x: 0, y: -125), control1: .init(x: 37, y: -189), control2: .init(x: 10, y: -125))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -33, y: -7))
            p.addQuadCurve(to: .init(x: -60, y: 76), control: .init(x: -39, y: 35))
            p.addQuadCurve(to: .init(x: 62, y: 73), control: .init(x: -4, y: 91))
            p.addLine(to: .init(x: 32, y: -7))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -32, y: -11))
            p.addQuadCurve(to: .init(x: -32, y: 12), control: .init(x: -47, y: 1))
            p.addQuadCurve(to: .init(x: 32, y: 12), control: .init(x: 0, y: 16))
            p.addQuadCurve(to: .init(x: 32, y: -11), control: .init(x: 47, y: 1))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 5))
            p.addQuadCurve(to: .init(x: 54, y: 65), control: .init(x: 13, y: 31))
            p.addLine(to: .init(x: 57, y: 43))
            p.addLine(to: .init(x: 79, y: 46))
            p.addQuadCurve(to: .init(x: 10, y: 2), control: .init(x: 44, y: 21))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addCurve(to: .init(x: 77, y: 0), control1: .init(x: 66, y: -58), control2: .init(x: 77, y: -35))
            p.addCurve(to: .init(x: 0, y: 9), control1: .init(x: 77, y: 35), control2: .init(x: 58, y: 42))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 12, y: 1))
            p.addLine(to: .init(x: 43, y: -4))
            paths.append(p)
        }
        return paths
    }()
    func image(_ kind: Motif, from: Int, to count: Int, progress t: CGFloat, inline: Bool = false, preview: Bool = false, sliceIndex: Int = 0) -> UIImage {
        if let k = kind.secondIndex { return secondImage(k,count,sliceIndex) }
        if kind == .snow { return snowImage(count,sliceIndex) }
        if kind == .pizza { return pizzaImage(count,sliceIndex) }
        let layout = kind == .rose ? Self.roses : hearts
        let final = layout[count]
        var poses = [[CGFloat]]()
        for (i, target) in final.enumerated() {
            let side: CGFloat = target[0] < 300 ? -1 : 1
            let rank = final.filter { $0[0] < target[0] }.count
            let horizontalStep: CGFloat = 410 / CGFloat(max(count - 1, 1))
            let x = from == 0 ? 95 + CGFloat(rank) * horizontalStep : 300 + side * 201
            var start = layout[1][0]
            start[0] += CGFloat(i - from + 1) * 600
            if i < from { start = layout[from][i] }
            else if !inline { start = [x,265,kind == .heart ? 0.30 : 0.37, side*0.14] }
            let u = ease((t - CGFloat(i) * 0.023) / (kind == .rose ? 0.62 : 0.78))
            var p = (0..<4).map { mix(start[$0], target[$0], u) }
            let arc = sin(u * CGFloat.pi)
            p[1] += arc * (kind == .heart && i == 1 ? 49 : -42)
            p[3] += arc * side * 0.11
            if kind == .heart && t > 0.83 && count > 1 { p[2] *= 1 + 0.024 * sin(.pi * (t-0.83)/0.17) }
            if kind == .rose && t > 0.86 { p[1] -= sin((t - 0.86) / 0.14 * CGFloat.pi) * 4 }
            poses.append(p)
        }
        let extra = max(0,count-from)
        let delay = CGFloat(max(0,count-1)) * 0.023
        let travel = ease((t-delay) / (kind == .rose ? 0.62 : 0.78))
        let width = inline ? size * (1 + CGFloat(extra) * (preview ? 1 : 1-travel)) : size
        let targetRenderer = width > size ? UIGraphicsImageRenderer(size: CGSize(width:width,height:size)) : renderer
        return targetRenderer.image { context in
            let c = context.cgContext
            c.scaleBy(x: size / 600, y: size / 600)
            c.setLineJoin(.round); c.setLineCap(.round); c.setStrokeColor(ink.cgColor)
            if kind == .heart {
                for i in [0,1,2] where i < count {
                    let p = poses[i]
                    c.saveGState(); c.translateBy(x:p[0], y:p[1]); c.rotate(by:p[3]); c.scaleBy(x:p[2], y:p[2])
                    paint(c, Self.outlines[13], color(heartColor(i, from, t)), (size <= 32 ? 19 : 16) / p[2])
                    c.restoreGState()
                }
            } else { bouquet(c, poses, from, t) }
        }
    }
    // All sectors use one rigid 45 degree path. The origin is the shared tip.
    private static let landing: [[CGFloat]] = [[197,184,147,-0.11],[448,230,105,0.19],[312,400,88,-0.03]]
    private func pose(_ n: Int, _ i: Int) -> [CGFloat] {
        if n == 1 { return [300,300,228,0.055] }
        if n == 2 { return i == 0 ? [202,219,167,-0.115] : [433,394,123,0.24] }
        return Self.landing[i]
    }
    private func crystal(_ id: Int) -> CAShapeLayer {
        let small = size <= 24, medium = size <= 32
        let core: CGFloat = small && id > 0 ? 0 : [25,21,17][id]
        let widths: [CGFloat] = small ? [14,17,19] : (medium ? [12,14,16] : [10,11,13])
        let tones = snowDark ? [0xc1e8fa,0x91ccec,0xabdcf5] : [0x286f93,0x3687ae,0x337fa6]
        let path = CGMutablePath(), step = CGFloat.pi/3
        if core > 0 {
            path.move(to:.init(x:0,y:-core))
            for i in 1...6 {
                let w = CGFloat(i)*step, m = w-step/2
                path.addQuadCurve(to:.init(x:sin(w)*core,y:-cos(w)*core),control:.init(x:sin(m)*core*0.93,y:-cos(m)*core*0.93))
            }
            path.closeSubpath()
        }
        for k in 0..<6 {
            let s: CGFloat = [0,2,-1,1,-2,1][k]
            let fork: CGFloat = [56,50,45][id] + s
            let d: CGFloat = [26,30,29][id]
            let arm = CGMutablePath()
            arm.move(to:.init(x:0,y:-core)); arm.addQuadCurve(to:.init(x:0,y:-100-s),control:.init(x:s,y:-67))
            arm.move(to:.init(x:-d,y:-fork-24)); arm.addQuadCurve(to:.init(x:0,y:-fork),control:.init(x:-13,y:-fork-9))
            arm.addQuadCurve(to:.init(x:d,y:-fork-24-s),control:.init(x:14,y:-fork-10))
            if !small && id == 0 {
                arm.move(to:.init(x:-15,y:-49)); arm.addQuadCurve(to:.init(x:0,y:-36),control:.init(x:-8,y:-40)); arm.addQuadCurve(to:.init(x:15,y:-50),control:.init(x:9,y:-41))
            }
            if !medium && id == 1 {
                arm.move(to:.init(x:-13,y:-88)); arm.addLine(to:.init(x:0,y:-77)); arm.addLine(to:.init(x:13,y:-88))
            }
            path.addPath(arm,transform:CGAffineTransform(rotationAngle:CGFloat(k)*step))
        }
        let layer = CAShapeLayer()
        layer.bounds = CGRect(x:-116,y:-116,width:232,height:232)
        layer.path = path; layer.strokeColor = color(tones[id]).cgColor; layer.fillColor = nil
        layer.lineCap = .round; layer.lineJoin = .round; layer.lineWidth = widths[id]
        return layer
    }
    func makeSnow(count: Int, ordinal: Int = 0) -> SnowLayers {
        let group = SnowLayers()
        for i in 0..<count {
            let flake = crystal(count == 1 ? ordinal : i)
            group.flakes.append(flake); group.root.addSublayer(flake)
        }
        if count == 3 {
            let p = CGMutablePath(); p.move(to:.init(x:-171,y:6))
            p.addCurve(to:.init(x:-98,y:-18),control1:.init(x:-150,y:-19),control2:.init(x:-123,y:-20))
            p.addCurve(to:.init(x:-2,y:-37),control1:.init(x:-69,y:-52),control2:.init(x:-30,y:-50))
            p.addCurve(to:.init(x:99,y:-23),control1:.init(x:32,y:-59),control2:.init(x:87,y:-42))
            p.addQuadCurve(to:.init(x:165,y:3),control:.init(x:149,y:-23))
            p.addCurve(to:.init(x:-171,y:6),control1:.init(x:94,y:23),control2:.init(x:-104,y:26)); p.closeSubpath()
            let bank = group.bank
            bank.bounds = CGRect(x:-185,y:-80,width:370,height:160)
            bank.path = p; bank.lineJoin = .round; bank.lineWidth = size <= 24 ? 14 : 9
            bank.strokeColor = color(snowDark ? 0xcae9fa : 0x649bb8).cgColor
            bank.fillColor = color(snowDark ? 0x779eb9 : 0xd3eaf5).cgColor
            group.root.addSublayer(bank)
        }
        return group
    }
    @discardableResult func updateSnow(_ group: SnowLayers, from: Int, to n: Int, t: CGFloat) -> CGFloat {
        let f = size/600
        func phase(_ i:Int) -> CGFloat {
            let start: [CGFloat] = [0,0.036,0.07], span: [CGFloat] = [0.79,0.854,0.93]
            return ease((t-start[i])/span[i])
        }
        let width = size*(1+CGFloat(n-from)*(1-phase(n-1)))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        group.root.bounds = CGRect(x:0,y:0,width:width,height:size)
        for i in 0..<n {
            let enter = i >= from, q = pose(n,i)
            let p: [CGFloat] = enter ? [300+600*CGFloat(i-from+1),300,228,0.055] : pose(from,i)
            let u = phase(i), wave = sin(CGFloat.pi*u), sway = sin(2*CGFloat.pi*u)
            let r = mix(p[2],q[2],u+(enter ? 0.21*wave : 0))
            let x = mix(p[0],q[0],u)+(enter ? 23*sway : -13*wave)
            var lift: CGFloat = enter ? (q[1]<200 ? 54 : 106) : 13
            if n == 3 && i > 0 { lift = i == 2 ? -77 : 54 }
            let y = mix(p[1],q[1],u)-wave*lift
            let spin: CGFloat = enter ? (i == 1 ? 0.54 : -0.47) : -0.095
            let angle = mix(p[3],q[3],u)+wave*spin+0.055*sway
            let layer = group.flakes[i]
            layer.position = CGPoint(x:x*f,y:y*f)
            layer.setAffineTransform(CGAffineTransform(rotationAngle:angle).scaledBy(x:f*r/100,y:f*r/100))
        }
        let v = ease((t-0.66)/0.34)
        group.bank.position = CGPoint(x:311*f,y:513*f); group.bank.opacity = Float(v)
        group.bank.setAffineTransform(CGAffineTransform(scaleX:f*(0.65+0.35*v),y:f*max(0.001,v)))
        return width
    }
    private func snowImage(_ count:Int, _ ordinal:Int) -> UIImage {
        let group = makeSnow(count:count,ordinal:ordinal)
        updateSnow(group,from:count,to:count,t:1)
        return renderer.image { group.root.render(in:$0.cgContext) }
    }
    private static let pizzaCenters: [[CGFloat]] = [[],[120.103335627,491.391196853,-0.86],[258.06721892,462.499972452,-1.78],[329.59428018,442.999959035,-2.63],[326.596185179,351.211278479,-3.4],[318.881203288,303.716476964,-4.08],[307.895355934,300,-4.67],[300.13100858,300,-5.15],[300,300,-5.497787144]]
    private static let scales: [CGFloat] = [1,1.55,1.25,1.10,1,1,0.99,0.97,0.95]
    // Caches belong to one display size and appearance. Replacing FusionArt invalidates both.
    private let tiles = NSCache<NSNumber,UIImage>()
    private let finals = NSCache<NSNumber,UIImage>()
    private func tile(_ index: Int, left: Bool, right: Bool, whole: Bool) -> UIImage {
        let flags: Int = (left ? 4 : 0) + (right ? 2 : 0) + (whole ? 1 : 0)
        let key = NSNumber(value:index*8 + flags)
        if let cached = tiles.object(forKey:key) { return cached }
        let unit = size/600 * 1.55
        let image = UIGraphicsImageRenderer(size:CGSize(width:292*unit,height:248*unit)).image { context in
            let c = context.cgContext
            c.scaleBy(x:unit,y:unit); c.translateBy(x:10,y:124)
            c.setLineCap(.round); c.setLineJoin(.round)
            drawSlice(c,recipe:index,left:left,right:right,closed:whole ? 1 : 0)
        }
        tiles.setObject(image,forKey:key)
        return image
    }
    private func pizzaImage(_ count: Int, _ slice: Int) -> UIImage {
        let key = NSNumber(value:count*8 + slice)
        if let image = finals.object(forKey:key) { return image }
        let group = PizzaLayers(count:count)
        _ = updatePizza(group,from:count,to:count,t:1,slice:slice)
        let image = renderer.image { group.root.render(in:$0.cgContext) }
        finals.setObject(image,forKey:key)
        return image
    }
    // Only transforms, exposed edge variants and short cheese paths change during motion.
    func updatePizza(_ group: PizzaLayers, from: Int, to count: Int, t: CGFloat, slice: Int = 0) -> CGFloat {
        let first = max(1,from)
        let progress = min(1,max(0,t))*CGFloat(count-first)
        let current = first + Int(progress), next = min(current+1,count)
        let u: CGFloat = current == count ? 1 : progress - floor(progress)
        let travel = ease((u-0.09)/0.80)
        let remaining = CGFloat(count-next) + (current == count ? 0 : 1-travel)
        let origin = Self.pizzaCenters[current], goal = Self.pizzaCenters[next], one = Self.pizzaCenters[1]
        let direction = goal[2] + CGFloat(current)*CGFloat.pi/4
        let reach: CGFloat = next == 8 ? 80 : (next == 7 ? 52 : min(48,goal[1]-270*Self.scales[next]))
        let gap = reach * (1-ease((u-0.60)/0.29))
        let unit = size/600
        let hit: CGFloat = next == 8 && current == 7 ? sin(CGFloat.pi * min(1,max(0,(u-0.89)/0.11))) : 0
        let whole = current == 8 || (next == 8 && u >= 0.89)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let width = size*(1+remaining)
        group.root.bounds = CGRect(x:0,y:0,width:width,height:size)
        for i in 0..<count {
            var x: CGFloat, y: CGFloat, angle: CGFloat
            var z = Self.scales[1]
            if i < current {
                let f = ease(u/0.5)
                x = mix(origin[0],goal[0],f); y = mix(origin[1],goal[1],f)
                angle = mix(origin[2],goal[2],f) + CGFloat(i)*CGFloat.pi/4
                z = mix(Self.scales[current],Self.scales[next],f)
            } else if i == current {
                let turn = ease((u-0.06)/0.48), slide = ease((u-0.10)/0.54)
                x = mix(one[0]+600,goal[0]+gap*cos(direction),slide)
                y = mix(one[1],goal[1]+gap*sin(direction),turn)
                angle = mix(one[2],direction,turn); z = mix(Self.scales[1],Self.scales[next],turn)
            } else {
                x = one[0]+600*(CGFloat(i-current+1)-travel); y = one[1]; angle = one[2]
            }
            let loose = i > current || (i == current && u < 0.85)
            let right = loose || i == count-1 || (i == current-1 && u < 0.86)
            let bitmap = tile(count == 1 ? slice : i,left:!whole && (loose || i == 0),right:!whole && right,whole:whole)
            let part = group.pieces[i]
            part.contents = bitmap.cgImage; part.contentsScale = bitmap.scale
            part.bounds = CGRect(x:0,y:0,width:292*unit,height:248*unit)
            part.position = CGPoint(x:x*unit,y:(y+hit*3)*unit)
            part.setAffineTransform(CGAffineTransform(rotationAngle:angle).scaledBy(x:z,y:z))
        }
        for (j,line) in group.cheese.enumerated() {
            line.isHidden = size <= 32 || current == 8 || next < 4 || u <= 0.65 || u >= 0.88 || (j == 1 && next != 8)
            if line.isHidden { continue }
            let side: CGFloat = j == 0 ? -1 : 1
            let half = CGFloat.pi/8, a = direction+side*half
            let along = (j == 0 ? CGFloat(88) : 125) + gap*cos(half)
            let normal = -side*gap*sin(half), phase = (u-0.65)/0.23
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x:(goal[0]+x*cos(a)-y*sin(a))*unit,y:(goal[1]+x*sin(a)+y*cos(a))*unit)
            }
            let path = CGMutablePath(); path.move(to:point(along+6,side*2))
            path.addQuadCurve(to:point(along,normal-side*2),control:point(along+3,normal*0.55+2))
            line.path = path; line.lineWidth = unit*(1+6*ease(phase/0.58))
            line.opacity = Float(ease(phase/0.18)*(1-ease((phase-0.8)/0.2)))
        }
        return width
    }
    private static let recipes: [[CGFloat]] = [[150,-11,37,163,37,-0.14,6],[114,1,32,181,-29,0.55,-3],[166,16,34,143,-28,-0.27,4],[145,-13,31,87,6,0.05,-2],[173,-5,30,109,14,-0.47,7],[125,7,33,177,-29,0.32,3],[166,-18,33,139,27,-0.15,-4],[139,1,39,184,32,-0.34,6]]
    private func drawSlice(_ c: CGContext, recipe: Int, left: Bool, right: Bool, closed: CGFloat) {
        let half = CGFloat.pi/8, tiny = size <= 32
        let d = Self.recipes[recipe], x = d[0], y = d[1], puff: CGFloat = d[6]
        let edge = 260*cos(half), v = 260*sin(half)
        func rim() -> CGMutablePath {
            let p = CGMutablePath(); p.move(to:.init(x:edge,y:-v))
            p.addCurve(to:.init(x:260+puff*0.4,y:-3),control1:.init(x:254,y:-68),control2:.init(x:263+puff,y:-37))
            p.addCurve(to:.init(x:edge,y:v),control1:.init(x:259+puff*0.4,y:25),control2:.init(x:259-puff*0.35,y:56))
            return p
        }
        func dot(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ fill: Int, _ w: CGFloat = 0) {
            c.setStrokeColor(color(0x943024).cgColor)
            let path = CGPath(ellipseIn:CGRect(x:cx-r,y:cy-r,width:2*r,height:2*r),transform:nil)
            paint(c,path,color(fill),w)
        }
        func arc(_ radius: CGFloat, _ start: CGFloat, _ end: CGFloat, _ fill: Int, _ width: CGFloat) {
            let p = CGMutablePath(); p.addArc(center:.zero,radius:radius,startAngle:start,endAngle:end,clockwise:false)
            c.setStrokeColor(color(fill).cgColor); paint(c,p,nil,width)
        }
        let wedge = CGMutablePath(); wedge.move(to:.zero)
        wedge.addArc(center:.zero,radius:252,startAngle:-half,endAngle:half,clockwise:false); wedge.closeSubpath()
        paint(c,wedge,color(0xffcb5b),0)
        let crust = rim(); crust.addArc(center:.zero,radius:214,startAngle:half,endAngle:-half,clockwise:true); crust.closeSubpath()
        paint(c,crust,color(0xe5893b),0)
        arc(214,-half,half,0xab5428,tiny ? 8 : 5)
        if size > 24 {
            let cheese = CGMutablePath(); cheese.move(to:.init(x:199,y:-81))
            cheese.addCurve(to:.init(x:217,y:-9),control1:.init(x:218,y:-50),control2:.init(x:206,y:-25))
            cheese.addCurve(to:.init(x:198,y:81),control1:.init(x:227,y:14),control2:.init(x:208,y:52))
            cheese.addArc(center:.zero,radius:209,startAngle:half,endAngle:-half,clockwise:true)
            paint(c,cheese,color(0xffd377),0); dot(232,-28,5,0xc27132)
        }
        if !tiny {
            let sign: CGFloat = y > 0 ? -1 : 1
            arc(227,-0.29,0.3,0xf9ad51,10); dot(112,sign*24,11,0xf6a735); dot(95,sign*15,5,0xec9738)
            dot(193,-sign*37,8,0xf5a43a); dot(235,33,5,0xb85f27)
        }
        c.setStrokeColor(ink.cgColor); paint(c,rim(),nil,tiny ? 16 : 11)
        for side: CGFloat in [-1,1] {
            let exposed = side < 0 ? left : right
            let line = CGMutablePath(); line.move(to:.zero); line.addLine(to:.init(x:edge,y:side*v))
            c.setStrokeColor((exposed ? ink : color(0x744025)).cgColor)
            let width: CGFloat = exposed ? (tiny ? 13 : 9) : (size <= 24 ? 7 : (tiny ? 8 : 5.5))*(1-0.26*closed)
            paint(c,line,nil,width)
        }
        c.saveGState(); c.translateBy(x:x,y:y); c.rotate(by:d[5]); c.scaleBy(x:d[2],y:d[2])
        let topping = CGMutablePath(); topping.move(to:.init(x:-0.98,y:-0.04))
        topping.addCurve(to:.init(x:0.04,y:-0.97),control1:.init(x:-1,y:-0.66),control2:.init(x:-0.5,y:-1.02))
        topping.addCurve(to:.init(x:0.99,y:0.08),control1:.init(x:0.69,y:-0.94),control2:.init(x:1.04,y:-0.51))
        topping.addCurve(to:.init(x:-0.07,y:0.98),control1:.init(x:0.94,y:0.69),control2:.init(x:0.52,y:1.03))
        topping.addCurve(to:.init(x:-0.98,y:-0.04),control1:.init(x:-0.67,y:0.95),control2:.init(x:-1.01,y:0.52))
        topping.closeSubpath(); c.setStrokeColor(color(0x943024).cgColor)
        paint(c,topping,color(0xe4543d),tiny ? 0 : 4.5/d[2]); c.restoreGState()
        if !tiny {
            c.saveGState(); c.translateBy(x:d[3],y:d[4]); c.rotate(by:d[5])
            let leaf = CGMutablePath(); leaf.move(to:.init(x:-23,y:0))
            leaf.addCurve(to:.init(x:23,y:-3),control1:.init(x:-15,y:-13),control2:.init(x:5,y:-18))
            leaf.addQuadCurve(to:.init(x:-23,y:0),control:.init(x:9,y:17)); leaf.closeSubpath()
            c.setStrokeColor(color(0x405c32).cgColor); paint(c,leaf,color(0x719651),4); c.restoreGState()
            arc(237,-0.26,-0.07,0xffc677,7)
            dot(x-8,y-8,4,0xff9472); dot(x+9,y+7,3,0xb93627)
        }
    }
    private func heartColor(_ i: Int, _ from: Int, _ t: CGFloat) -> Int {
        let rgb = [0xf1525c,0xff8580,0xe44053][i]
        if i < from { return rgb }
        let u = ease(t/0.72)
        var result = 0
        for offset in [16,8,0] {
            let a = CGFloat((0xf1525c >> offset) & 255)
            let b = CGFloat((rgb >> offset) & 255)
            result |= Int(mix(a,b,u).rounded()) << offset
        }
        return result
    }
    private func paint(_ c: CGContext, _ p: CGPath, _ fill: UIColor?, _ width: CGFloat) {
        c.addPath(p); c.setLineWidth(width)
        if let fill { c.setFillColor(fill.cgColor); c.drawPath(using: width == 0 ? .fill : .fillStroke) }
        else { c.strokePath() }
    }
    private func bouquet(_ c: CGContext, _ poses: [[CGFloat]], _ from: Int, _ t: CGFloat) {
        let n = poses.count
        let fold = mix(from >= 4 ? 0.34 : 0, n == 5 ? 1 : (n == 4 ? 0.34 : 0), ease((t - 0.38) / 0.32))
        let h: CGFloat = n < 5 ? 431 : 446
        let b: CGFloat = n == 1 ? 260 : 300
        let corner = ease(fold / 0.34)
        let close = ease((fold - 0.34) / 0.66)
        if fold > 0 {
            c.saveGState(); c.translateBy(x:b,y:h); c.scaleBy(x:corner,y:corner)
            let p = CGMutablePath(); p.move(to:.init(x:-30,y:0))
            p.addQuadCurve(to:.init(x:-246,y:-157-54*close),control:.init(x:-175,y:-66))
            p.addLine(to:.init(x:-138,y:-229)); p.addLine(to:.init(x:165+61*close,y:-154-65*close))
            p.addQuadCurve(to:.init(x:30,y:0),control:.init(x:150,y:-65)); p.closeSubpath()
            paint(c,p,shade,9); c.restoreGState()
        }
        for (i,p) in poses.enumerated() {
            let s = p[2], a = p[3]
            let x = p[0] + s * (-43*cos(a) - 148*sin(a))
            let y = p[1] + s * (148*cos(a) - 43*sin(a))
            let grip = ease((t - CGFloat(i)*0.023)/0.62)
            let bx = mix(i < from && from > 1 ? 300 : p[0]-50,b,grip)
            let by = mix(i < from && from > 1 ? 431 : p[1]+250,h,grip)
            let stem = CGMutablePath(); stem.move(to:.init(x:x,y:y))
            stem.addQuadCurve(to:.init(x:bx,y:by), control:.init(x:mix(x,bx,0.63)-12*s,y:(by+y)/2))
            let tail = (CGFloat(i) - CGFloat(n-1)/2) * 14
            stem.addQuadCurve(to:.init(x:bx+tail+13*s,y:by+58*s), control:.init(x:bx,y:by+28*s))
            paint(c,stem,nil,6+5*s)
            for j in 0...1 {
                let initial: CGFloat = i >= from || (from < 4 && i == min(j, from-1)) ? 1 : 0
                let final: CGFloat = n < 4 && i == min(j,n-1) ? 1 : 0
                let v = mix(initial,final,ease(t/0.54))
                if v < 0.01 { continue }
                c.saveGState(); c.translateBy(x:bx,y:by-9*s); c.scaleBy(x:(j==0 ? -1.2 : 1.2)*s*v,y:s*v)
                paint(c,Self.outlines[j],paper,5+6/s); c.restoreGState()
            }
        }
        for i in [0,1,3,4,2] where i < n {
            let p = poses[i], s = p[2], w = 5+6/s
            c.saveGState(); c.translateBy(x:p[0],y:p[1]); c.rotate(by:p[3]); c.scaleBy(x:s,y:s); c.translateBy(x:-310,y:-200)
            let o = Self.outlines, tiny = size <= 32 && n >= 4
            paint(c,o[2],paper,w)
            if i == 1 && (i < from || t > 0.35) { paint(c,o[3],color(0xf46970),w); paint(c,o[4],nil,w*0.86); if !tiny { paint(c,o[5],nil,w*0.8) } }
            else { paint(c,o[8],color(0xf36969),w); if !tiny { paint(c,o[10],color(0xcf404b),0) }; paint(c,o[tiny ? 9 : 11],nil,w*0.85) }
            c.restoreGState()
        }
        c.saveGState(); defer { c.restoreGState() }; c.translateBy(x:b,y:h)
        if close > 0 { c.saveGState(); c.scaleBy(x:close,y:close); paint(c,Self.outlines[14],paper,10); c.restoreGState() }
        for side: CGFloat in [-1,1] {
            let v = side < 0 ? corner : ease((fold-0.5)/0.5)
            if v < 0.001 { continue }
            c.saveGState(); c.scaleBy(x:side*v,y:v)
            let x: CGFloat = side < 0 ? 246 : 226, y: CGFloat = side < 0 ? -157-54*close : -219
            let p = CGMutablePath(); p.move(to:.init(x:-32,y:4)); p.addQuadCurve(to:.init(x:91,y:-111),control:.init(x:-18,y:-64))
            p.addQuadCurve(to:.init(x:x,y:y),control:.init(x:174,y:-140)); p.addQuadCurve(to:.init(x:31,y:6),control:.init(x:x-32,y:-89)); p.closeSubpath(); paint(c,p,paper,10)
            if side < 0 && close < 0.99 {
                let lip = CGMutablePath(); lip.move(to:.init(x:x,y:y)); lip.addQuadCurve(to:.init(x:91,y:-111),control:.init(x:174,y:-140)); lip.addLine(to:.init(x:117,y:-81-30*close)); lip.closeSubpath(); paint(c,lip,shade,7*(1-close))
            }
            c.restoreGState()
        }
        if n >= 3 {
            let tie: CGFloat = from >= 3 ? 1 : ease((t-0.59)/0.19)
            c.saveGState(); c.clip(to:CGRect(x:-55,y:-26,width:110*tie,height:52)); paint(c,Self.outlines[15],paper,9); c.restoreGState()
        }
        if n == 5 && t > 0.705 {
            for side: CGFloat in [-1,1] {
                let u = ease((t - (side < 0 ? 0.705 : 0.74))/0.22)
                if u < 0.001 { continue }
                c.saveGState(); c.scaleBy(x:side*0.84*u,y:0.84*u); paint(c,Self.outlines[16],paper,8); paint(c,Self.outlines[17],paper,9); paint(c,Self.outlines[18],nil,7); c.restoreGState()
            }
            let knot = max(0.001,0.85*ease((t-0.705)/0.15)); c.scaleBy(x:knot,y:knot); paint(c,Self.outlines[12],paper,8)
        }
    }
}
@MainActor final class PizzaLayers {
    let root = CALayer()
    let pieces: [CALayer]
    let cheese = [CAShapeLayer(),CAShapeLayer()]
    init(count:Int) {
        pieces = (0..<count).map { _ in CALayer() }
        root.anchorPoint = .zero
        for p in pieces {
            p.anchorPoint = CGPoint(x:10.0/292.0,y:0.5)
            root.addSublayer(p)
        }
        for strand in cheese {
            strand.strokeColor = color(0xfff1ae).cgColor; strand.fillColor = nil; strand.lineCap = .round
            root.addSublayer(strand)
        }
    }
}

@MainActor final class SnowLayers {
    let root = CALayer()
    var flakes: [CAShapeLayer] = []
    let bank = CAShapeLayer()
    init() { root.anchorPoint = .zero }
}

extension Motif {
    var secondIndex: Int? {
        switch self {
        case .letter: return 0
        case .tulip: return 1
        case .berry: return 2
        case .balloon: return 3
        case .sunflower: return 4
        case .cloud: return 5
        case .gift: return 6
        case .candle: return 7
        case .moon: return 8
        case .star: return 9
        case .sun: return 10
        case .rain: return 11
        case .cake: return 12
        case .cherry: return 13
        case .coffee: return 14
        case .firework: return 15
        case .broken: return 16
        case .sprig: return 17
        case .clover: return 18
        case .dango: return 19
        default: return nil
        }
    }
}

@MainActor final class KeepsakeLayers {
    let root = CALayer()
    let parts: [CAShapeLayer]
    let frames: [[[Double]]]
    let old: Int
    let count: Int
    let kind: Int
    init(_ k:Int, _ start:Int, _ end:Int, _ data:[[[Double]]]) {
        kind = k; old = start; count = end; frames = data
        parts = data[0].map { _ in CAShapeLayer() }
        root.anchorPoint = .zero
        for layer in parts {
            layer.lineCap = .round; layer.lineJoin = .round
            layer.bounds = CGRect(x:-350,y:-350,width:700,height:700)
            root.addSublayer(layer)
        }
    }
}

@MainActor extension FusionArt {
    // Numeric vector poses exported from the same curves used in the offline preview.
    typealias Clips = [String: [[[Double]]]]
    private static var clips: Clips = [:]

    // One task per process. Only the immutable bundle data crosses actors.
    // No row, text view, account or document is captured by the completion.
    static let motionLoad: Task<Void, Never> = Task { @MainActor in
        clips = await Task.detached(priority: .utility) {
            guard let url = Bundle.main.url(forResource: "Motion", withExtension: "json"),
                  url.isFileURL,
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe) // local-first: allow Read only the bundled Motion.json file.
            else { return Clips() }
            return decodeMotion(data)
        }.value
    }

    nonisolated static func decodeMotion(_ data: Data) -> Clips {
        // The original renderer indexes numeric poses directly. Pin the audited
        // 179-clip export before allowing any of those array accesses.
        guard data.count == 3_314_095,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
                == "3c2ba3d7381a85637a7795c5e14a0f1df21131d6ff509670e78158c527c37d81",
              let values = try? JSONDecoder().decode(Clips.self, from: data),
              values.count == 179, values.values.allSatisfy({ !$0.isEmpty }) else { return [:] }
        return values
    }

    private static let paths: [CGPath] = {
        var paths = [CGPath]()
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -227, y: -116))
            p.addQuadCurve(to: .init(x: -194, y: -149), control: .init(x: -227, y: -149))
            p.addLine(to: .init(x: 193, y: -149))
            p.addQuadCurve(to: .init(x: 227, y: -116), control: .init(x: 227, y: -149))
            p.addLine(to: .init(x: 227, y: 116))
            p.addQuadCurve(to: .init(x: 194, y: 149), control: .init(x: 227, y: 149))
            p.addLine(to: .init(x: -194, y: 149))
            p.addQuadCurve(to: .init(x: -227, y: 116), control: .init(x: -227, y: 149))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -217, y: 135))
            p.addLine(to: .init(x: -53, y: 3))
            p.move(to: .init(x: 217, y: 135))
            p.addLine(to: .init(x: 53, y: 3))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -223, y: -133))
            p.addLine(to: .init(x: -29, y: 17))
            p.addQuadCurve(to: .init(x: 29, y: 17), control: .init(x: 0, y: 38))
            p.addLine(to: .init(x: 223, y: -133))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -220, y: -142))
            p.addLine(to: .init(x: -29, y: -280))
            p.addQuadCurve(to: .init(x: 29, y: -280), control: .init(x: 0, y: -302))
            p.addLine(to: .init(x: 220, y: -142))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -170, y: 62))
            p.addLine(to: .init(x: -170, y: -190))
            p.addQuadCurve(to: .init(x: -151, y: -202), control: .init(x: -170, y: -202))
            p.addLine(to: .init(x: 146, y: -202))
            p.addQuadCurve(to: .init(x: 170, y: -184), control: .init(x: 170, y: -202))
            p.addLine(to: .init(x: 170, y: 62))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -104, y: -147))
            p.addLine(to: .init(x: 66, y: -147))
            p.move(to: .init(x: -104, y: -105))
            p.addLine(to: .init(x: 22, y: -105))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -227, y: -111))
            p.addLine(to: .init(x: -25, y: 14))
            p.addQuadCurve(to: .init(x: 25, y: 14), control: .init(x: 0, y: 27))
            p.addLine(to: .init(x: 227, y: -111))
            p.addLine(to: .init(x: 227, y: 115))
            p.addQuadCurve(to: .init(x: 193, y: 149), control: .init(x: 227, y: 149))
            p.addLine(to: .init(x: -194, y: 149))
            p.addQuadCurve(to: .init(x: -227, y: 115), control: .init(x: -227, y: 149))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -20))
            p.addCurve(to: .init(x: -62, y: 15), control1: .init(x: -33, y: -64), control2: .init(x: -90, y: -27))
            p.addQuadCurve(to: .init(x: -8, y: 60), control: .init(x: -46, y: 39))
            p.addQuadCurve(to: .init(x: 8, y: 60), control: .init(x: 0, y: 64))
            p.addCurve(to: .init(x: 54, y: -33), control1: .init(x: 48, y: 39), control2: .init(x: 89, y: -2))
            p.addQuadCurve(to: .init(x: 0, y: -20), control: .init(x: 29, y: -53))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -128, y: -147))
            p.addLine(to: .init(x: -128, y: 147))
            p.addLine(to: .init(x: -99, y: 147))
            p.addLine(to: .init(x: -99, y: -147))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -226, y: 67))
            p.addLine(to: .init(x: 226, y: 67))
            p.addLine(to: .init(x: 226, y: 94))
            p.addLine(to: .init(x: -226, y: 94))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -113, y: 80))
            p.addCurve(to: .init(x: -113, y: 80), control1: .init(x: -190, y: 12), control2: .init(x: -194, y: 121))
            p.addCurve(to: .init(x: -113, y: 80), control1: .init(x: -39, y: 17), control2: .init(x: -37, y: 121))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -110, y: 7))
            p.addQuadCurve(to: .init(x: -4, y: -135), control: .init(x: -76, y: -99))
            p.addQuadCurve(to: .init(x: 111, y: -3), control: .init(x: 83, y: -103))
            p.addLine(to: .init(x: 60, y: 63))
            p.addLine(to: .init(x: -65, y: 62))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -135, y: -103))
            p.addCurve(to: .init(x: 7, y: -17), control1: .init(x: -100, y: -68), control2: .init(x: -54, y: -106))
            p.addQuadCurve(to: .init(x: 46, y: 105), control: .init(x: 67, y: 47))
            p.addCurve(to: .init(x: -135, y: -103), control1: .init(x: -46, y: 161), control2: .init(x: -154, y: 92))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -65, y: 107))
            p.addCurve(to: .init(x: 84, y: -76), control1: .init(x: -4, y: 86), control2: .init(x: -38, y: -42))
            p.addQuadCurve(to: .init(x: 133, y: -107), control: .init(x: 116, y: -84))
            p.addCurve(to: .init(x: -65, y: 107), control1: .init(x: 155, y: 65), control2: .init(x: 80, y: 150))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addCurve(to: .init(x: -147, y: -204), control1: .init(x: -38, y: -15), control2: .init(x: -123, y: -40))
            p.addCurve(to: .init(x: 0, y: 0), control1: .init(x: -88, y: -161), control2: .init(x: -51, y: -174))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addCurve(to: .init(x: 162, y: -207), control1: .init(x: 40, y: -62), control2: .init(x: 66, y: -180))
            p.addCurve(to: .init(x: 0, y: 0), control1: .init(x: 136, y: -154), control2: .init(x: 160, y: -43))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -72, y: -83))
            p.addQuadCurve(to: .init(x: -97, y: -11), control: .init(x: -64, y: -48))
            p.addCurve(to: .init(x: -59, y: 128), control1: .init(x: -146, y: 57), control2: .init(x: -100, y: 118))
            p.addQuadCurve(to: .init(x: 58, y: 128), control: .init(x: 0, y: 142))
            p.addCurve(to: .init(x: 96, y: -11), control1: .init(x: 117, y: 112), control2: .init(x: 132, y: 43))
            p.addQuadCurve(to: .init(x: 72, y: -83), control: .init(x: 62, y: -54))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addLine(to: .init(x: 0, y: 0))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -72, y: -83))
            p.addQuadCurve(to: .init(x: -97, y: -11), control: .init(x: -64, y: -48))
            p.addCurve(to: .init(x: -59, y: 128), control1: .init(x: -146, y: 57), control2: .init(x: -100, y: 118))
            p.addQuadCurve(to: .init(x: 58, y: 128), control: .init(x: 0, y: 142))
            p.addCurve(to: .init(x: 96, y: -11), control1: .init(x: 117, y: 112), control2: .init(x: 132, y: 43))
            p.addQuadCurve(to: .init(x: 72, y: -83), control: .init(x: 62, y: -54))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -72, y: -89))
            p.addQuadCurve(to: .init(x: -72, y: -64), control: .init(x: -91, y: -82))
            p.addQuadCurve(to: .init(x: 72, y: -64), control: .init(x: 0, y: -52))
            p.addQuadCurve(to: .init(x: 72, y: -89), control: .init(x: 90, y: -82))
            p.addQuadCurve(to: .init(x: -72, y: -89), control: .init(x: 0, y: -98))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -80, y: 33))
            p.addQuadCurve(to: .init(x: 83, y: 33), control: .init(x: 0, y: 73))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -5, y: -147))
            p.addCurve(to: .init(x: -199, y: -8), control1: .init(x: -113, y: -186), control2: .init(x: -220, y: -122))
            p.addCurve(to: .init(x: -2, y: 226), control1: .init(x: -175, y: 106), control2: .init(x: -70, y: 226))
            p.addCurve(to: .init(x: 198, y: -19), control1: .init(x: 69, y: 226), control2: .init(x: 175, y: 107))
            p.addCurve(to: .init(x: -5, y: -147), control1: .init(x: 215, y: -131), control2: .init(x: 103, y: -183))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -6, y: -151))
            p.addCurve(to: .init(x: -176, y: 11), control1: .init(x: -104, y: -179), control2: .init(x: -204, y: -126))
            p.addCurve(to: .init(x: 0, y: 232), control1: .init(x: -155, y: 111), control2: .init(x: -73, y: 237))
            p.addCurve(to: .init(x: 184, y: -29), control1: .init(x: 84, y: 227), control2: .init(x: 166, y: 90))
            p.addCurve(to: .init(x: -6, y: -151), control1: .init(x: 196, y: -128), control2: .init(x: 91, y: -180))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -145))
            p.addCurve(to: .init(x: -202, y: 7), control1: .init(x: -114, y: -191), control2: .init(x: -229, y: -110))
            p.addCurve(to: .init(x: 12, y: 202), control1: .init(x: -176, y: 127), control2: .init(x: -73, y: 205))
            p.addCurve(to: .init(x: 201, y: -27), control1: .init(x: 91, y: 199), control2: .init(x: 192, y: 89))
            p.addCurve(to: .init(x: 0, y: -145), control1: .init(x: 208, y: -124), control2: .init(x: 94, y: -175))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -8, y: -136))
            p.addQuadCurve(to: .init(x: 35, y: -221), control: .init(x: -10, y: -210))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -6, y: -151))
            p.addQuadCurve(to: .init(x: -151, y: -174), control: .init(x: -77, y: -210))
            p.addQuadCurve(to: .init(x: -79, y: -131), control: .init(x: -127, y: -140))
            p.addQuadCurve(to: .init(x: -140, y: -67), control: .init(x: -129, y: -112))
            p.addQuadCurve(to: .init(x: -29, y: -108), control: .init(x: -78, y: -57))
            p.addQuadCurve(to: .init(x: 16, y: -46), control: .init(x: -22, y: -59))
            p.addQuadCurve(to: .init(x: 40, y: -108), control: .init(x: 43, y: -77))
            p.addQuadCurve(to: .init(x: 139, y: -83), control: .init(x: 82, y: -74))
            p.addQuadCurve(to: .init(x: 76, y: -139), control: .init(x: 117, y: -127))
            p.addQuadCurve(to: .init(x: 130, y: -192), control: .init(x: 120, y: -161))
            p.addQuadCurve(to: .init(x: -6, y: -151), control: .init(x: 48, y: -201))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -121, y: 0))
            p.addLine(to: .init(x: -114, y: 15))
            p.move(to: .init(x: -33, y: -12))
            p.addLine(to: .init(x: -30, y: 5))
            p.move(to: .init(x: 83, y: -10))
            p.addLine(to: .init(x: 79, y: 7))
            p.move(to: .init(x: -67, y: 70))
            p.addLine(to: .init(x: -60, y: 83))
            p.move(to: .init(x: 36, y: 57))
            p.addLine(to: .init(x: 34, y: 75))
            p.move(to: .init(x: -6, y: 134))
            p.addLine(to: .init(x: -3, y: 148))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -65, y: 0))
            p.addLine(to: .init(x: -61, y: 15))
            p.move(to: .init(x: 61, y: -4))
            p.addLine(to: .init(x: 57, y: 13))
            p.move(to: .init(x: -3, y: 87))
            p.addLine(to: .init(x: 0, y: 104))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -211, y: -31))
            p.addQuadCurve(to: .init(x: -141, y: 111), control: .init(x: -187, y: 79))
            p.addQuadCurve(to: .init(x: 139, y: 111), control: .init(x: -1, y: 149))
            p.addQuadCurve(to: .init(x: 211, y: -31), control: .init(x: 185, y: 88))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -218, y: -59))
            p.addQuadCurve(to: .init(x: -219, y: -16), control: .init(x: -249, y: -50))
            p.addQuadCurve(to: .init(x: 218, y: -16), control: .init(x: 0, y: 20))
            p.addQuadCurve(to: .init(x: 217, y: -59), control: .init(x: 242, y: -46))
            p.addQuadCurve(to: .init(x: -218, y: -59), control: .init(x: 0, y: -28))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -138, y: 22))
            p.addLine(to: .init(x: -116, y: 77))
            p.move(to: .init(x: -50, y: 31))
            p.addLine(to: .init(x: -44, y: 90))
            p.move(to: .init(x: 53, y: 30))
            p.addLine(to: .init(x: 45, y: 87))
            p.move(to: .init(x: 143, y: 19))
            p.addLine(to: .init(x: 120, y: 74))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -219, y: -47))
            p.addCurve(to: .init(x: 219, y: -47), control1: .init(x: -225, y: -108), control2: .init(x: 219, y: -108))
            p.addLine(to: .init(x: 194, y: 2))
            p.addLine(to: .init(x: -194, y: 2))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -4, y: 133))
            p.addLine(to: .init(x: -30, y: 182))
            p.addQuadCurve(to: .init(x: 30, y: 182), control: .init(x: 1, y: 195))
            p.addLine(to: .init(x: 7, y: 133))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -4, y: 155))
            p.addCurve(to: .init(x: -144, y: -42), control1: .init(x: -78, y: 123), control2: .init(x: -148, y: 47))
            p.addCurve(to: .init(x: 0, y: -171), control1: .init(x: -139, y: -138), control2: .init(x: -76, y: -171))
            p.addCurve(to: .init(x: 144, y: -26), control1: .init(x: 85, y: -171), control2: .init(x: 149, y: -111))
            p.addCurve(to: .init(x: 12, y: 155), control1: .init(x: 139, y: 58), control2: .init(x: 64, y: 133))
            p.addQuadCurve(to: .init(x: -4, y: 155), control: .init(x: 4, y: 158))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -88, y: -48))
            p.addQuadCurve(to: .init(x: -48, y: -102), control: .init(x: -86, y: -87))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -28, y: 2))
            p.addQuadCurve(to: .init(x: -17, y: -16), control: .init(x: -40, y: -19))
            p.addLine(to: .init(x: 20, y: -15))
            p.addQuadCurve(to: .init(x: 18, y: 15), control: .init(x: 40, y: 1))
            p.addLine(to: .init(x: -15, y: 16))
            p.addQuadCurve(to: .init(x: -28, y: 2), control: .init(x: -31, y: 13))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 1))
            p.addCurve(to: .init(x: -47, y: 21), control1: .init(x: -54, y: -61), control2: .init(x: -98, y: 21))
            p.addQuadCurve(to: .init(x: 0, y: 1), control: .init(x: -26, y: 19))
            p.addCurve(to: .init(x: 44, y: 20), control1: .init(x: 62, y: -56), control2: .init(x: 93, y: 24))
            p.addQuadCurve(to: .init(x: 0, y: 1), control: .init(x: 21, y: 17))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -8, y: 7))
            p.addCurve(to: .init(x: -70, y: 79), control1: .init(x: -3, y: 55), control2: .init(x: -77, y: 33))
            p.move(to: .init(x: 9, y: 9))
            p.addCurve(to: .init(x: 51, y: 73), control1: .init(x: 8, y: 47), control2: .init(x: 64, y: 34))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -29, y: -108))
            p.addCurve(to: .init(x: 0, y: -179), control1: .init(x: -34, y: -148), control2: .init(x: -16, y: -180))
            p.addCurve(to: .init(x: 29, y: -108), control1: .init(x: 21, y: -175), control2: .init(x: 34, y: -142))
            p.addCurve(to: .init(x: 86, y: -150), control1: .init(x: 43, y: -140), control2: .init(x: 74, y: -159))
            p.addCurve(to: .init(x: 79, y: -79), control1: .init(x: 102, y: -136), control2: .init(x: 96, y: -102))
            p.addCurve(to: .init(x: 157, y: -91), control1: .init(x: 113, y: -105), control2: .init(x: 150, y: -105))
            p.addCurve(to: .init(x: 108, y: -29), control1: .init(x: 164, y: -70), control2: .init(x: 142, y: -42))
            p.addCurve(to: .init(x: 177, y: 0), control1: .init(x: 146, y: -33), control2: .init(x: 178, y: -16))
            p.addCurve(to: .init(x: 108, y: 29), control1: .init(x: 173, y: 21), control2: .init(x: 140, y: 34))
            p.addCurve(to: .init(x: 155, y: 89), control1: .init(x: 145, y: 45), control2: .init(x: 164, y: 76))
            p.addCurve(to: .init(x: 79, y: 79), control1: .init(x: 141, y: 106), control2: .init(x: 106, y: 100))
            p.addCurve(to: .init(x: 87, y: 150), control1: .init(x: 99, y: 107), control2: .init(x: 101, y: 143))
            p.addCurve(to: .init(x: 29, y: 108), control1: .init(x: 67, y: 156), control2: .init(x: 40, y: 134))
            p.addCurve(to: .init(x: 0, y: 181), control1: .init(x: 34, y: 150), control2: .init(x: 16, y: 182))
            p.addCurve(to: .init(x: -29, y: 108), control1: .init(x: -21, y: 177), control2: .init(x: -35, y: 144))
            p.addCurve(to: .init(x: -88, y: 153), control1: .init(x: -44, y: 143), control2: .init(x: -75, y: 162))
            p.addCurve(to: .init(x: -79, y: 79), control1: .init(x: -104, y: 139), control2: .init(x: -99, y: 104))
            p.addCurve(to: .init(x: -155, y: 90), control1: .init(x: -111, y: 103), control2: .init(x: -148, y: 104))
            p.addCurve(to: .init(x: -108, y: 29), control1: .init(x: -162, y: 69), control2: .init(x: -140, y: 41))
            p.addCurve(to: .init(x: -173, y: 0), control1: .init(x: -142, y: 33), control2: .init(x: -174, y: 16))
            p.addCurve(to: .init(x: -108, y: -29), control1: .init(x: -169, y: -20), control2: .init(x: -136, y: -33))
            p.addCurve(to: .init(x: -157, y: -90), control1: .init(x: -147, y: -45), control2: .init(x: -166, y: -77))
            p.addCurve(to: .init(x: -79, y: -79), control1: .init(x: -142, y: -107), control2: .init(x: -107, y: -102))
            p.addCurve(to: .init(x: -89, y: -153), control1: .init(x: -102, y: -110), control2: .init(x: -103, y: -146))
            p.addCurve(to: .init(x: -29, y: -108), control1: .init(x: -68, y: -160), control2: .init(x: -41, y: -138))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -99, y: -2))
            p.addCurve(to: .init(x: 99, y: -6), control1: .init(x: -98, y: -133), control2: .init(x: 95, y: -133))
            p.addCurve(to: .init(x: -99, y: -2), control1: .init(x: 104, y: 124), control2: .init(x: -98, y: 131))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -38, y: -18))
            p.addLine(to: .init(x: -37, y: -14))
            p.move(to: .init(x: 13, y: -42))
            p.addLine(to: .init(x: 14, y: -38))
            p.move(to: .init(x: 43, y: 8))
            p.addLine(to: .init(x: 42, y: 12))
            p.move(to: .init(x: -11, y: 34))
            p.addLine(to: .init(x: -11, y: 38))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addCurve(to: .init(x: -146, y: -109), control1: .init(x: -35, y: 31), control2: .init(x: -122, y: -9))
            p.addQuadCurve(to: .init(x: -23, y: -96), control: .init(x: -80, y: -128))
            p.addQuadCurve(to: .init(x: 0, y: 0), control: .init(x: 17, y: -72))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addCurve(to: .init(x: 143, y: -123), control1: .init(x: 48, y: 24), control2: .init(x: 124, y: -34))
            p.addQuadCurve(to: .init(x: 27, y: -100), control: .init(x: 70, y: -132))
            p.addQuadCurve(to: .init(x: 0, y: 0), control: .init(x: -21, y: -75))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -1, y: 0))
            p.addQuadCurve(to: .init(x: -86, y: -63), control: .init(x: -41, y: -35))
            p.move(to: .init(x: 0, y: 0))
            p.addQuadCurve(to: .init(x: 79, y: -65), control: .init(x: 30, y: -26))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -38, y: -105))
            p.addCurve(to: .init(x: 0, y: -178), control1: .init(x: -45, y: -144), control2: .init(x: -21, y: -179))
            p.addCurve(to: .init(x: 38, y: -105), control1: .init(x: 28, y: -173), control2: .init(x: 45, y: -138))
            p.addCurve(to: .init(x: 111, y: -132), control1: .init(x: 56, y: -134), control2: .init(x: 95, y: -146))
            p.addCurve(to: .init(x: 97, y: -56), control1: .init(x: 128, y: -110), control2: .init(x: 118, y: -74))
            p.addCurve(to: .init(x: 177, y: -31), control1: .init(x: 136, y: -70), control2: .init(x: 174, y: -53))
            p.addCurve(to: .init(x: 110, y: 19), control1: .init(x: 177, y: -2), control2: .init(x: 146, y: 20))
            p.addCurve(to: .init(x: 152, y: 88), control1: .init(x: 145, y: 33), control2: .init(x: 164, y: 70))
            p.addCurve(to: .init(x: 72, y: 86), control1: .init(x: 134, y: 109), control2: .init(x: 96, y: 106))
            p.addCurve(to: .init(x: 61, y: 167), control1: .init(x: 91, y: 120), control2: .init(x: 81, y: 161))
            p.addCurve(to: .init(x: 0, y: 112), control1: .init(x: 33, y: 172), control2: .init(x: 5, y: 145))
            p.addCurve(to: .init(x: -59, y: 162), control1: .init(x: -7, y: 145), control2: .init(x: -40, y: 169))
            p.addCurve(to: .init(x: -72, y: 86), control1: .init(x: -82, y: 148), control2: .init(x: -86, y: 110))
            p.addCurve(to: .init(x: -156, y: 90), control1: .init(x: -104, y: 112), control2: .init(x: -146, y: 109))
            p.addCurve(to: .init(x: -110, y: 19), control1: .init(x: -165, y: 63), control2: .init(x: -144, y: 31))
            p.addCurve(to: .init(x: -173, y: -31), control1: .init(x: -148, y: 19), control2: .init(x: -178, y: -10))
            p.addCurve(to: .init(x: -97, y: -56), control1: .init(x: -163, y: -57), control2: .init(x: -126, y: -67))
            p.addCurve(to: .init(x: -114, y: -136), control1: .init(x: -127, y: -82), control2: .init(x: -131, y: -123))
            p.addCurve(to: .init(x: -38, y: -105), control1: .init(x: -90, y: -150), control2: .init(x: -54, y: -134))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addCurve(to: .init(x: -72, y: -130), control1: .init(x: -49, y: 23), control2: .init(x: -91, y: -48))
            p.addQuadCurve(to: .init(x: 7, y: -52), control: .init(x: -6, y: -100))
            p.addQuadCurve(to: .init(x: 0, y: 0), control: .init(x: 19, y: -27))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -162, y: 121))
            p.addCurve(to: .init(x: -165, y: -52), control1: .init(x: -271, y: 121), control2: .init(x: -282, y: -35))
            p.addCurve(to: .init(x: 53, y: -116), control1: .init(x: -146, y: -154), control2: .init(x: -26, y: -188))
            p.addCurve(to: .init(x: 180, y: -32), control1: .init(x: 122, y: -145), control2: .init(x: 179, y: -95))
            p.addCurve(to: .init(x: 163, y: 121), control1: .init(x: 284, y: -7), control2: .init(x: 260, y: 116))
            p.addQuadCurve(to: .init(x: -162, y: 121), control: .init(x: 6, y: 128))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -182, y: 96))
            p.addCurve(to: .init(x: -162, y: -31), control1: .init(x: -286, y: 91), control2: .init(x: -264, y: -25))
            p.addQuadCurve(to: .init(x: -66, y: -74), control: .init(x: -134, y: -90))
            p.addCurve(to: .init(x: 141, y: -33), control1: .init(x: -15, y: -173), control2: .init(x: 138, y: -129))
            p.addCurve(to: .init(x: 181, y: 96), control1: .init(x: 259, y: -58), control2: .init(x: 300, y: 88))
            p.addQuadCurve(to: .init(x: -182, y: 96), control: .init(x: -4, y: 104))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -143, y: 132))
            p.addCurve(to: .init(x: -134, y: -42), control1: .init(x: -261, y: 131), control2: .init(x: -265, y: -36))
            p.addCurve(to: .init(x: 117, y: -48), control1: .init(x: -92, y: -193), control2: .init(x: 95, y: -168))
            p.addCurve(to: .init(x: 145, y: 132), control1: .init(x: 248, y: -47), control2: .init(x: 258, y: 129))
            p.addQuadCurve(to: .init(x: -143, y: 132), control: .init(x: 15, y: 139))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -165, y: -52))
            p.addQuadCurve(to: .init(x: -94, y: -37), control: .init(x: -126, y: -59))
            p.move(to: .init(x: 53, y: -116))
            p.addQuadCurve(to: .init(x: 84, y: -68), control: .init(x: 79, y: -93))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -166, y: 67))
            p.addQuadCurve(to: .init(x: -91, y: 85), control: .init(x: -150, y: 88))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -95, y: 0))
            p.addLine(to: .init(x: 59, y: 0))
            p.addCurve(to: .init(x: 69, y: -52), control1: .init(x: 127, y: -2), control2: .init(x: 104, y: -74))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -52, y: 28))
            p.addLine(to: .init(x: 43, y: 28))
            p.addQuadCurve(to: .init(x: 80, y: 59), control: .init(x: 100, y: 30))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -181, y: -59))
            p.addQuadCurve(to: .init(x: 181, y: -59), control: .init(x: 0, y: -34))
            p.addLine(to: .init(x: 180, y: 142))
            p.addQuadCurve(to: .init(x: 157, y: 164), control: .init(x: 180, y: 164))
            p.addLine(to: .init(x: -156, y: 164))
            p.addQuadCurve(to: .init(x: -180, y: 142), control: .init(x: -180, y: 164))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -30, y: -47))
            p.addLine(to: .init(x: -30, y: 163))
            p.addLine(to: .init(x: 30, y: 163))
            p.addLine(to: .init(x: 30, y: -47))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -203, y: -97))
            p.addQuadCurve(to: .init(x: -182, y: -116), control: .init(x: -203, y: -116))
            p.addLine(to: .init(x: 184, y: -116))
            p.addQuadCurve(to: .init(x: 203, y: -95), control: .init(x: 203, y: -116))
            p.addLine(to: .init(x: 203, y: -48))
            p.addQuadCurve(to: .init(x: 188, y: -34), control: .init(x: 203, y: -34))
            p.addLine(to: .init(x: -188, y: -34))
            p.addQuadCurve(to: .init(x: -203, y: -48), control: .init(x: -203, y: -34))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -36, y: -116))
            p.addLine(to: .init(x: -36, y: -35))
            p.addLine(to: .init(x: 36, y: -35))
            p.addLine(to: .init(x: 36, y: -116))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -8, y: -119))
            p.addCurve(to: .init(x: -134, y: -161), control1: .init(x: -25, y: -210), control2: .init(x: -152, y: -237))
            p.addQuadCurve(to: .init(x: -8, y: -119), control: .init(x: -123, y: -116))
            p.closeSubpath()
            p.move(to: .init(x: 9, y: -118))
            p.addCurve(to: .init(x: 134, y: -159), control1: .init(x: 43, y: -230), control2: .init(x: 157, y: -222))
            p.addQuadCurve(to: .init(x: 9, y: -118), control: .init(x: 119, y: -116))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -26, y: -125))
            p.addQuadCurve(to: .init(x: 0, y: -157), control: .init(x: -29, y: -160))
            p.addQuadCurve(to: .init(x: 27, y: -118), control: .init(x: 31, y: -160))
            p.addLine(to: .init(x: -25, y: -118))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -39))
            p.addCurve(to: .init(x: -12, y: 53), control1: .init(x: -54, y: -111), control2: .init(x: -132, y: -24))
            p.addQuadCurve(to: .init(x: 11, y: 54), control: .init(x: 1, y: 62))
            p.addCurve(to: .init(x: 0, y: -39), control1: .init(x: 133, y: -25), control2: .init(x: 51, y: -112))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -181, y: -59))
            p.addCurve(to: .init(x: 181, y: -59), control1: .init(x: -163, y: -101), control2: .init(x: 158, y: -101))
            p.addQuadCurve(to: .init(x: -181, y: -59), control: .init(x: 0, y: -34))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -128, y: -76))
            p.addQuadCurve(to: .init(x: -108, y: -93), control: .init(x: -128, y: -93))
            p.addLine(to: .init(x: 108, y: -93))
            p.addQuadCurve(to: .init(x: 128, y: -76), control: .init(x: 128, y: -93))
            p.addLine(to: .init(x: 128, y: 72))
            p.addQuadCurve(to: .init(x: 108, y: 88), control: .init(x: 128, y: 88))
            p.addLine(to: .init(x: -108, y: 88))
            p.addQuadCurve(to: .init(x: -128, y: 72), control: .init(x: -128, y: 88))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -122, y: -85))
            p.addLine(to: .init(x: -9, y: -5))
            p.addQuadCurve(to: .init(x: 9, y: -5), control: .init(x: 0, y: 1))
            p.addLine(to: .init(x: 122, y: -85))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -183, y: -79))
            p.addQuadCurve(to: .init(x: 181, y: -79), control: .init(x: -10, y: -87))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -104, y: -44))
            p.addLine(to: .init(x: -104, y: 178))
            p.addCurve(to: .init(x: 104, y: 178), control1: .init(x: -102, y: 220), control2: .init(x: 103, y: 221))
            p.addLine(to: .init(x: 104, y: -44))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -104, y: -44))
            p.addCurve(to: .init(x: 104, y: -44), control1: .init(x: -105, y: -82), control2: .init(x: 106, y: -80))
            p.addCurve(to: .init(x: -104, y: -44), control1: .init(x: 105, y: -6), control2: .init(x: -105, y: -6))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -103, y: -39))
            p.addQuadCurve(to: .init(x: -27, y: -17), control: .init(x: -69, y: -16))
            p.addLine(to: .init(x: -27, y: 35))
            p.addCurve(to: .init(x: -66, y: 36), control1: .init(x: -27, y: 68), control2: .init(x: -66, y: 68))
            p.addLine(to: .init(x: -66, y: 14))
            p.addQuadCurve(to: .init(x: -103, y: 6), control: .init(x: -84, y: 18))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -46))
            p.addQuadCurve(to: .init(x: 2, y: -101), control: .init(x: -11, y: -79))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addCurve(to: .init(x: 15, y: -146), control1: .init(x: -78, y: -31), control2: .init(x: -28, y: -100))
            p.addCurve(to: .init(x: 52, y: -35), control1: .init(x: 10, y: -94), control2: .init(x: 71, y: -75))
            p.addQuadCurve(to: .init(x: 0, y: 0), control: .init(x: 42, y: -6))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -22, y: -25))
            p.addQuadCurve(to: .init(x: 3, y: -74), control: .init(x: -24, y: -50))
            p.addQuadCurve(to: .init(x: 17, y: -26), control: .init(x: 23, y: -51))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -236, y: 0))
            p.addQuadCurve(to: .init(x: -107, y: 70), control: .init(x: -240, y: 59))
            p.addQuadCurve(to: .init(x: -64, y: 94), control: .init(x: -71, y: 73))
            p.addLine(to: .init(x: 61, y: 94))
            p.addQuadCurve(to: .init(x: 112, y: 70), control: .init(x: 76, y: 71))
            p.addQuadCurve(to: .init(x: 236, y: 0), control: .init(x: 239, y: 52))
            p.addCurve(to: .init(x: -236, y: 0), control1: .init(x: 196, y: 48), control2: .init(x: -194, y: 48))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -236, y: 0))
            p.addCurve(to: .init(x: 236, y: 0), control1: .init(x: -225, y: -109), control2: .init(x: 224, y: -109))
            p.addCurve(to: .init(x: -236, y: 0), control1: .init(x: 196, y: 48), control2: .init(x: -194, y: 48))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -16, y: -16))
            p.addQuadCurve(to: .init(x: 42, y: -19), control: .init(x: 14, y: -12))
            p.addLine(to: .init(x: 43, y: 22))
            p.addQuadCurve(to: .init(x: 15, y: 32), control: .init(x: 33, y: 53))
            p.addLine(to: .init(x: 14, y: 7))
            p.addQuadCurve(to: .init(x: -16, y: -16), control: .init(x: -13, y: 12))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -84, y: -27))
            p.addQuadCurve(to: .init(x: 10, y: -16), control: .init(x: -45, y: -14))
            p.addLine(to: .init(x: 10, y: 19))
            p.addQuadCurve(to: .init(x: -21, y: 16), control: .init(x: -7, y: 49))
            p.addLine(to: .init(x: -21, y: 2))
            p.addQuadCurve(to: .init(x: -46, y: 22), control: .init(x: -39, y: 7))
            p.addLine(to: .init(x: -46, y: 77))
            p.addCurve(to: .init(x: -84, y: 66), control1: .init(x: -53, y: 100), control2: .init(x: -85, y: 90))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -43, y: -42))
            p.addQuadCurve(to: .init(x: 41, y: -43), control: .init(x: -2, y: -29))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -31, y: -218))
            p.addCurve(to: .init(x: -212, y: -16), control1: .init(x: -108, y: -210), control2: .init(x: -210, y: -144))
            p.addCurve(to: .init(x: 190, y: 108), control1: .init(x: -223, y: 198), control2: .init(x: 37, y: 301))
            p.addCurve(to: .init(x: 184, y: 85), control1: .init(x: 201, y: 93), control2: .init(x: 205, y: 78))
            p.addCurve(to: .init(x: -31, y: -218), control1: .init(x: 24, y: 148), control2: .init(x: -123, y: -46))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -163, y: -18))
            p.addQuadCurve(to: .init(x: -105, y: 106), control: .init(x: -167, y: 58))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -80, y: 120))
            p.addLine(to: .init(x: -73, y: 124))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -140, y: 0))
            p.addCurve(to: .init(x: 140, y: -4), control1: .init(x: -143, y: -185), control2: .init(x: 136, y: -190))
            p.addCurve(to: .init(x: -140, y: 0), control1: .init(x: 147, y: 178), control2: .init(x: -137, y: 192))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -89, y: -12))
            p.addQuadCurve(to: .init(x: -47, y: -58), control: .init(x: -72, y: -70))
            p.move(to: .init(x: -64, y: 33))
            p.addLine(to: .init(x: -55, y: 42))
            p.move(to: .init(x: 48, y: 71))
            p.addLine(to: .init(x: 62, y: 61))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -182, y: 96))
            p.addCurve(to: .init(x: -162, y: -31), control1: .init(x: -286, y: 91), control2: .init(x: -264, y: -25))
            p.addQuadCurve(to: .init(x: -66, y: -74), control: .init(x: -134, y: -90))
            p.addCurve(to: .init(x: 141, y: -33), control1: .init(x: -15, y: -173), control2: .init(x: 138, y: -129))
            p.addCurve(to: .init(x: 181, y: 96), control1: .init(x: 259, y: -58), control2: .init(x: 300, y: 88))
            p.addQuadCurve(to: .init(x: -182, y: 96), control: .init(x: -4, y: 104))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -27, y: -212))
            p.addCurve(to: .init(x: -19, y: 210), control1: .init(x: -271, y: -165), control2: .init(x: -264, y: 192))
            p.addQuadCurve(to: .init(x: -6, y: 177), control: .init(x: -1, y: 204))
            p.addQuadCurve(to: .init(x: -13, y: -188), control: .init(x: -66, y: 3))
            p.addQuadCurve(to: .init(x: -27, y: -212), control: .init(x: -10, y: -213))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -173, y: 87))
            p.addCurve(to: .init(x: -143, y: -29), control1: .init(x: -262, y: 81), control2: .init(x: -237, y: -37))
            p.addCurve(to: .init(x: 89, y: -45), control1: .init(x: -107, y: -126), control2: .init(x: 31, y: -152))
            p.addCurve(to: .init(x: 152, y: 89), control1: .init(x: 191, y: -86), control2: .init(x: 268, y: 69))
            p.addQuadCurve(to: .init(x: -173, y: 87), control: .init(x: -14, y: 97))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -22, y: -190))
            p.addQuadCurve(to: .init(x: 24, y: -187), control: .init(x: 0, y: -231))
            p.addLine(to: .init(x: 74, y: -91))
            p.addLine(to: .init(x: 182, y: -75))
            p.addQuadCurve(to: .init(x: 195, y: -29), control: .init(x: 231, y: -67))
            p.addLine(to: .init(x: 118, y: 49))
            p.addLine(to: .init(x: 137, y: 159))
            p.addQuadCurve(to: .init(x: 99, y: 181), control: .init(x: 142, y: 204))
            p.addLine(to: .init(x: -3, y: 128))
            p.addLine(to: .init(x: -106, y: 181))
            p.addQuadCurve(to: .init(x: -141, y: 150), control: .init(x: -151, y: 201))
            p.addLine(to: .init(x: -123, y: 48))
            p.addLine(to: .init(x: -202, y: -34))
            p.addQuadCurve(to: .init(x: -185, y: -79), control: .init(x: -235, y: -72))
            p.addLine(to: .init(x: -76, y: -93))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -139, y: -41))
            p.addLine(to: .init(x: -53, y: -54))
            p.addLine(to: .init(x: -20, y: -115))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -215, y: 100))
            p.addQuadCurve(to: .init(x: 69, y: -5), control: .init(x: -82, y: -14))
            p.move(to: .init(x: -151, y: 142))
            p.addQuadCurve(to: .init(x: 60, y: 49), control: .init(x: -53, y: 49))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -174, y: 143))
            p.addQuadCurve(to: .init(x: 75, y: 39), control: .init(x: -76, y: 58))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -140, y: 0))
            p.addCurve(to: .init(x: 140, y: -4), control1: .init(x: -143, y: -185), control2: .init(x: 136, y: -190))
            p.addCurve(to: .init(x: -140, y: 0), control1: .init(x: 147, y: 178), control2: .init(x: -137, y: 192))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -175))
            p.addLine(to: .init(x: 2, y: -224))
            p.move(to: .init(x: 101, y: -141))
            p.addLine(to: .init(x: 132, y: -187))
            p.move(to: .init(x: 167, y: -54))
            p.addLine(to: .init(x: 220, y: -72))
            p.move(to: .init(x: 169, y: 53))
            p.addLine(to: .init(x: 207, y: 67))
            p.move(to: .init(x: -164, y: 54))
            p.addLine(to: .init(x: -207, y: 71))
            p.move(to: .init(x: -165, y: -55))
            p.addLine(to: .init(x: -214, y: -72))
            p.move(to: .init(x: -103, y: -141))
            p.addLine(to: .init(x: -132, y: -183))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -237, y: 2))
            p.addCurve(to: .init(x: -127, y: -97), control1: .init(x: -196, y: -69), control2: .init(x: -166, y: -103))
            p.addQuadCurve(to: .init(x: -39, y: -57), control: .init(x: -88, y: -93))
            p.addQuadCurve(to: .init(x: 127, y: 23), control: .init(x: 17, y: -9))
            p.addQuadCurve(to: .init(x: -237, y: 2), control: .init(x: -55, y: 65))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -190, y: 28))
            p.addCurve(to: .init(x: 107, y: -113), control1: .init(x: -53, y: 10), control2: .init(x: 33, y: -135))
            p.addQuadCurve(to: .init(x: 153, y: -86), control: .init(x: 128, y: -108))
            p.addQuadCurve(to: .init(x: 240, y: 6), control: .init(x: 203, y: -48))
            p.addQuadCurve(to: .init(x: -190, y: 28), control: .init(x: 40, y: 77))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -245, y: 0))
            p.addQuadCurve(to: .init(x: -131, y: -2), control: .init(x: -186, y: -20))
            p.addQuadCurve(to: .init(x: -16, y: -3), control: .init(x: -69, y: 17))
            p.addQuadCurve(to: .init(x: 104, y: 0), control: .init(x: 45, y: -22))
            p.addQuadCurve(to: .init(x: 240, y: -3), control: .init(x: 171, y: 19))
            p.move(to: .init(x: -157, y: 54))
            p.addQuadCurve(to: .init(x: -30, y: 52), control: .init(x: -83, y: 35))
            p.addQuadCurve(to: .init(x: 120, y: 51), control: .init(x: 35, y: 68))
            p.move(to: .init(x: -69, y: 101))
            p.addQuadCurve(to: .init(x: 52, y: 102), control: .init(x: -10, y: 89))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -231, y: 0))
            p.addQuadCurve(to: .init(x: 109, y: -5), control: .init(x: -102, y: -156))
            p.addQuadCurve(to: .init(x: 45, y: 37), control: .init(x: 122, y: 23))
            p.addQuadCurve(to: .init(x: -231, y: 0), control: .init(x: -107, y: 44))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -217, y: 12))
            p.addQuadCurve(to: .init(x: 39, y: -41), control: .init(x: -46, y: 23))
            p.addQuadCurve(to: .init(x: 231, y: 7), control: .init(x: 138, y: -109))
            p.addQuadCurve(to: .init(x: -217, y: 12), control: .init(x: 70, y: 104))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addQuadCurve(to: .init(x: 13, y: -95), control: .init(x: -11, y: -48))
            p.move(to: .init(x: -6, y: -38))
            p.addQuadCurve(to: .init(x: -57, y: -84), control: .init(x: -53, y: -48))
            p.addQuadCurve(to: .init(x: -6, y: -38), control: .init(x: -15, y: -80))
            p.move(to: .init(x: 1, y: -24))
            p.addQuadCurve(to: .init(x: 61, y: -70), control: .init(x: 53, y: -31))
            p.addQuadCurve(to: .init(x: 1, y: -24), control: .init(x: 12, y: -69))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 102, y: 140))
            p.addLine(to: .init(x: 133, y: 184))
            p.move(to: .init(x: 0, y: 173))
            p.addLine(to: .init(x: 0, y: 232))
            p.move(to: .init(x: -102, y: 140))
            p.addLine(to: .init(x: -130, y: 180))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -162, y: 121))
            p.addCurve(to: .init(x: -165, y: -52), control1: .init(x: -271, y: 121), control2: .init(x: -282, y: -35))
            p.addCurve(to: .init(x: 53, y: -116), control1: .init(x: -146, y: -154), control2: .init(x: -26, y: -188))
            p.addCurve(to: .init(x: 180, y: -32), control1: .init(x: 122, y: -145), control2: .init(x: 179, y: -95))
            p.addCurve(to: .init(x: 163, y: 121), control1: .init(x: 284, y: -7), control2: .init(x: 260, y: 116))
            p.addQuadCurve(to: .init(x: -162, y: 121), control: .init(x: 6, y: 128))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -182, y: 96))
            p.addCurve(to: .init(x: -162, y: -31), control1: .init(x: -286, y: 91), control2: .init(x: -264, y: -25))
            p.addQuadCurve(to: .init(x: -66, y: -74), control: .init(x: -134, y: -90))
            p.addCurve(to: .init(x: 141, y: -33), control1: .init(x: -15, y: -173), control2: .init(x: 138, y: -129))
            p.addCurve(to: .init(x: 181, y: 96), control1: .init(x: 259, y: -58), control2: .init(x: 300, y: 88))
            p.addQuadCurve(to: .init(x: -182, y: 96), control: .init(x: -4, y: 104))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -143, y: 132))
            p.addCurve(to: .init(x: -134, y: -42), control1: .init(x: -261, y: 131), control2: .init(x: -265, y: -36))
            p.addCurve(to: .init(x: 117, y: -48), control1: .init(x: -92, y: -193), control2: .init(x: 95, y: -168))
            p.addCurve(to: .init(x: 145, y: 132), control1: .init(x: 248, y: -47), control2: .init(x: 258, y: 129))
            p.addQuadCurve(to: .init(x: -143, y: 132), control: .init(x: 15, y: 139))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -4, y: -48))
            p.addQuadCurve(to: .init(x: 8, y: -45), control: .init(x: 1, y: -58))
            p.addCurve(to: .init(x: 5, y: 39), control1: .init(x: 25, y: -19), control2: .init(x: 54, y: 32))
            p.addCurve(to: .init(x: -4, y: -48), control1: .init(x: -52, y: 42), control2: .init(x: -26, y: -18))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -169, y: 0))
            p.addCurve(to: .init(x: 173, y: 0), control1: .init(x: -164, y: -51), control2: .init(x: 169, y: -53))
            p.addCurve(to: .init(x: -169, y: 0), control1: .init(x: 171, y: 57), control2: .init(x: -167, y: 54))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -79, y: -1))
            p.addQuadCurve(to: .init(x: 65, y: 0), control: .init(x: -14, y: 13))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -165, y: -52))
            p.addQuadCurve(to: .init(x: -94, y: -37), control: .init(x: -126, y: -59))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -56, y: -1))
            p.addCurve(to: .init(x: 56, y: -1), control1: .init(x: -53, y: -17), control2: .init(x: 53, y: -17))
            p.addCurve(to: .init(x: -56, y: -1), control1: .init(x: 56, y: 15), control2: .init(x: -54, y: 15))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -202, y: -56))
            p.addQuadCurve(to: .init(x: -199, y: 108), control: .init(x: -207, y: 39))
            p.addCurve(to: .init(x: 199, y: 107), control1: .init(x: -183, y: 184), control2: .init(x: 178, y: 178))
            p.addQuadCurve(to: .init(x: 201, y: -60), control: .init(x: 205, y: 51))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -200, y: 29))
            p.addCurve(to: .init(x: 201, y: 25), control1: .init(x: -138, y: 93), control2: .init(x: 138, y: 83))
            p.addLine(to: .init(x: 200, y: 66))
            p.addCurve(to: .init(x: -200, y: 70), control1: .init(x: 141, y: 123), control2: .init(x: -141, y: 129))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -205, y: -61))
            p.addCurve(to: .init(x: 206, y: -65), control1: .init(x: -210, y: -152), control2: .init(x: 200, y: -158))
            p.addQuadCurve(to: .init(x: 181, y: 3), control: .init(x: 213, y: 11))
            p.addCurve(to: .init(x: 125, y: 36), control1: .init(x: 151, y: -13), control2: .init(x: 154, y: 48))
            p.addCurve(to: .init(x: 80, y: 7), control1: .init(x: 99, y: 30), control2: .init(x: 122, y: -3))
            p.addQuadCurve(to: .init(x: 31, y: 16), control: .init(x: 54, y: 24))
            p.addCurve(to: .init(x: -11, y: 55), control1: .init(x: 8, y: 10), control2: .init(x: 20, y: 63))
            p.addCurve(to: .init(x: -56, y: 18), control1: .init(x: -39, y: 48), control2: .init(x: -13, y: 13))
            p.addQuadCurve(to: .init(x: -95, y: 9), control: .init(x: -83, y: 25))
            p.addCurve(to: .init(x: -138, y: 26), control1: .init(x: -121, y: -10), control2: .init(x: -105, y: 32))
            p.addCurve(to: .init(x: -180, y: -3), control1: .init(x: -166, y: 22), control2: .init(x: -140, y: -9))
            p.addQuadCurve(to: .init(x: -205, y: -61), control: .init(x: -213, y: 2))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -202, y: -63))
            p.addCurve(to: .init(x: 204, y: -64), control1: .init(x: -163, y: 5), control2: .init(x: 153, y: 3))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -20, y: -92))
            p.addQuadCurve(to: .init(x: 0, y: -104), control: .init(x: -20, y: -104))
            p.addQuadCurve(to: .init(x: 20, y: -92), control: .init(x: 20, y: -104))
            p.addLine(to: .init(x: 20, y: 0))
            p.addQuadCurve(to: .init(x: -20, y: 0), control: .init(x: 0, y: 13))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -18, y: -24))
            p.addLine(to: .init(x: 18, y: -47))
            p.move(to: .init(x: -18, y: -65))
            p.addLine(to: .init(x: 18, y: -86))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 1))
            p.addCurve(to: .init(x: 7, y: -66), control1: .init(x: -38, y: -10), control2: .init(x: -14, y: -42))
            p.addCurve(to: .init(x: 7, y: 0), control1: .init(x: 5, y: -37), control2: .init(x: 39, y: -16))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 16))
            p.addCurve(to: .init(x: -13, y: -79), control1: .init(x: -39, y: -2), control2: .init(x: -69, y: -82))
            p.addCurve(to: .init(x: 28, y: -8), control1: .init(x: 42, y: -91), control2: .init(x: 60, y: -55))
            p.addQuadCurve(to: .init(x: 0, y: 16), control: .init(x: 10, y: 20))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -40, y: -80))
            p.addQuadCurve(to: .init(x: -7, y: -80), control: .init(x: -21, y: -96))
            p.addLine(to: .init(x: 0, y: -99))
            p.addLine(to: .init(x: 10, y: -78))
            p.addQuadCurve(to: .init(x: 42, y: -72), control: .init(x: 28, y: -91))
            p.addQuadCurve(to: .init(x: 11, y: -61), control: .init(x: 29, y: -59))
            p.addLine(to: .init(x: -3, y: -47))
            p.addLine(to: .init(x: -14, y: -64))
            p.addQuadCurve(to: .init(x: -40, y: -80), control: .init(x: -33, y: -59))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -103))
            p.addLine(to: .init(x: -2, y: -119))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -15, y: -37))
            p.addLine(to: .init(x: -14, y: -34))
            p.move(to: .init(x: 14, y: -43))
            p.addLine(to: .init(x: 15, y: -40))
            p.move(to: .init(x: 1, y: -14))
            p.addLine(to: .init(x: 1, y: -11))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -4, y: -90))
            p.addCurve(to: .init(x: -135, y: -21), control1: .init(x: -52, y: -135), control2: .init(x: -128, y: -99))
            p.addCurve(to: .init(x: -14, y: 128), control1: .init(x: -145, y: 71), control2: .init(x: -83, y: 132))
            p.addCurve(to: .init(x: 131, y: -24), control1: .init(x: 60, y: 138), control2: .init(x: 140, y: 65))
            p.addCurve(to: .init(x: 16, y: -99), control1: .init(x: 125, y: -94), control2: .init(x: 58, y: -132))
            p.addQuadCurve(to: .init(x: -4, y: -90), control: .init(x: 5, y: -89))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -91, y: -11))
            p.addQuadCurve(to: .init(x: -54, y: -60), control: .init(x: -88, y: -52))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -43, y: -91))
            p.addQuadCurve(to: .init(x: 38, y: -93), control: .init(x: -8, y: -55))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addQuadCurve(to: .init(x: 143, y: -50), control: .init(x: 37, y: -94))
            p.addLine(to: .init(x: 201, y: -25))
            p.addQuadCurve(to: .init(x: 121, y: 17), control: .init(x: 151, y: 14))
            p.addLine(to: .init(x: 128, y: 21))
            p.addQuadCurve(to: .init(x: 0, y: 0), control: .init(x: 42, y: 46))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addQuadCurve(to: .init(x: 122, y: -20), control: .init(x: 46, y: -23))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -255, y: 0))
            p.addQuadCurve(to: .init(x: 0, y: 99), control: .init(x: -232, y: 106))
            p.addQuadCurve(to: .init(x: 255, y: 0), control: .init(x: 206, y: 101))
            p.addQuadCurve(to: .init(x: -255, y: 0), control: .init(x: 0, y: 69))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -255, y: 0))
            p.addCurve(to: .init(x: 255, y: 0), control1: .init(x: -212, y: -84), control2: .init(x: 211, y: -84))
            p.addCurve(to: .init(x: -255, y: 0), control1: .init(x: 181, y: 63), control2: .init(x: -186, y: 65))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -143, y: 30))
            p.addQuadCurve(to: .init(x: -11, y: 8), control: .init(x: -71, y: 6))
            p.addQuadCurve(to: .init(x: 144, y: -35), control: .init(x: 79, y: -2))
            p.move(to: .init(x: -32, y: 9))
            p.addLine(to: .init(x: -55, y: -19))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 145, y: -66))
            p.addCurve(to: .init(x: 132, y: 79), control1: .init(x: 272, y: -156), control2: .init(x: 306, y: 55))
            p.addLine(to: .init(x: 131, y: 33))
            p.addCurve(to: .init(x: 151, y: -29), control1: .init(x: 236, y: 15), control2: .init(x: 230, y: -65))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -175, y: -101))
            p.addCurve(to: .init(x: -62, y: 135), control1: .init(x: -177, y: 39), control2: .init(x: -125, y: 128))
            p.addQuadCurve(to: .init(x: 64, y: 134), control: .init(x: -2, y: 144))
            p.addCurve(to: .init(x: 173, y: -101), control1: .init(x: 143, y: 117), control2: .init(x: 174, y: 12))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -175, y: -101))
            p.addCurve(to: .init(x: 173, y: -101), control1: .init(x: -176, y: -188), control2: .init(x: 176, y: -188))
            p.addCurve(to: .init(x: -175, y: -101), control1: .init(x: 172, y: -15), control2: .init(x: -176, y: -15))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -150, y: -92))
            p.addCurve(to: .init(x: 149, y: -92), control1: .init(x: -141, y: -154), control2: .init(x: 141, y: -154))
            p.addCurve(to: .init(x: -150, y: -92), control1: .init(x: 128, y: -39), control2: .init(x: -125, y: -40))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -1, y: -65))
            p.addCurve(to: .init(x: 0, y: -111), control1: .init(x: -130, y: -107), control2: .init(x: -49, y: -138))
            p.addCurve(to: .init(x: -1, y: -65), control1: .init(x: 54, y: -141), control2: .init(x: 117, y: -102))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -241, y: 0))
            p.addCurve(to: .init(x: 241, y: 0), control1: .init(x: -235, y: -77), control2: .init(x: 235, y: -78))
            p.addCurve(to: .init(x: -241, y: 0), control1: .init(x: 235, y: 88), control2: .init(x: -224, y: 89))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -6, y: 0))
            p.addCurve(to: .init(x: 9, y: -111), control1: .init(x: 32, y: -40), control2: .init(x: -47, y: -64))
            p.addCurve(to: .init(x: 5, y: 2), control1: .init(x: -27, y: -59), control2: .init(x: 51, y: -41))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -73, y: -4))
            p.addQuadCurve(to: .init(x: -43, y: -61), control: .init(x: -74, y: -40))
            p.addQuadCurve(to: .init(x: -7, y: -70), control: .init(x: -28, y: -76))
            p.addQuadCurve(to: .init(x: 51, y: -51), control: .init(x: 25, y: -82))
            p.addQuadCurve(to: .init(x: 70, y: -1), control: .init(x: 79, y: -29))
            p.addQuadCurve(to: .init(x: 45, y: 55), control: .init(x: 80, y: 27))
            p.addQuadCurve(to: .init(x: -10, y: 70), control: .init(x: 21, y: 77))
            p.addQuadCurve(to: .init(x: -62, y: 40), control: .init(x: -43, y: 76))
            p.addQuadCurve(to: .init(x: -73, y: -4), control: .init(x: -77, y: 22))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -33, y: -17))
            p.addLine(to: .init(x: -27, y: -12))
            p.move(to: .init(x: 20, y: -37))
            p.addLine(to: .init(x: 22, y: -35))
            p.move(to: .init(x: 31, y: 12))
            p.addLine(to: .init(x: 26, y: 19))
            p.move(to: .init(x: -20, y: 36))
            p.addLine(to: .init(x: -19, y: 36))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -114, y: -6))
            p.addQuadCurve(to: .init(x: -79, y: 54), control: .init(x: -105, y: 39))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -5))
            p.addQuadCurve(to: .init(x: 0, y: -40), control: .init(x: -12, y: -24))
            p.addQuadCurve(to: .init(x: 0, y: -5), control: .init(x: 13, y: -24))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -15, y: 0))
            p.addQuadCurve(to: .init(x: 1, y: -17), control: .init(x: -14, y: -20))
            p.addQuadCurve(to: .init(x: 16, y: 1), control: .init(x: 16, y: -17))
            p.addQuadCurve(to: .init(x: -2, y: 16), control: .init(x: 13, y: 17))
            p.addQuadCurve(to: .init(x: -15, y: 0), control: .init(x: -15, y: 15))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -117))
            p.addCurve(to: .init(x: -190, y: 27), control1: .init(x: -93, y: -259), control2: .init(x: -276, y: -129))
            p.addQuadCurve(to: .init(x: 0, y: 201), control: .init(x: -146, y: 106))
            p.addLine(to: .init(x: -27, y: 80))
            p.addLine(to: .init(x: 15, y: 12))
            p.addLine(to: .init(x: -34, y: -43))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -117))
            p.addCurve(to: .init(x: 194, y: 22), control1: .init(x: 89, y: -258), control2: .init(x: 272, y: -141))
            p.addQuadCurve(to: .init(x: 0, y: 201), control: .init(x: 150, y: 109))
            p.addLine(to: .init(x: -27, y: 80))
            p.addLine(to: .init(x: 15, y: 12))
            p.addLine(to: .init(x: -34, y: -43))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -156, y: -55))
            p.addQuadCurve(to: .init(x: -103, y: -115), control: .init(x: -151, y: -106))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -75, y: -57))
            p.addLine(to: .init(x: 17, y: -37))
            p.move(to: .init(x: -35, y: 35))
            p.addLine(to: .init(x: 56, y: 8))
            p.move(to: .init(x: -55, y: 99))
            p.addLine(to: .init(x: 24, y: 76))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -99, y: -48))
            p.addQuadCurve(to: .init(x: 96, y: -48), control: .init(x: -6, y: -42))
            p.addCurve(to: .init(x: 99, y: 49), control1: .init(x: 155, y: -50), control2: .init(x: 156, y: 48))
            p.addQuadCurve(to: .init(x: -98, y: 49), control: .init(x: -2, y: 44))
            p.addCurve(to: .init(x: -99, y: -48), control1: .init(x: -155, y: 51), control2: .init(x: -158, y: -50))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -39, y: -43))
            p.addQuadCurve(to: .init(x: -38, y: 44), control: .init(x: -30, y: 0))
            p.move(to: .init(x: 39, y: -43))
            p.addQuadCurve(to: .init(x: 39, y: 44), control: .init(x: 48, y: 0))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -87, y: 0))
            p.addLine(to: .init(x: -84, y: 0))
            p.move(to: .init(x: 85, y: 0))
            p.addLine(to: .init(x: 88, y: 0))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -25))
            p.addCurve(to: .init(x: 0, y: 54), control1: .init(x: -39, y: -77), control2: .init(x: -104, y: -10))
            p.addCurve(to: .init(x: 0, y: -25), control1: .init(x: 97, y: -9), control2: .init(x: 44, y: -74))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -21, y: -10))
            p.addLine(to: .init(x: -19, y: -10))
            p.move(to: .init(x: 16, y: 12))
            p.addLine(to: .init(x: 18, y: 12))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addCurve(to: .init(x: -173, y: -143), control1: .init(x: -74, y: 13), control2: .init(x: -159, y: -66))
            p.addCurve(to: .init(x: 0, y: 0), control1: .init(x: -62, y: -155), control2: .init(x: 8, y: -104))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addCurve(to: .init(x: 179, y: -122), control1: .init(x: 31, y: -118), control2: .init(x: 119, y: -75))
            p.addQuadCurve(to: .init(x: 0, y: 0), control: .init(x: 156, y: -4))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addCurve(to: .init(x: 43, y: -180), control1: .init(x: -76, y: -70), control2: .init(x: 8, y: -150))
            p.addQuadCurve(to: .init(x: 0, y: 0), control: .init(x: 87, y: -64))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -133, y: 1))
            p.addLine(to: .init(x: -105, y: 111))
            p.addCurve(to: .init(x: 104, y: 113), control1: .init(x: -97, y: 155), control2: .init(x: 95, y: 155))
            p.addLine(to: .init(x: 133, y: 1))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -155, y: -23))
            p.addQuadCurve(to: .init(x: -130, y: -38), control: .init(x: -155, y: -43))
            p.addQuadCurve(to: .init(x: 131, y: -38), control: .init(x: 0, y: -27))
            p.addQuadCurve(to: .init(x: 155, y: -20), control: .init(x: 156, y: -40))
            p.addLine(to: .init(x: 152, y: 8))
            p.addQuadCurve(to: .init(x: -144, y: 20), control: .init(x: 151, y: 35))
            p.addQuadCurve(to: .init(x: -155, y: -23), control: .init(x: -155, y: 17))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -56, y: -14))
            p.addQuadCurve(to: .init(x: 55, y: -14), control: .init(x: 1, y: -3))
            p.addLine(to: .init(x: 51, y: 17))
            p.addQuadCurve(to: .init(x: -51, y: 17), control: .init(x: -4, y: 29))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -30, y: 16))
            p.addQuadCurve(to: .init(x: -84, y: 67), control: .init(x: -61, y: 60))
            p.move(to: .init(x: 19, y: 17))
            p.addQuadCurve(to: .init(x: 61, y: 72), control: .init(x: 26, y: 47))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -113, y: 42))
            p.addQuadCurve(to: .init(x: 112, y: 42), control: .init(x: 0, y: 61))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -6, y: -8))
            p.addQuadCurve(to: .init(x: -107, y: -90), control: .init(x: -44, y: -66))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 7, y: -6))
            p.addQuadCurve(to: .init(x: 102, y: -64), control: .init(x: 47, y: -46))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addCurve(to: .init(x: -102, y: -151), control1: .init(x: -37, y: -32), control2: .init(x: -124, y: -88))
            p.addCurve(to: .init(x: -2, y: -158), control1: .init(x: -88, y: -199), control2: .init(x: -28, y: -197))
            p.addCurve(to: .init(x: 99, y: -119), control1: .init(x: 44, y: -217), control2: .init(x: 110, y: -178))
            p.addQuadCurve(to: .init(x: 0, y: 0), control: .init(x: 92, y: -62))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -21))
            p.addQuadCurve(to: .init(x: 5, y: -100), control: .init(x: -9, y: -52))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -181, y: 0))
            p.addQuadCurve(to: .init(x: 0, y: -37), control: .init(x: -99, y: -82))
            p.addQuadCurve(to: .init(x: 187, y: 4), control: .init(x: 98, y: -95))
            p.addQuadCurve(to: .init(x: -181, y: 0), control: .init(x: 12, y: 52))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -20, y: 0))
            p.addCurve(to: .init(x: 20, y: -2), control1: .init(x: -21, y: -25), control2: .init(x: 17, y: -28))
            p.addCurve(to: .init(x: -20, y: 0), control1: .init(x: 23, y: 25), control2: .init(x: -19, y: 29))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -107, y: -5))
            p.addCurve(to: .init(x: 108, y: -10), control1: .init(x: -110, y: -131), control2: .init(x: 91, y: -148))
            p.addCurve(to: .init(x: -7, y: 99), control1: .init(x: 117, y: 59), control2: .init(x: 70, y: 101))
            p.addCurve(to: .init(x: -107, y: -5), control1: .init(x: -71, y: 98), control2: .init(x: -110, y: 62))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -70, y: -17))
            p.addQuadCurve(to: .init(x: -30, y: -57), control: .init(x: -62, y: -48))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -15, y: -14))
            p.addLine(to: .init(x: -12, y: 133))
            p.addQuadCurve(to: .init(x: 13, y: 135), control: .init(x: 0, y: 157))
            p.addLine(to: .init(x: 15, y: -10))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -247, y: 0))
            p.addCurve(to: .init(x: 247, y: 0), control1: .init(x: -223, y: -103), control2: .init(x: 232, y: -104))
            p.addCurve(to: .init(x: -247, y: 0), control1: .init(x: 223, y: 107), control2: .init(x: -227, y: 103))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -247, y: 0))
            p.addQuadCurve(to: .init(x: -70, y: 104), control: .init(x: -236, y: 99))
            p.addLine(to: .init(x: 69, y: 104))
            p.addQuadCurve(to: .init(x: 247, y: 0), control: .init(x: 230, y: 96))
            p.addCurve(to: .init(x: -247, y: 0), control1: .init(x: 223, y: 107), control2: .init(x: -227, y: 103))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -140, y: 0))
            p.addCurve(to: .init(x: 140, y: -4), control1: .init(x: -143, y: -185), control2: .init(x: 136, y: -190))
            p.addCurve(to: .init(x: -140, y: 0), control1: .init(x: 147, y: 178), control2: .init(x: -137, y: 192))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -175))
            p.addLine(to: .init(x: 2, y: -224))
            p.move(to: .init(x: 101, y: -141))
            p.addLine(to: .init(x: 132, y: -187))
            p.move(to: .init(x: 167, y: -54))
            p.addLine(to: .init(x: 220, y: -72))
            p.move(to: .init(x: 169, y: 53))
            p.addLine(to: .init(x: 207, y: 67))
            p.move(to: .init(x: -164, y: 54))
            p.addLine(to: .init(x: -207, y: 71))
            p.move(to: .init(x: -165, y: -55))
            p.addLine(to: .init(x: -214, y: -72))
            p.move(to: .init(x: -103, y: -141))
            p.addLine(to: .init(x: -132, y: -183))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -237, y: 2))
            p.addCurve(to: .init(x: -127, y: -97), control1: .init(x: -196, y: -69), control2: .init(x: -166, y: -103))
            p.addQuadCurve(to: .init(x: -39, y: -57), control: .init(x: -88, y: -93))
            p.addQuadCurve(to: .init(x: 127, y: 23), control: .init(x: 17, y: -9))
            p.addQuadCurve(to: .init(x: -237, y: 2), control: .init(x: -55, y: 65))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -190, y: 28))
            p.addCurve(to: .init(x: 107, y: -113), control1: .init(x: -53, y: 10), control2: .init(x: 33, y: -135))
            p.addQuadCurve(to: .init(x: 153, y: -86), control: .init(x: 128, y: -108))
            p.addQuadCurve(to: .init(x: 240, y: 6), control: .init(x: 203, y: -48))
            p.addQuadCurve(to: .init(x: -190, y: 28), control: .init(x: 40, y: 77))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -245, y: 0))
            p.addQuadCurve(to: .init(x: -131, y: -2), control: .init(x: -186, y: -20))
            p.addQuadCurve(to: .init(x: -16, y: -3), control: .init(x: -69, y: 17))
            p.addQuadCurve(to: .init(x: 104, y: 0), control: .init(x: 45, y: -22))
            p.addQuadCurve(to: .init(x: 240, y: -3), control: .init(x: 171, y: 19))
            p.move(to: .init(x: -157, y: 54))
            p.addQuadCurve(to: .init(x: -30, y: 52), control: .init(x: -83, y: 35))
            p.addQuadCurve(to: .init(x: 120, y: 51), control: .init(x: 35, y: 68))
            p.move(to: .init(x: -69, y: 101))
            p.addQuadCurve(to: .init(x: 52, y: 102), control: .init(x: -10, y: 89))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -231, y: 0))
            p.addQuadCurve(to: .init(x: 109, y: -5), control: .init(x: -102, y: -156))
            p.addQuadCurve(to: .init(x: 45, y: 37), control: .init(x: 122, y: 23))
            p.addQuadCurve(to: .init(x: -231, y: 0), control: .init(x: -107, y: 44))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -217, y: 12))
            p.addQuadCurve(to: .init(x: 39, y: -41), control: .init(x: -46, y: 23))
            p.addQuadCurve(to: .init(x: 231, y: 7), control: .init(x: 138, y: -109))
            p.addQuadCurve(to: .init(x: -217, y: 12), control: .init(x: 70, y: 104))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: 0))
            p.addQuadCurve(to: .init(x: 13, y: -95), control: .init(x: -11, y: -48))
            p.move(to: .init(x: -6, y: -38))
            p.addQuadCurve(to: .init(x: -57, y: -84), control: .init(x: -53, y: -48))
            p.addQuadCurve(to: .init(x: -6, y: -38), control: .init(x: -15, y: -80))
            p.move(to: .init(x: 1, y: -24))
            p.addQuadCurve(to: .init(x: 61, y: -70), control: .init(x: 53, y: -31))
            p.addQuadCurve(to: .init(x: 1, y: -24), control: .init(x: 12, y: -69))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 102, y: 140))
            p.addLine(to: .init(x: 133, y: 184))
            p.move(to: .init(x: 0, y: 173))
            p.addLine(to: .init(x: 0, y: 232))
            p.move(to: .init(x: -102, y: 140))
            p.addLine(to: .init(x: -130, y: 180))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -162, y: 121))
            p.addCurve(to: .init(x: -165, y: -52), control1: .init(x: -271, y: 121), control2: .init(x: -282, y: -35))
            p.addCurve(to: .init(x: 53, y: -116), control1: .init(x: -146, y: -154), control2: .init(x: -26, y: -188))
            p.addCurve(to: .init(x: 180, y: -32), control1: .init(x: 122, y: -145), control2: .init(x: 179, y: -95))
            p.addCurve(to: .init(x: 163, y: 121), control1: .init(x: 284, y: -7), control2: .init(x: 260, y: 116))
            p.addQuadCurve(to: .init(x: -162, y: 121), control: .init(x: 6, y: 128))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -182, y: 96))
            p.addCurve(to: .init(x: -162, y: -31), control1: .init(x: -286, y: 91), control2: .init(x: -264, y: -25))
            p.addQuadCurve(to: .init(x: -66, y: -74), control: .init(x: -134, y: -90))
            p.addCurve(to: .init(x: 141, y: -33), control1: .init(x: -15, y: -173), control2: .init(x: 138, y: -129))
            p.addCurve(to: .init(x: 181, y: 96), control1: .init(x: 259, y: -58), control2: .init(x: 300, y: 88))
            p.addQuadCurve(to: .init(x: -182, y: 96), control: .init(x: -4, y: 104))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -143, y: 132))
            p.addCurve(to: .init(x: -134, y: -42), control1: .init(x: -261, y: 131), control2: .init(x: -265, y: -36))
            p.addCurve(to: .init(x: 117, y: -48), control1: .init(x: -92, y: -193), control2: .init(x: 95, y: -168))
            p.addCurve(to: .init(x: 145, y: 132), control1: .init(x: 248, y: -47), control2: .init(x: 258, y: 129))
            p.addQuadCurve(to: .init(x: -143, y: 132), control: .init(x: 15, y: 139))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -165, y: -52))
            p.addQuadCurve(to: .init(x: -94, y: -37), control: .init(x: -126, y: -59))
            p.move(to: .init(x: 53, y: -116))
            p.addQuadCurve(to: .init(x: 84, y: -68), control: .init(x: 79, y: -93))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -166, y: 67))
            p.addQuadCurve(to: .init(x: -91, y: 85), control: .init(x: -150, y: 88))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -95, y: 0))
            p.addLine(to: .init(x: 59, y: 0))
            p.addCurve(to: .init(x: 69, y: -52), control1: .init(x: 127, y: -2), control2: .init(x: 104, y: -74))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -52, y: 28))
            p.addLine(to: .init(x: 43, y: 28))
            p.addQuadCurve(to: .init(x: 80, y: 59), control: .init(x: 100, y: 30))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -31, y: -218))
            p.addCurve(to: .init(x: -212, y: -16), control1: .init(x: -108, y: -210), control2: .init(x: -210, y: -144))
            p.addCurve(to: .init(x: 190, y: 108), control1: .init(x: -223, y: 198), control2: .init(x: 37, y: 301))
            p.addCurve(to: .init(x: 184, y: 85), control1: .init(x: 201, y: 93), control2: .init(x: 205, y: 78))
            p.addCurve(to: .init(x: -31, y: -218), control1: .init(x: 24, y: 148), control2: .init(x: -123, y: -46))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -163, y: -18))
            p.addQuadCurve(to: .init(x: -105, y: 106), control: .init(x: -167, y: 58))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -80, y: 120))
            p.addLine(to: .init(x: -73, y: 124))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -140, y: 0))
            p.addCurve(to: .init(x: 140, y: -4), control1: .init(x: -143, y: -185), control2: .init(x: 136, y: -190))
            p.addCurve(to: .init(x: -140, y: 0), control1: .init(x: 147, y: 178), control2: .init(x: -137, y: 192))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -89, y: -12))
            p.addQuadCurve(to: .init(x: -47, y: -58), control: .init(x: -72, y: -70))
            p.move(to: .init(x: -64, y: 33))
            p.addLine(to: .init(x: -55, y: 42))
            p.move(to: .init(x: 48, y: 71))
            p.addLine(to: .init(x: 62, y: 61))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -182, y: 96))
            p.addCurve(to: .init(x: -162, y: -31), control1: .init(x: -286, y: 91), control2: .init(x: -264, y: -25))
            p.addQuadCurve(to: .init(x: -66, y: -74), control: .init(x: -134, y: -90))
            p.addCurve(to: .init(x: 141, y: -33), control1: .init(x: -15, y: -173), control2: .init(x: 138, y: -129))
            p.addCurve(to: .init(x: 181, y: 96), control1: .init(x: 259, y: -58), control2: .init(x: 300, y: 88))
            p.addQuadCurve(to: .init(x: -182, y: 96), control: .init(x: -4, y: 104))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -27, y: -212))
            p.addCurve(to: .init(x: -19, y: 210), control1: .init(x: -271, y: -165), control2: .init(x: -264, y: 192))
            p.addQuadCurve(to: .init(x: -6, y: 177), control: .init(x: -1, y: 204))
            p.addQuadCurve(to: .init(x: -13, y: -188), control: .init(x: -66, y: 3))
            p.addQuadCurve(to: .init(x: -27, y: -212), control: .init(x: -10, y: -213))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -173, y: 87))
            p.addCurve(to: .init(x: -143, y: -29), control1: .init(x: -262, y: 81), control2: .init(x: -237, y: -37))
            p.addCurve(to: .init(x: 89, y: -45), control1: .init(x: -107, y: -126), control2: .init(x: 31, y: -152))
            p.addCurve(to: .init(x: 152, y: 89), control1: .init(x: 191, y: -86), control2: .init(x: 268, y: 69))
            p.addQuadCurve(to: .init(x: -173, y: 87), control: .init(x: -14, y: 97))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -22, y: -190))
            p.addQuadCurve(to: .init(x: 24, y: -187), control: .init(x: 0, y: -231))
            p.addLine(to: .init(x: 74, y: -91))
            p.addLine(to: .init(x: 182, y: -75))
            p.addQuadCurve(to: .init(x: 195, y: -29), control: .init(x: 231, y: -67))
            p.addLine(to: .init(x: 118, y: 49))
            p.addLine(to: .init(x: 137, y: 159))
            p.addQuadCurve(to: .init(x: 99, y: 181), control: .init(x: 142, y: 204))
            p.addLine(to: .init(x: -3, y: 128))
            p.addLine(to: .init(x: -106, y: 181))
            p.addQuadCurve(to: .init(x: -141, y: 150), control: .init(x: -151, y: 201))
            p.addLine(to: .init(x: -123, y: 48))
            p.addLine(to: .init(x: -202, y: -34))
            p.addQuadCurve(to: .init(x: -185, y: -79), control: .init(x: -235, y: -72))
            p.addLine(to: .init(x: -76, y: -93))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -139, y: -41))
            p.addLine(to: .init(x: -53, y: -54))
            p.addLine(to: .init(x: -20, y: -115))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -215, y: 100))
            p.addQuadCurve(to: .init(x: 69, y: -5), control: .init(x: -82, y: -14))
            p.move(to: .init(x: -151, y: 142))
            p.addQuadCurve(to: .init(x: 60, y: 49), control: .init(x: -53, y: 49))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -174, y: 143))
            p.addQuadCurve(to: .init(x: 75, y: 39), control: .init(x: -76, y: 58))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -162, y: 121))
            p.addCurve(to: .init(x: -165, y: -52), control1: .init(x: -271, y: 121), control2: .init(x: -282, y: -35))
            p.addCurve(to: .init(x: 53, y: -116), control1: .init(x: -146, y: -154), control2: .init(x: -26, y: -188))
            p.addCurve(to: .init(x: 180, y: -32), control1: .init(x: 122, y: -145), control2: .init(x: 179, y: -95))
            p.addCurve(to: .init(x: 163, y: 121), control1: .init(x: 284, y: -7), control2: .init(x: 260, y: 116))
            p.addQuadCurve(to: .init(x: -162, y: 121), control: .init(x: 6, y: 128))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -182, y: 96))
            p.addCurve(to: .init(x: -162, y: -31), control1: .init(x: -286, y: 91), control2: .init(x: -264, y: -25))
            p.addQuadCurve(to: .init(x: -66, y: -74), control: .init(x: -134, y: -90))
            p.addCurve(to: .init(x: 141, y: -33), control1: .init(x: -15, y: -173), control2: .init(x: 138, y: -129))
            p.addCurve(to: .init(x: 181, y: 96), control1: .init(x: 259, y: -58), control2: .init(x: 300, y: 88))
            p.addQuadCurve(to: .init(x: -182, y: 96), control: .init(x: -4, y: 104))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -143, y: 132))
            p.addCurve(to: .init(x: -134, y: -42), control1: .init(x: -261, y: 131), control2: .init(x: -265, y: -36))
            p.addCurve(to: .init(x: 117, y: -48), control1: .init(x: -92, y: -193), control2: .init(x: 95, y: -168))
            p.addCurve(to: .init(x: 145, y: 132), control1: .init(x: 248, y: -47), control2: .init(x: 258, y: 129))
            p.addQuadCurve(to: .init(x: -143, y: 132), control: .init(x: 15, y: 139))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -4, y: -48))
            p.addQuadCurve(to: .init(x: 8, y: -45), control: .init(x: 1, y: -58))
            p.addCurve(to: .init(x: 5, y: 39), control1: .init(x: 25, y: -19), control2: .init(x: 54, y: 32))
            p.addCurve(to: .init(x: -4, y: -48), control1: .init(x: -52, y: 42), control2: .init(x: -26, y: -18))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -169, y: 0))
            p.addCurve(to: .init(x: 173, y: 0), control1: .init(x: -164, y: -51), control2: .init(x: 169, y: -53))
            p.addCurve(to: .init(x: -169, y: 0), control1: .init(x: 171, y: 57), control2: .init(x: -167, y: 54))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -79, y: -1))
            p.addQuadCurve(to: .init(x: 65, y: 0), control: .init(x: -14, y: 13))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -165, y: -52))
            p.addQuadCurve(to: .init(x: -94, y: -37), control: .init(x: -126, y: -59))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -56, y: -1))
            p.addCurve(to: .init(x: 56, y: -1), control1: .init(x: -53, y: -17), control2: .init(x: 53, y: -17))
            p.addCurve(to: .init(x: -56, y: -1), control1: .init(x: 56, y: 15), control2: .init(x: -54, y: 15))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -227, y: -116))
            p.addQuadCurve(to: .init(x: -194, y: -149), control: .init(x: -227, y: -149))
            p.addLine(to: .init(x: 193, y: -149))
            p.addQuadCurve(to: .init(x: 227, y: -116), control: .init(x: 227, y: -149))
            p.addLine(to: .init(x: 227, y: 116))
            p.addQuadCurve(to: .init(x: 194, y: 149), control: .init(x: 227, y: 149))
            p.addLine(to: .init(x: -194, y: 149))
            p.addQuadCurve(to: .init(x: -227, y: 116), control: .init(x: -227, y: 149))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -217, y: 135))
            p.addLine(to: .init(x: -53, y: 3))
            p.move(to: .init(x: 217, y: 135))
            p.addLine(to: .init(x: 53, y: 3))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -223, y: -133))
            p.addLine(to: .init(x: -29, y: 17))
            p.addQuadCurve(to: .init(x: 29, y: 17), control: .init(x: 0, y: 38))
            p.addLine(to: .init(x: 223, y: -133))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -220, y: -142))
            p.addLine(to: .init(x: -29, y: -280))
            p.addQuadCurve(to: .init(x: 29, y: -280), control: .init(x: 0, y: -302))
            p.addLine(to: .init(x: 220, y: -142))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -170, y: 62))
            p.addLine(to: .init(x: -170, y: -190))
            p.addQuadCurve(to: .init(x: -151, y: -202), control: .init(x: -170, y: -202))
            p.addLine(to: .init(x: 146, y: -202))
            p.addQuadCurve(to: .init(x: 170, y: -184), control: .init(x: 170, y: -202))
            p.addLine(to: .init(x: 170, y: 62))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -104, y: -147))
            p.addLine(to: .init(x: 66, y: -147))
            p.move(to: .init(x: -104, y: -105))
            p.addLine(to: .init(x: 22, y: -105))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -227, y: -111))
            p.addLine(to: .init(x: -25, y: 14))
            p.addQuadCurve(to: .init(x: 25, y: 14), control: .init(x: 0, y: 27))
            p.addLine(to: .init(x: 227, y: -111))
            p.addLine(to: .init(x: 227, y: 115))
            p.addQuadCurve(to: .init(x: 193, y: 149), control: .init(x: 227, y: 149))
            p.addLine(to: .init(x: -194, y: 149))
            p.addQuadCurve(to: .init(x: -227, y: 115), control: .init(x: -227, y: 149))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -20))
            p.addCurve(to: .init(x: -62, y: 15), control1: .init(x: -33, y: -64), control2: .init(x: -90, y: -27))
            p.addQuadCurve(to: .init(x: -8, y: 60), control: .init(x: -46, y: 39))
            p.addQuadCurve(to: .init(x: 8, y: 60), control: .init(x: 0, y: 64))
            p.addCurve(to: .init(x: 54, y: -33), control1: .init(x: 48, y: 39), control2: .init(x: 89, y: -2))
            p.addQuadCurve(to: .init(x: 0, y: -20), control: .init(x: 29, y: -53))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -128, y: -147))
            p.addLine(to: .init(x: -128, y: 147))
            p.addLine(to: .init(x: -99, y: 147))
            p.addLine(to: .init(x: -99, y: -147))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -226, y: 67))
            p.addLine(to: .init(x: 226, y: 67))
            p.addLine(to: .init(x: 226, y: 94))
            p.addLine(to: .init(x: -226, y: 94))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -113, y: 80))
            p.addCurve(to: .init(x: -113, y: 80), control1: .init(x: -190, y: 12), control2: .init(x: -194, y: 121))
            p.addCurve(to: .init(x: -113, y: 80), control1: .init(x: -39, y: 17), control2: .init(x: -37, y: 121))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: 0, y: -125))
            p.addCurve(to: .init(x: -107, y: -187), control1: .init(x: -9, y: -125), control2: .init(x: -34, y: -187))
            p.addCurve(to: .init(x: -232, y: -55), control1: .init(x: -184, y: -187), control2: .init(x: -232, y: -131))
            p.addCurve(to: .init(x: -21, y: 205), control1: .init(x: -232, y: 50), control2: .init(x: -101, y: 157))
            p.addQuadCurve(to: .init(x: 20, y: 204), control: .init(x: -1, y: 217))
            p.addCurve(to: .init(x: 232, y: -59), control1: .init(x: 112, y: 146), control2: .init(x: 232, y: 49))
            p.addCurve(to: .init(x: 107, y: -189), control1: .init(x: 232, y: -134), control2: .init(x: 181, y: -189))
            p.addCurve(to: .init(x: 0, y: -125), control1: .init(x: 37, y: -189), control2: .init(x: 10, y: -125))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -191, y: 104))
            p.addCurve(to: .init(x: -166, y: -40), control1: .init(x: -282, y: 86), control2: .init(x: -261, y: -38))
            p.addCurve(to: .init(x: 36, y: -107), control1: .init(x: -160, y: -136), control2: .init(x: -40, y: -190))
            p.addCurve(to: .init(x: 170, y: -26), control1: .init(x: 107, y: -145), control2: .init(x: 183, y: -81))
            p.addCurve(to: .init(x: 164, y: 107), control1: .init(x: 271, y: -23), control2: .init(x: 274, y: 101))
            p.addQuadCurve(to: .init(x: -191, y: 104), control: .init(x: -6, y: 116))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -224, y: -144))
            p.addLine(to: .init(x: 0, y: 31))
            p.addLine(to: .init(x: 224, y: -144))
            p.addLine(to: .init(x: 224, y: -139))
            p.addLine(to: .init(x: 0, y: -289))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -222, y: -141))
            p.addLine(to: .init(x: 222, y: -141))
            p.addLine(to: .init(x: 0, y: 33))
            p.closeSubpath()
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -221, y: 139))
            p.addLine(to: .init(x: -55, y: 1))
            p.move(to: .init(x: 220, y: 139))
            p.addLine(to: .init(x: 58, y: 1))
            paths.append(p)
        }
        do {
            let p = CGMutablePath()
            p.move(to: .init(x: -172, y: -50))
            p.addQuadCurve(to: .init(x: -121, y: -96), control: .init(x: -159, y: -90))
            paths.append(p)
        }
        return paths
    }()
    func pairLayers(_ code: Int) -> KeepsakeLayers? {
        guard let data = Self.clips["pair-\(code)"] else { return nil }
        return KeepsakeLayers(20,1,2,data)
    }
    func pairImage(_ code:Int) -> UIImage {
        guard Self.clips["pair-\(code)"] != nil else { return UIImage() }
        let key = NSNumber(value:30000 + code/2)
        if let cached = static2.object(forKey:key) { return cached }
        guard let scene = pairLayers(code) else { return UIImage() }
        updateSecond(scene,t:1)
        let result = renderer.image { scene.root.render(in:$0.cgContext) }
        static2.setObject(result,forKey:key)
        return result
    }
    func makeSecond(_ k:Int, from old:Int, to n:Int, ordinal:Int = 0) -> KeepsakeLayers? {
        let index = n == 1 ? ordinal : 0
        let key = [k,selected2[k],old,n,index].map { String($0) }.joined(separator:"-")
        guard let frames = Self.clips[key], !frames.isEmpty else { return nil }
        return KeepsakeLayers(k,old,n,frames)
    }
    @discardableResult func updateSecond(_ group:KeepsakeLayers, t:CGFloat) -> CGFloat {
        let f = size/600, k = group.kind, n = group.count
        let u = max(0,min(1,t))
        let progress = u*CGFloat(group.frames.count-1)
        let index = Int(progress)
        let first = group.frames[index], next = group.frames[min(index+1,group.frames.count-1)]
        let width = size*(1+CGFloat(n-group.old)*(1-ease((u-0.022*CGFloat(n-1))/0.86)))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        group.root.bounds = CGRect(x:0,y:0,width:width,height:size)
        for (i,layer) in group.parts.enumerated() {
            let a = first[i], b = next[i]
            func value(_ j:Int) -> CGFloat { mix(CGFloat(a[j]),CGFloat(b[j]),progress-CGFloat(index)) }
            let sx = value(3), sy = value(4)
            layer.isHidden = sx < 0.001 || value(9) < 0.001
            if layer.isHidden { continue }
            var id = Int(a[0])
            if id < 0 {
                let path = CGMutablePath(); path.move(to:.init(x:value(10),y:value(11)))
                path.addCurve(to:.init(x:value(16),y:value(17)),control1:.init(x:value(12),y:value(13)),control2:.init(x:value(14),y:value(15)))
                if id == -2 {
                    for j in stride(from: 18, through: 30, by: 6) {
                        let end = CGPoint(x:value(j+4), y:value(j+5))
                        let firstControl = CGPoint(x:value(j), y:value(j+1))
                        let secondControl = CGPoint(x:value(j+2), y:value(j+3))
                        path.addCurve(to:end, control1:firstControl, control2:secondControl)
                    }
                    path.closeSubpath()
                }
                if k == 3 { path.addQuadCurve(to:.init(x:value(20),y:value(21)),control:.init(x:value(18),y:value(19))) }
                layer.path = path
            } else if layer.path == nil {
                if k == 2 && id == 5 && size <= 24 { id = 6 }
                let offset = [0,11,21,32,38,46,53,64,75,83,87,96,104,115,123,133,135,144,154,158][k]
                layer.path = Self.paths[offset+id]
            }
            var fill = Int(a[6])
            var pen = Int(a[8])
            if k == 15 && snowDark {
                func night(_ c: Int) -> Int {
                    switch c {
                    case 0xe65b50: return 0xff8b79
                    case 0xd98b20: return 0xffd078
                    case 0x388ca8: return 0x86cbe0
                    default: return c
                    }
                }
                pen = night(pen)
                fill = night(fill)
            }
            if (k == 5 || k == 11) && snowDark {
                switch fill {
                case 0xb2cfe2: fill = 0x91b5cc
                case 0xcbe1ef: fill = 0xb2d0df
                case 0xe2eef4: fill = 0xd1e4ee
                case 0xbeddef: fill = 0x8db6ce
                case 0xd6eaf5: fill = 0xadcadd
                case 0xfffdf6: fill = 0xd5e6ef
                default: break
                }
            }
            let ink = pen == -3 ? (snowDark ? 0xffeede : 0x281c1b) : (pen == -2 ? (snowDark ? 0x51352e : 0x281c1b) : pen)
            layer.fillColor = fill < 0 ? nil : color(fill).cgColor
            let tinyDetail = (k == 4 && id == 2) || (k == 5 && (id == 3 || id == 4)) || (k == 7 && id == 10) || ((k == 8 || k == 9) && id == 1) || (k == 11 && (id == 6 || id == 5))
            let detail5 = (k == 12 && id == 5) || (k == 13 && id == 4) || (k == 14 && id == 9) || (k == 12 && id == 10)
            let detail6 = (k == 16 && (id == 6 || id == 8)) || (k == 17 && id >= 7) || ((k == 18 || k == 19) && id == 1)
            if k == 20 && id == 48 && snowDark { layer.fillColor = color(0xe4e0da).cgColor }
            if k == 20 && id == 9 && snowDark { layer.fillColor = color(0x8db6ce).cgColor }
            let pairDetail = k == 20 && (id == 17 || id == 25 || id == 34)
            let hiddenStroke = a[7] == 0 || (size <= 24 && (tinyDetail || detail5 || detail6 || pairDetail))
            layer.strokeColor = hiddenStroke ? nil : color(k == 20 && snowDark && (id == 1 || id == 8) ? 0xffda87 : ink).cgColor
            let l = value(7)
            let minimum: CGFloat = k >= 4 ? 13 : 14
            layer.lineWidth = size <= 24 ? max(l,minimum/max(0.6,sx)) : l/pow(max(0.6,sx),0.6)
            layer.opacity = Float(value(9))
            layer.position = CGPoint(x:value(1)*f,y:value(2)*f)
            layer.setAffineTransform(CGAffineTransform(rotationAngle:value(5)).scaledBy(x:sx*f,y:sy*f))
        }
        return width
    }
    private func secondImage(_ k:Int, _ n:Int, _ ordinal:Int) -> UIImage {
        let key = NSNumber(value:k*1000+selected2[k]*100+n*10+ordinal)
        if let cached = static2.object(forKey:key) { return cached }
        guard let scene = makeSecond(k,from:n,to:n,ordinal:ordinal) else { return UIImage() }
        updateSecond(scene,t:1)
        let result = renderer.image { scene.root.render(in:$0.cgContext) }
        static2.setObject(result,forKey:key)
        return result
    }
}