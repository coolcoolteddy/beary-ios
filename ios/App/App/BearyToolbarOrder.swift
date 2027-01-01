import Foundation

struct ToolbarGrid {
    let rows: Int
    let columns: Int
    let margin: CGFloat

    init(width: CGFloat, count: Int, minimum: CGFloat, inset: CGFloat) {
        let capacity = max(1, Int(width / minimum))
        let rowCount = width > 0 ? max(1, (count + capacity - 1) / capacity) : 1
        rows = rowCount
        columns = max(1, (count + rowCount - 1) / rowCount)
        margin = max(0, min(inset, floor((width - CGFloat(columns) * minimum) / 2)))
    }
}

struct ToolbarSession: Equatable {
    let key: String
    let generation: Int
    let epoch: Int

    func accepts(_ current: Self?, initial: BearyToolbarOrder, stored: @autoclosure () -> BearyToolbarOrder) -> Bool {
        current == self && stored() == initial
    }
}

enum ToolbarDrop {
    static func step(_ point: CGPoint, viewport: CGRect, offset: CGFloat, height: CGFloat, band: CGFloat) -> CGFloat {
        guard viewport.contains(point) else { return 0 }
        let edge = min(band, viewport.height / 3)
        if point.y < viewport.minY + edge { return -min(5, max(0, offset)) }
        if point.y > viewport.maxY - edge { return min(5, max(0, height - viewport.height - offset)) }
        return 0
    }

    // Frames are in logical order, in the same space as point, excluding the lifted tool.
    static func index(_ point: CGPoint, frames: [CGRect], grid: Bool, rtl: Bool) -> Int {
        frames.firstIndex { frame in
            if !grid { return point.y < frame.midY }
            if point.y < frame.minY { return true }
            if point.y >= frame.maxY { return false }
            return rtl ? point.x > frame.midX : point.x < frame.midX
        } ?? frames.count
    }
}


struct BearyToolbarOrder: Codable, Equatable {
    static let tools = ["template", "image", "camera", "sticker", "voice", "quote", "file", "song", "mention"]
    var ids = tools
    var hidden = Set<String>()

    mutating func restoreDefaults() {
        var known = Self.tools.makeIterator()
        for i in ids.indices where Self.tools.contains(ids[i]) {
            if let value = known.next() { ids[i] = value }
        }
        hidden.subtract(Self.tools)
        normalize()
    }

    mutating func normalize() {
        // Add the newly approved sticker tool beside the camera without
        // reordering or unhiding any existing user-customized tool.
        if !ids.contains("sticker"), let camera = ids.firstIndex(of: "camera") {
            ids.insert("sticker", at: camera + 1)
        }
        var seen = Set<String>()
        ids = (ids + Self.tools).filter { seen.insert($0).inserted }
        if list(false, true).isEmpty { hidden.remove("template") }
    }

    func list(_ concealed: Bool, _ camera: Bool) -> [String] {
        let available = ids.filter { Self.tools.contains($0) && (camera || $0 != "camera") }
        let fallback = available.allSatisfy(hidden.contains) ? available.first : nil
        return available.filter { (hidden.contains($0) && $0 != fallback) == concealed }
    }

    // Index is in the destination after lifting the item. Preserve unavailable slots.
    mutating func move(_ id: String, hidden conceal: Bool, index: Int, camera: Bool) {
        var shown = list(false, camera)
        var other = list(true, camera)
        guard shown.contains(id) || other.contains(id) else { return }
        shown.removeAll { $0 == id }
        other.removeAll { $0 == id }
        if conceal {
            guard !shown.isEmpty else { return }
            other.insert(id, at: min(max(index, 0), other.count))
        } else {
            shown.insert(id, at: min(max(index, 0), shown.count))
        }
        let active = shown + other
        hidden.subtract(shown)
        hidden.formUnion(other)
        var next = active.makeIterator()
        for i in ids.indices where active.contains(ids[i]) {
            if let value = next.next() { ids[i] = value }
        }
    }
}
