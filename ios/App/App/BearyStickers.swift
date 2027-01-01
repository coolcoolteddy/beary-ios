import CryptoKit
import Darwin
import simd
import UIKit
import PhotosUI
import Vision
import CoreImage
import ImageIO

// Preserve the approved pickup, release and reveal timings.
private extension BearyMotion {
    static let stickerInsert: TimeInterval = 0.18
    static let stickerPickup: TimeInterval = 0.12
    static let stickerRelease: TimeInterval = 0.15
    static let stickerReveal: TimeInterval = 0.26
}

private extension BearyCorners {
    static let stickerTray: CGFloat = 20
}

private final class StampArt {
    private var originalPDF: Data?
    let image: UIImage
    let aspect: CGFloat
    let runs: [CGRect]
    let mask: [UInt8]
    static let side = 96
    init?(_ cg: CGImage) {
        let n = Self.side
        // Explicit RGBA byte order keeps alpha at byte 3 on every CPU.
        var rgba = [UInt8](repeating: 0, count: n*n*4)
        let ok = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let c = CGContext(data: bytes.baseAddress, width: n, height: n, bitsPerComponent: 8,
                                    bytesPerRow: n*4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard ok else { return nil }
        let bits = (0..<(n*n)).map { rgba[$0 * 4 + 3] }
        var spans = [CGRect]()
        for y in 0..<n {
            var x = 0
            while x < n {
                if bits[y*n+x] < 48 { x += 1; continue }
                let start = x
                while x < n && bits[y*n+x] >= 48 { x += 1 }
                spans.append(CGRect(x: start, y: y, width: x-start, height: 1))
            }
        }
        guard !spans.isEmpty else { return nil }
        mask = bits
        runs = spans
        image = UIImage(cgImage: cg)
        aspect = CGFloat(cg.height)/CGFloat(cg.width)
    }
    func contains(_ point: CGPoint, size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0, CGRect(origin: .zero, size: size).contains(point) else { return false }
        let n = Self.side
        return mask[min(n-1,Int(point.y/size.height*CGFloat(n)))*n + min(n-1,Int(point.x/size.width*CGFloat(n)))] >= 48
    }
    func pdf() -> Data {
        if let originalPDF { return originalPDF }
        let bounds = CGRect(origin: .zero, size: image.size)
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            image.draw(in: bounds)
        }
    }
    static func load(_ url: URL, item: BearyDiaryAttachment, live: () -> Bool = { true }) -> StampArt? {
        guard item.size > 0, item.size < 8_000_000, let hash = item.contentHash,
              live(), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard live(), let bytes = try? handle.read(upToCount: item.size+1), bytes.count == item.size,
              SHA256.hash(data: bytes).map({ String(format: "%02x",$0) }).joined() == hash,
              live(), let provider = CGDataProvider(data: bytes as CFData),
              let doc = CGPDFDocument(provider), doc.numberOfPages == 1, let page = doc.page(at: 1) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        guard box.origin == .zero, min(box.width, box.height) >= 1, max(box.width, box.height) <= 1024 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let output = UIGraphicsImageRenderer(size: box.size, format: format).image { renderer in
            let c = renderer.cgContext
            c.translateBy(x: 0, y: box.height)
            c.scaleBy(x: 1, y: -1)
            c.drawPDFPage(page)
        }
        guard live(), let art = output.cgImage.flatMap(StampArt.init) else { return nil }
        if item.id.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix) { art.originalPDF = bytes }
        return art
    }
}

private enum StampVision {
    static let context = CIContext(options: [.cacheIntermediates: false])
    static func subjects(_ source: UIImage, request: VNGenerateForegroundInstanceMaskRequest) -> [(StampArt, StampArt?)] {
        let ratio = min(1, 640 / max(1, max(source.size.width, source.size.height)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: max(1,round(source.size.width*ratio)), height: max(1,round(source.size.height*ratio)))
        let rect = CGRect(origin: .zero, size: size)
        let normalized = UIGraphicsImageRenderer(size: size, format: format).image { _ in source.draw(in: rect) }
        guard let cg = normalized.cgImage else { return [] }
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do { try handler.perform([request]) } catch { return [] }
        guard let observation = request.results?.first else { return [] }
        return observation.allInstances.prefix(6).compactMap { index in
            autoreleasepool {
                guard let buffer = try? observation.generateScaledMaskForImage(forInstances: IndexSet(integer: index), from: handler) else { return nil }
                let mask = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
                let cut = CIImage(cgImage: cg).applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputMaskImageKey: mask, kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: rect)])
                guard let full = context.createCGImage(cut, from: rect), let map = StampArt(full) else { return nil }
                let unit = map.runs.reduce(CGRect.null) { $0.union($1) }
                let bounds = unit.applying(CGAffineTransform(scaleX: size.width/96, y: size.height/96))
                    .insetBy(dx: -3, dy: -3).integral.intersection(rect)
                guard min(bounds.width,bounds.height) > 8, let cropped = full.cropping(to: bounds),
                      let plain = StampArt(cropped) else { return nil }
                return (plain, crayon(cropped))
            }
        }
    }

    // Three broad paint regions, with a changing hand direction and broken wax edges.
    static func crayon(_ cg: CGImage) -> StampArt? {
        let w = cg.width, h = cg.height
        var pixels = [UInt8](repeating: 0, count: w*h*4)
        let ok = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let c = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            c.draw(cg, in: CGRect(x: 0,y: 0,width: w,height: h))
            return true
        }
        guard ok else { return nil }
        typealias Color = SIMD3<Float>
        func color(_ offset: Int) -> Color {
            let scale = 255 / Float(max(1,pixels[offset+3]))
            return Color(Float(pixels[offset]),Float(pixels[offset+1]),Float(pixels[offset+2])) * scale
        }
        var samples = [Color]()
        for i in stride(from: 0,to: pixels.count,by: 4*max(1,w*h/4096)) where pixels[i+3] > 150 {
            samples.append(color(i))
        }
        guard let seed = samples.first else { return nil }
        var centers = [seed]
        func nearest(_ c: Color) -> Int {
            var best = 0
            for j in 1..<centers.count where simd_distance_squared(c,centers[j]) < simd_distance_squared(c,centers[best]) {
                best = j
            }
            return best
        }
        for _ in 1...2 {
            var distance: Float = 0, next = seed
            for c in samples {
                let d = simd_distance_squared(c,centers[nearest(c)])
                if d > distance { next = c; distance = d }
            }
            centers.append(next)
        }
        for _ in 0..<4 {
            var sums = [Color](repeating: .zero,count: 3), counts = [Float](repeating: 0,count: 3)
            for c in samples {
                let j = nearest(c)
                sums[j] += c
                counts[j] += 1
            }
            for j in 0..<3 where counts[j] > 0 { centers[j] = sums[j] / counts[j] }
        }
        let palette = centers.map { c -> Color in
            let gray = Color(repeating: (c.x+c.y+c.z)/3)
            return simd_clamp(c + (c-gray)*0.32,Color(repeating: 0),Color(repeating: 255))
        }
        for i in stride(from: 0,to: pixels.count,by: 4) where pixels[i+3] > 0 {
            let fill = palette[nearest(color(i))] * (Float(pixels[i+3])/255)
            for k in 0..<3 { pixels[i+k] = UInt8(clamping: Int(fill[k])) }
        }
        var state: UInt64 = 91631
        func jitter() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1
            return CGFloat(state >> 48)/65535 - 0.5
        }
        pixels.withUnsafeMutableBytes { bytes in
            guard let c = CGContext(data: bytes.baseAddress,width: w,height: h,bitsPerComponent: 8,
                bytesPerRow: w*4,space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            c.setBlendMode(.sourceAtop)
            c.setLineCap(.round)
            let step = max(4,max(w,h)/32), r = CGFloat(step)
            for y in stride(from: 0,to: h,by: step) {
                for x in stride(from: 0,to: w,by: step) {
                    c.saveGState()
                    c.translateBy(x: CGFloat(x)+r*jitter(),y: CGFloat(y)+r*jitter())
                    c.rotate(by: CGFloat(x/step/6 + y/step/5)*1.18 + jitter()*0.72)
                    let light = jitter() > -0.14
                    c.setStrokeColor(gray: light ? 1 : 0.08,alpha: light ? 0.115 : 0.065)
                    let length = r*(2.1+jitter()), bend = r*jitter()
                    for strand in 0...3 {
                        let dy = strand == 0 ? 0 : jitter()*r
                        c.setLineWidth(r*(strand == 0 ? 0.46+jitter()*0.32 : 0.055))
                        c.move(to: CGPoint(x: -length+r*jitter(),y: dy))
                        c.addQuadCurve(to: CGPoint(x: length+r*jitter(),y: dy+r*jitter()*0.35),
                                       control: CGPoint(x: 0,y: dy+bend))
                        c.strokePath()
                    }
                    c.restoreGState()
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let result = CGImage(width: w,height: h,bitsPerComponent: 8,bitsPerPixel: 32,bytesPerRow: w*4,
                space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,decode: nil,shouldInterpolate: true,intent: .defaultIntent) else { return nil }
        return StampArt(result)
    }
}

@MainActor private final class StampView: UIImageView, UIGestureRecognizerDelegate {
    let art: StampArt
    let id: String
    var pose: DiaryStamp
    weak var board: StampBoard?
    var contour: (CGAffineTransform,CGFloat,CGFloat,UIBezierPath)?
    var held = false
    var before: DiaryStamp?
    init(_ art: StampArt, id: String, pose: DiaryStamp) {
        self.art = art
        self.id = id
        self.pose = pose
        super.init(image: art.image)
        isAccessibilityElement = true
        accessibilityLabel = NSLocalizedString("stamp.name", comment: "")
        accessibilityTraits = .image
    }
    required init?(coder: NSCoder) { return nil }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        art.contains(point, size: bounds.size)
    }
    func enable() {
        isUserInteractionEnabled = true
        isMultipleTouchEnabled = true
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleStickerGesture(_:)))
        hold.minimumPressDuration = 0.045
        hold.allowableMovement = 32
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handleStickerGesture(_:)))
        let rotate = UIRotationGestureRecognizer(target: self, action: #selector(handleStickerGesture(_:)))
        for g in [hold,pinch,rotate] as [UIGestureRecognizer] {
            g.delegate = self
            addGestureRecognizer(g)
        }
        let actions: [(String,CGFloat,CGFloat,CGFloat,CGFloat)] = [
            ("stamp.left",-0.05,0,1,0),("stamp.right",0.05,0,1,0),("stamp.up",0,-0.05,1,0),("stamp.down",0,0.05,1,0),
            ("stamp.larger",0,0,1.12,0),("stamp.smaller",0,0,0.89,0),("stamp.rotate",0,0,1,0.2),
            ("stamp.front",0,0,1,0),("stamp.delete",0,0,1,0),("stamp.undo",0,0,1,0)]
        accessibilityCustomActions = actions.map { key, dx, dy, factor, rotation in
            UIAccessibilityCustomAction(name: NSLocalizedString(key, comment: "")) { [weak self] _ in
                guard let self, let board = self.board, board.active == nil else { return false }
                if key == "stamp.undo" { board.editor?.textView.undoManager?.undo(); return true }
                self.pose.x += dx
                self.pose.y += dy
                self.pose.width *= factor
                self.pose.angle += rotation
                board.commit(self, remove: key == "stamp.delete")
                return true
            }
        }
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        otherGestureRecognizer.view === self
    }
    private var start = CGPoint.zero
    private var moved = false
    @objc func handleStickerGesture(_ g: UIGestureRecognizer) {
        guard let board, let text = board.text, let editor = board.editor else { return }
        if g.state == .began && !held {
            guard board.valid, text.markedTextRange == nil, board.active == nil else { return }
            board.active = self
            held = true
            moved = false
            before = pose
            start = g.location(in: text)
            board.begin(self)
        }
        guard held else { return }
        if g.state == .changed {
            let p = g.location(in: text)
            if let pinch = g as? UIPinchGestureRecognizer {
                pose.width *= pinch.scale
                pinch.scale = 1
            } else if let spin = g as? UIRotationGestureRecognizer {
                pose.angle += spin.rotation
                spin.rotation = 0
            } else if g.numberOfTouches == 1 {
                pose.x += (p.x-start.x)/board.width
                pose.y += (p.y-start.y)/board.width
                board.target(g.location(in: editor.view))
            }
            start = p
            moved = true
            board.place(self)
        }
        if g.state == .cancelled || g.state == .failed {
            if gestureRecognizers?.contains(where: { $0 !== g && ($0.state == .changed || $0.state == .began) }) != true { board.cancel() }
            return
        }
        if g.state == .ended {
            if gestureRecognizers?.contains(where: { $0.state == .changed || $0.state == .began }) == true { return }
            if moved {
                if board.deleting { board.target(g.location(in: editor.view)) }
                board.commit(self, remove: board.deleting)
            } else { board.cancel() }
        }
    }
}

// Notification delivery can precede the main queue. Invalidate the worker
// synchronously, then remove UIKit state on its actor.
private final class ShelfGate: @unchecked Sendable {
    private let lock = NSLock()
    private var token: UUID?
    func set(_ next: UUID?) { lock.withLock { token = next } }
    func allows(_ job: UUID) -> Bool { lock.withLock { token == job } }
}

@MainActor final class StampBoard: NSObject {
    weak var editor: BearyComposerViewController?
    weak var text: UITextView?
    private var nodes = [String: StampView]()
    private var records = [BearyDiaryAttachment]()
    private var version = UUID()
    private var document = -1
    private var owner: BearyDiaryLock.MutationIdentity?
    private var lastWidth: CGFloat = 0
    private var lastFont: CGFloat = 0
    private var flow = StampReflow()
    private var minimum: NSLayoutConstraint?
    private let bin = UIImageView(image: UIImage(systemName: "trash.circle.fill"))
    fileprivate weak var active: StampView?
    fileprivate var deleting = false
    var width: CGFloat { max(1, text?.bounds.width ?? 0) }
    var valid: Bool {
        guard let editor, !editor.editDocumentCloseRequested, editor.draftDocumentIdentity.matches(document), !editor.isPublishing,
              !editor.editOriginFrozen, !editor.editDocumentRetiredByClear, editor.editDocumentClearIsCurrent,
              !editor.isPublishOriginMismatch(), !editor.isEditOriginMismatch(),
              editor.viewIfLoaded?.window != nil, owner?.active == true else { return false }
        return true
    }
    func connect(_ editor: BearyComposerViewController) {
        self.editor = editor
        text = editor.textView
        if !observing {
            observing = true
            NotificationCenter.default.addObserver(self,selector: #selector(resume),name: UIApplication.didBecomeActiveNotification,object: nil)
            NotificationCenter.default.addObserver(self,selector: #selector(conceal),name: UIApplication.willResignActiveNotification,object: nil)
            for name in [Notification.Name.bearyPeoplePrivacySourcesDidChange, .bearyPeopleExposureDidChange,
                         .bearyLocalEntriesDidChange, .bearyLocalDataDidClear] {
                NotificationCenter.default.addObserver(self,selector: #selector(retireShelf),name: name,object: nil)
            }
            for name in [UIApplication.didEnterBackgroundNotification, .bearyUserDidChange,
                         BearyAPI.authEpochDidChange, // local-first: allow Observe local invalidation only.
                         BearyLocalClearDurableState.didBeginNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(invalidateSession), name: name, object: nil)
            }
        }
        if source != editor.editingEntry?.id || document != editor.draftDocumentIdentity.generation || owner?.active != true {
            reset()
            source = editor.editingEntry?.id
            document = editor.draftDocumentIdentity.generation
            owner = BearyDiaryLock.MutationIdentity()
        }
    }
    private var observing = false
    @objc nonisolated private func invalidateSession() {
        shelfGate.set(nil)
        if Thread.isMainThread { MainActor.assumeIsolated { self.reset() } }
        else { DispatchQueue.main.async { [weak self] in self?.reset() } }
    }
    func reset() {
        version = UUID()
        release()
        flow = StampReflow()
        nodes.values.forEach { $0.removeFromSuperview() }
        nodes.removeAll()
        nodeHashes.removeAll()
        unavailable.removeAll()
        prepared.removeAll()
        source = nil
        lastWidth = 0
        records.removeAll()
        minimum?.isActive = false
        minimum = nil
        editor?.textView.updateStickerEnd(0)
        if text?.textContainer.exclusionPaths.isEmpty == false { text?.textContainer.exclusionPaths = [] }
        editor?.textView.undoManager?.removeAllActions(withTarget: self)
        owner = nil
        closeTray()
    }
    func sync(_ items: [BearyDiaryAttachment], in text: UITextView, entry: String?, account: Int?) {
        self.text = text
        let all = items.filter { $0.diaryStamp != nil }
        guard records != all || source != entry else { layout(); return }
        if source != entry { reset(); source = entry }
        let prior = active.flatMap { held in records.first { $0.id == held.id } }
        records = all
        version = UUID()
        let token = version, originalAdmission = detailAdmission
        let allowDraft = editor != nil
        let existing = Dictionary(grouping: all, by: \.id)
        for (id,node) in nodes where existing[id]?.first?.contentHash != nodeHashes[id] || existing[id] == nil {
            if active === node { release(); flow.suspended = false }
            node.removeFromSuperview()
            nodes[id] = nil
        }
        for item in all {
            guard let pose = item.diaryStamp else { continue }
            if let node = nodes[item.id] {
                if active === node, prior != item {
                    release()
                    flow.suspended = false
                }
                if active !== node { node.pose = pose }
                continue
            }
            let ready = prepared[item.id]
            if let ready { add(ready,item,pose); continue }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var urls = [URL]()
                if let entry, let url = BearyDiaryAttachmentStore.entryFileURL(for: item, entryId: entry, accountId: account) { urls.append(url) }
                if allowDraft, let url = BearyDiaryAttachmentStore.draftFileURL(for: item, accountId: account) { urls.append(url) }
                let loaded = urls.lazy.compactMap({ StampArt.load($0,item: item) }).first
                DispatchQueue.main.async {
                    guard let self, self.version == token, (self.editor == nil ? (originalAdmission?() == true && self.detailAdmission?() == true) : self.owner?.active == true) else { return }
                    guard let loaded else {
                        self.unavailable.insert(item.id)
                        self.editor?.refreshAttachmentRow()
                        return
                    }
                    self.add(loaded,item,pose)
                    self.reflow()
                    self.detailRefresh?()
                }
            }
        }
        reflow()
    }
    var detailAdmission: (() -> Bool)?
    var detailRefresh: (() -> Void)?
    func displays(_ item: BearyDiaryAttachment) -> Bool {
        nodes[item.id] != nil && nodeHashes[item.id] == item.contentHash && detailAdmission?() == true
    }
    private var source: String?
    private(set) var unavailable = Set<String>()
    private var prepared = [String: StampArt]()
    private var nodeHashes = [String: String]()
    private func add(_ art: StampArt, _ item: BearyDiaryAttachment, _ pose: DiaryStamp) {
        guard let text, nodes[item.id] == nil else { return }
        unavailable.remove(item.id)
        let node = StampView(art,id: item.id,pose: pose)
        nodeHashes[item.id] = item.contentHash
        node.board = self
        nodes[item.id] = node
        if editor != nil { node.enable() }
        text.addSubview(node)
        place(node)
        if prepared.removeValue(forKey: item.id) != nil {
            node.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled { node.transform = node.transform.scaledBy(x: 0.91,y: 0.91) }
            UIView.animate(withDuration: BearyMotion.stickerInsert) { node.alpha = 1; self.place(node) }
        }
    }
    func layout() {
        guard width > 1, let text, !nodes.isEmpty || flow.pending else { return }
        let font = text.font?.pointSize ?? 17
        if width != lastWidth || font != lastFont { reflow() }
        else if flow.pending && flow.ticket == nil { flush() }
    }
    fileprivate func place(_ node: StampView) {
        var p = node.pose
        p.width = min(0.85,max(0.08,p.width))
        p.x = min(1-p.width/2,max(p.width/2,p.x))
        p.angle = atan2(sin(p.angle),cos(p.angle))
        let w = min(width*p.width, width*0.95/node.art.aspect)
        let h = w*node.art.aspect
        p.y = min(100000,max(h/2/width,p.y))
        node.pose = p
        node.bounds.size = CGSize(width: w,height: h)
        node.center = CGPoint(x: p.x*width,y: p.y*width)
        let scale: CGFloat = node.held && !UIAccessibility.isReduceMotionEnabled ? 1.045 : 1
        node.transform = CGAffineTransform(rotationAngle: p.angle).scaledBy(x: scale,y: scale)
        node.layer.zPosition = node.held ? 1000000001 : CGFloat(p.z+1)
    }
    func schedule() {
        guard !nodes.isEmpty || flow.pending, let ticket = flow.enqueue() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now()+0.03) { [weak self] in
            guard let self, self.flow.ticket == ticket else { return }
            self.flow.ticket = nil
            self.flush()
        }
    }
    private func reflow() {
        flow.pending = true
        flush()
    }
    private func flush() {
        guard active == nil, let text,
              flow.take(ready: width > 1 && text.markedTextRange == nil) else { return }
        lastWidth = width
        lastFont = text.font?.pointSize ?? 17
        let inset = text.textContainerInset
        let maxX = width-inset.left-inset.right
        let fragment = min(maxX/2,lastFont*3.6)
        var paths = [UIBezierPath]()
        var bottom: CGFloat = 0
        for node in nodes.values {
            place(node)
            bottom = max(bottom,node.frame.maxY)
            let w = node.bounds.width, h = node.bounds.height
            let transform = CGAffineTransform(translationX: node.center.x-inset.left,y: node.center.y-inset.top)
                .rotated(by: node.pose.angle).translatedBy(x: -w/2,y: -h/2).scaledBy(x: w/96,y: h/96)
            if let cache = node.contour, cache.0 == transform, cache.1 == fragment, cache.2 == maxX {
                paths.append(cache.3)
                continue
            }
            var bands = [Int:[CGRect]]()
            for strip in node.art.runs {
                let step: CGFloat = abs(sin(node.pose.angle)) < 0.01 ? 96 : 4
                for x in stride(from: strip.minX,to: strip.maxX,by: step) {
                let run = CGRect(x: x,y: strip.minY,width: min(step,strip.maxX-x),height: 1)
                let r = run.applying(transform).insetBy(dx: -4.8,dy: -4.8)
                for row in Int(floor(r.minY/4))...Int(floor(r.maxY/4)) {
                    bands[row,default: []].append(r)
                }
                }
            }
            let path = UIBezierPath()
            for (row,spans) in bands {
                var merged = [CGRect]()
                for span in spans.sorted(by: { $0.minX < $1.minX }) {
                    if let end = merged.last, span.minX-end.maxX < fragment {
                        merged[merged.count-1] = end.union(span)
                    } else { merged.append(span) }
                }
                for r in merged {
                    let left = r.minX < fragment ? 0 : r.minX
                    let right = maxX-r.maxX < fragment ? maxX : r.maxX
                    if right > left { path.append(UIBezierPath(rect: CGRect(x: left,y: CGFloat(row*4),width: right-left,height: 4))) }
                }
            }
            node.contour = (transform,fragment,maxX,path)
            paths.append(path)
        }
        let offset = text.contentOffset
        text.textContainer.exclusionPaths = paths
        text.invalidateIntrinsicContentSize()
        if editor == nil {
            if minimum == nil { minimum = text.heightAnchor.constraint(greaterThanOrEqualToConstant: bottom+6) }
            minimum?.constant = bottom+6
            minimum?.isActive = bottom > 0
        } else {
            editor?.textView.updateStickerEnd(bottom > 0 ? ceil(bottom + 6) : 0, preserving: offset)
        }
    }

    private var scroll = (true,true)
    fileprivate func begin(_ node: StampView) {
        guard let editor else { return }
        flow.suspended = true
        scroll = (editor.scrollView.isScrollEnabled,editor.textView.isScrollEnabled)
        editor.scrollView.isScrollEnabled = false
        editor.textView.isScrollEnabled = false
        bin.frame = CGRect(x: editor.view.bounds.width-66,y: editor.view.safeAreaInsets.top+6,width: 50,height: 50)
        bin.tintColor = .secondaryLabel
        bin.backgroundColor = .systemBackground
        bin.layer.cornerRadius = bin.bounds.height / 2
        bin.clipsToBounds = true
        editor.view.addSubview(bin)
        UIView.animate(withDuration: BearyMotion.stickerPickup) { self.place(node); node.alpha = 0.91 }
        BearyHaptics.stickerImpact(style: .soft, intensity: 0.45)
    }
    fileprivate func target(_ point: CGPoint) {
        let over = bin.frame.insetBy(dx: -14,dy: -14).contains(point)
        guard over != deleting else { return }
        deleting = over
        bin.tintColor = over ? .systemRed : .secondaryLabel
        BearyHaptics.selection()
    }
    fileprivate func cancel() {
        guard active != nil else { return }
        release()
        flow.suspended = false
        flush()
    }
    private func release() {
        guard let node = active else { return }
        editor?.scrollView.isScrollEnabled = scroll.0
        editor?.textView.isScrollEnabled = scroll.1
        bin.removeFromSuperview()
        deleting = false
        active = nil
        node.held = false
        if let before = node.before { node.pose = before }
        node.before = nil
        UIView.animate(withDuration: BearyMotion.stickerRelease) { self.place(node); node.alpha = 1 }
    }
    fileprivate func commit(_ node: StampView, remove: Bool) {
        guard valid, let editor, var item = editor.attachmentItems.first(where: { $0.id == node.id }) else {
            cancel()
            return
        }
        flow.suspended = true
        place(node)
        node.before = nil
        node.pose.z = nextZ
        item.fileName = node.pose.name
        release()
        change(node.id, to: remove ? nil : item)
        flow.suspended = false
        flush()
        BearyHaptics.stickerImpact(style: .light, intensity: 0.35)
    }
    private var nextZ: Int { min(1000000000,(records.compactMap { $0.diaryStamp?.z }.max() ?? 0)+1) }
    private func change(_ id: String, to proposed: BearyDiaryAttachment?, at position: Int? = nil) {
        guard valid, let editor else { return }
        applyChange(editor,id: id,to: proposed,at: position)
    }
    private func applyChange(_ editor: BearyComposerViewController,id: String,to proposed: BearyDiaryAttachment?,at position: Int?) {
        let index = editor.attachmentItems.firstIndex { $0.id == id }
        let old = index.map { editor.attachmentItems[$0] }
        let doc = document
        editor.textView.undoManager?.registerUndo(withTarget: self) { board in
            guard board.document == doc else { return }
            board.change(id,to: old,at: index)
        }
        if let index { editor.attachmentItems.remove(at: index) }
        if var item = proposed {
            item.updatedAt = max(Int64(Date.nowMs),(old?.updatedAt ?? 0) < Int64.max ? (old?.updatedAt ?? 0)+1 : Int64.max)
            editor.attachmentItems.insert(item, at: min(position ?? index ?? editor.attachmentItems.count,editor.attachmentItems.count))
        }
        editor.refreshAttachmentRow()
        editor.updatePublishState()
        editor.scheduleDraftSave()
    }

    private var tray: UIScrollView?
    private var choices = [(Int,UUID,StampArt,StampArt?)]()
    private var nextSlot = 0
    private var job = UUID()
    private var requests = [VNGenerateForegroundInstanceMaskRequest]()
    private let work = OperationQueue()
    private var pickerDoc = UUID()
    private var busy = Set<UUID>()
    private var librarySnapshot: BearyEntrySyncStore.RowSnapshot?
    private var privateShelf = false
    private func closeTray() {
        job = UUID()
        shelfGate.set(nil)
        shelfRead?.cancel()
        shelfRead = nil
        access = nil
        issue = nil
        duplicates.removeAll()
        showingRemoved = false
        references.removeAll()
        authenticating = false
        requests.forEach { $0.cancel() }
        requests.removeAll()
        work.cancelAllOperations()
        tray?.removeFromSuperview()
        tray = nil
        choices.removeAll()
        busy.removeAll()
        librarySnapshot = nil
        privateShelf = false
    }
    func open(_ id: String) {
        guard valid, let editor, editor.presentedViewController == nil else { return }
        if id == "file" { library(.ordinary); return }
        if librarySnapshot != nil { closeTray() }
        pickerDoc = job
        if id == "camera", UIImagePickerController.isSourceTypeAvailable(.camera) {
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.delegate = self
            editor.present(picker, animated: true)
        } else {
            var config = PHPickerConfiguration()
            config.filter = .images
            config.selectionLimit = 6
            config.selection = .ordered
            config.preferredAssetRepresentationMode = .current
            let picker = PHPickerViewController(configuration: config)
            picker.delegate = self
            editor.present(picker, animated: true)
        }
    }
    private func process(_ image: UIImage, slot: Int, token: UUID) {
        guard valid, token == job else { return }
        let request = VNGenerateForegroundInstanceMaskRequest()
        requests.append(request)
        work.maxConcurrentOperationCount = 2
        work.addOperation { [weak self] in
            let results = StampVision.subjects(image, request: request)
            DispatchQueue.main.async {
                guard let self, self.valid, token == self.job else { return }
                self.requests.removeAll { $0 === request }
                if results.isEmpty { self.fail(); return }
                if results.contains(where: { $0.1 == nil }) {
                    self.editor?.showToast(message: NSLocalizedString("stamp.noWax",comment: ""))
                }
                for (index,result) in results.enumerated() {
                    self.choices.append((slot*10+index, UUID(),result.0,result.1))
                }
                self.showTray()
            }
        }
    }
    private func fail() { editor?.showToast(message: NSLocalizedString("stamp.failure", comment: "")) }
    private func showTray() {
        guard let editor, valid else { return }
        let bar = tray ?? UIScrollView()
        if tray == nil, librarySnapshot == nil, !UserDefaults.standard.bool(forKey: "beary.sticker.hint.seen") {
            let hint = NSLocalizedString("stamp.hint",comment: "")
            editor.showToast(message: hint)
            UIAccessibility.post(notification: .announcement,argument: hint)
            UserDefaults.standard.set(true,forKey: "beary.sticker.hint.seen")
        }
        if tray == nil {
            tray = bar
            bar.backgroundColor = .secondarySystemBackground
            bar.layer.cornerRadius = BearyCorners.stickerTray
            bar.showsHorizontalScrollIndicator = false
            editor.view.addSubview(bar)
            bar.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                bar.heightAnchor.constraint(equalToConstant: 56),
                bar.bottomAnchor.constraint(equalTo: editor.toolbarContainer.topAnchor,constant: -5),
                bar.centerXAnchor.constraint(equalTo: editor.toolbarContainer.centerXAnchor),
                bar.widthAnchor.constraint(lessThanOrEqualTo: editor.toolbarContainer.widthAnchor,constant: -20)
            ])
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(dismissTray))
            swipe.direction = .down
            bar.addGestureRecognizer(swipe)
        }
        choices.sort { $0.0 < $1.0 }
        let anchor = bar.subviews.compactMap { $0 as? StampButton }.filter { $0.frame.maxX > bar.contentOffset.x }.min { $0.frame.minX < $1.frame.minX }
        let delta = (anchor?.frame.minX ?? 0)-bar.contentOffset.x
        var x: CGFloat = 4
        var keep = Set<ObjectIdentifier>()
        for (_,id,original,wax) in choices {
            for (style,art) in [original,wax].enumerated() {
                guard let art else { continue }
                let key = id.uuidString+String(style)
                let button = bar.subviews.compactMap { $0 as? StampButton }.first { $0.key == key } ?? StampButton()
                if button.superview == nil {
                    button.key = key
                    button.setImage(art.image,for: .normal)
                    button.imageView?.contentMode = .scaleAspectFit
                    button.accessibilityLabel = NSLocalizedString(style == 0 ? "stamp.original" : "stamp.wax",comment: "")
                    button.accessibilityHint = NSLocalizedString("stamp.hint", comment: "")
                    button.accessibilityTraits = style == 0 && wax != nil ? [.button,.selected] : .button
                    button.onDrop = { [weak self] location in self?.insert(art,id: id,point: location) }
                    button.onRemove = { [weak self] in self?.discard(id) }
                    if librarySnapshot != nil {
                        button.configureRemoval(showingRemoved ? "stamp.restore" : "stamp.forget")
                        if showingRemoved { button.accessibilityHint = NSLocalizedString("stamp.restore",comment: "") }
                    }
                    bar.addSubview(button)
                    button.alpha = 0
                    if !UIAccessibility.isReduceMotionEnabled { button.transform = CGAffineTransform(translationX: 0,y: 5).scaledBy(x: 0.88,y: 0.88) }
                    UIView.animate(withDuration: BearyMotion.stickerReveal) { button.alpha = 1; button.transform = .identity }
                }
                button.bounds.size = CGSize(width: 48,height: 48)
                button.center = CGPoint(x: x+24,y: 28)
                keep.insert(ObjectIdentifier(button))
                x += 52
            }
            x += 6
        }
        if librarySnapshot != nil {
            for tag in 9878...9880 { bar.viewWithTag(tag)?.removeFromSuperview() }
            func control(_ tag: Int,_ symbol: String,_ label: String,_ removed: Bool,_ page: Int) {
                let button = UIButton(type: .system)
                button.tag = tag
                button.setImage(UIImage(systemName: symbol),for: .normal)
                button.accessibilityLabel = NSLocalizedString(label,comment: "")
                button.addAction(UIAction { [weak self] _ in
                    guard let self,self.valid,self.librarySnapshot?.current() == true else { return }
                    self.library(self.partition,grant: self.access,removed: removed,page: page)
                },for: .touchUpInside)
                button.frame = CGRect(x: x,y: 4,width: 48,height: 48)
                bar.addSubview(button)
                x += 52
            }
            if pageIndex > 0 { control(9879,"chevron.left","stamp.previous",showingRemoved,pageIndex-1) }
            if hasNext { control(9880,"chevron.right","stamp.next",showingRemoved,pageIndex+1) }
            control(9878,showingRemoved ? "arrow.uturn.backward" : "clock.arrow.circlepath",
                    showingRemoved ? "stamp.back" : "stamp.removed",!showingRemoved,0)
        }
        for tag in 9881...9882 { bar.viewWithTag(tag)?.removeFromSuperview() }
        if librarySnapshot != nil && !privateShelf && !showingRemoved {
            // The dedicated sticker tool opens this real library. Preserve
            // both former long-press creation paths without stealing toolbar
            // organization: the ordinary shelf contains photo/camera actions.
            func addSource(_ tag: Int, _ symbol: String, _ label: String, _ source: String) {
                let button = UIButton(type: .system)
                button.tag = tag
                button.setImage(UIImage(systemName: symbol), for: .normal)
                button.accessibilityLabel = NSLocalizedString(label, comment: "")
                button.addAction(UIAction { [weak self] _ in
                    guard let self, self.valid, self.librarySnapshot?.current() == true,
                          !self.privateShelf, !self.showingRemoved else { return }
                    self.open(source)
                }, for: .touchUpInside)
                button.frame = CGRect(x: x, y: 4, width: 48, height: 48)
                bar.addSubview(button)
                x += 52
            }
            addSource(9881, "photo.on.rectangle", "stamp.add", "image")
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                addSource(9882, "camera", "composer.camera.take_photo", "camera")
            }
            let lock = bar.viewWithTag(9876) as? UIButton ?? UIButton(type: .system)
            if lock.superview == nil {
                lock.tag = 9876
                lock.setImage(UIImage(systemName: "lock"),for: .normal)
                lock.accessibilityLabel = NSLocalizedString("stamp.private",comment: "")
                lock.addAction(UIAction { [weak self] _ in self?.unlock(.locked) }, for: .touchUpInside)
                bar.addSubview(lock)
            }
            lock.frame = CGRect(x: x,y: 4,width: 48,height: 48)
            x += 52
            let vault = bar.viewWithTag(9877) as? UIButton ?? UIButton(type: .system)
            if vault.superview == nil {
                vault.tag = 9877
                vault.setImage(UIImage(systemName: "archivebox"),for: .normal)
                vault.accessibilityLabel = NSLocalizedString("stamp.vault",comment: "")
                vault.addAction(UIAction { [weak self] _ in self?.unlock(.vault) },for: .touchUpInside)
                bar.addSubview(vault)
            }
            vault.frame = CGRect(x: x,y: 4,width: 48,height: 48)
            x += 52
        }
        for view in bar.subviews where view is StampButton && !keep.contains(ObjectIdentifier(view)) { view.removeFromSuperview() }
        bar.contentSize = CGSize(width: x,height: 56)
        if let c = bar.constraints.first(where: { $0.identifier == "stamp.width" }) { c.constant = x }
        else {
            let c = bar.widthAnchor.constraint(equalToConstant: x)
            c.identifier = "stamp.width"
            c.priority = .defaultHigh
            c.isActive = true
        }
        if let anchor, anchor.superview != nil { bar.contentOffset.x = max(0,anchor.frame.minX-delta) }
    }
    @objc private func dismissTray() { closeTray() }
    private func discard(_ id: UUID) {
        guard librarySnapshot != nil else { removeChoice(id); return }
        guard valid, permitted(id), let ref = references[id], ref.entryID != nil,
              let proof = librarySnapshot, let owner else { closeTray(); return }
        let ok = (duplicates[id] ?? [ref]).allSatisfy { member in
            guard let source = member.entryID else { return false }
            return BearyDiaryAttachmentStore.setShelfHidden(!showingRemoved,item: member.item,entry: source,
                account: owner.accountId,ticket: owner.clear,source: proof) { self.valid && self.permitted(id) }
        }
        if ok { library(partition,grant: access,removed: showingRemoved,page: pageIndex) }
        else { closeTray(); fail() }
    }
    private func removeChoice(_ id: UUID) {
        references[id] = nil
        choices.removeAll { $0.1 == id }
        if choices.isEmpty && librarySnapshot != nil { closeTray(); return }
        if choices.isEmpty { tray?.removeFromSuperview(); tray = nil }
        else { showTray() }
    }
    private func insert(_ art: StampArt, id: UUID, point: CGPoint?) {
        guard valid, permitted(id), let editor, editor.presentedViewController == nil else { return }
        if showingRemoved { discard(id); return }
        guard let ref = references[id], ref.partition != .ordinary else {
            publishChoice(art,id: id,point: point)
            return
        }
        // No protected bytes go to the draft until an explicit one-use decision.
        // Never capture the thumbnail in a potentially long-lived sheet closure.
        let token = job, doc = document, destination = editor.editingEntry?.id
        let target = editor.editingEntry
        let protection = target.map { [$0.archived,$0.archivedAt,$0.faceLocked,$0.faceLockedAt] }
        let ordinary = target?.isContentVisible ?? true
        let message = ordinary ? "stamp.copy.public" : "stamp.copy.protected"
        BearyConfirmSheet.show(from: editor,title: NSLocalizedString("stamp.copy.title",comment: ""),
            message: NSLocalizedString(message,comment: ""),actions: [
                .init(title: NSLocalizedString("stamp.copy.allow",comment: ""),style: .destructive) { [weak self,weak editor] in
                    guard let self, let editor, self.editor === editor, self.valid,
                          self.document == doc, self.job == token, self.permitted(id),
                          editor.editingEntry?.id == destination,
                          editor.editingEntry.map({ [$0.archived,$0.archivedAt,$0.faceLocked,$0.faceLockedAt] }) == protection,
                          let original = self.choices.first(where: { $0.1 == id })?.2 else { return }
                    self.publishChoice(original,id: id,point: point)
                },
                .init(title: NSLocalizedString("common.cancel",comment: ""),style: .cancel)
            ])
    }
    private func publishChoice(_ art: StampArt, id: UUID, point: CGPoint?) {
        guard valid, let editor, let text, let owner, text.markedTextRange == nil,
              choices.contains(where: { $0.1 == id }), busy.insert(id).inserted else { return }
        guard librarySnapshot?.current() != false else { closeTray(); return }
        guard width > 1 else { busy.remove(id); return }
        let location = point.map { text.convert($0,from: nil) } ?? CGPoint(x: width*0.72,y: text.bounds.minY+min(120,text.bounds.height/2))
        guard text.bounds.contains(location) else { busy.remove(id); return }
        let pose = DiaryStamp(x: min(1,max(0,location.x/width)),y: min(100000,max(0,location.y/width)),width: max(0.08,min(0.4,124/width)),angle: 0,z: nextZ)
        let token = job, account = editor.composerOriginAccountId ?? BearyDraftStore.currentAccountId
        guard account == owner.accountId, let proof = librarySnapshot ?? BearyEntrySyncStore.RowSnapshot.capture(),
              let claim = BearyPeoplePublicationFence.shared.voiceClaim(),
              claim.publication == proof.publication, permitted(id) else { busy.remove(id); return }
        let doc = document
        let destination = editor.editingEntry?.id
        let protection = editor.editingEntry.map { [$0.archived,$0.archivedAt,$0.faceLocked,$0.faceLockedAt] }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let staged: BearyDiaryAttachmentStore.PreparedDraftFile?
            do {
                try art.pdf().write(to: url,options: [.withoutOverwriting,.completeFileProtection])
                staged = BearyDiaryAttachmentStore.prepareDraftFile(sourceURL: url,fileName: pose.name)
            } catch { staged = nil }
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.busy.remove(id) }
                @MainActor func admitted() -> Bool {
                    self.job == token && self.document == doc && self.valid && owner.active &&
                    editor.editingEntry?.id == destination &&
                    editor.editingEntry.map({ [$0.archived,$0.archivedAt,$0.faceLocked,$0.faceLockedAt] }) == protection &&
                    editor.textView.markedTextRange == nil && self.busy.contains(id) && self.permitted(id) &&
                    self.choices.contains(where: { $0.1 == id }) &&
                    BearyPeoplePublicationFence.shared.voiceClaim() == claim
                }
                guard admitted() else { return }
                guard let staged, let item = staged.publish(accountId: account,clearTicket: owner.clear,
                    source: proof,authorized: { admitted() }) else { self.fail(); return }
                // The rename is the admission point. Consume the receipt in this
                // same main turn without a second, fallible editor admission.
                self.prepared[item.id] = art
                self.applyChange(editor,id: item.id,to: item,at: nil)
                self.removeChoice(id)
            }
        }
    }

    func refresh(_ editor: BearyComposerViewController) {
        connect(editor)
        sync(editor.attachmentItems,in: editor.textView,entry: editor.editingEntry?.id,
             account: editor.composerOriginAccountId ?? BearyDraftStore.currentAccountId)
    }
    @objc private func resume() {
        if let editor, editor.viewIfLoaded?.window != nil { refresh(editor) }
    }
    @objc nonisolated private func retireShelf() {
        shelfGate.set(nil)
        if Thread.isMainThread { MainActor.assumeIsolated { if librarySnapshot != nil { closeTray() } } }
        else { DispatchQueue.main.async { [weak self] in if self?.librarySnapshot != nil { self?.closeTray() } } }
    }
    @objc private func conceal() {
        if privateShelf { closeTray() }
        cancel()
    }
    private var issue: BearyPeoplePublicationFence.VoiceClaim?
    private var partition = DiaryStamp.Partition.ordinary
    private var references = [UUID: StampReference]()
    private var authenticating = false
    private nonisolated let shelfGate = ShelfGate()
    private var shelfRead: BlockOperation?
    private struct StampReference {
        let entryID: String?
        let item: BearyDiaryAttachment
        let partition: DiaryStamp.Partition
        let account: Int
        let document: Int
        let token: UUID
    }
    private func permitted(_ id: UUID) -> Bool {
        guard let proof = librarySnapshot else { return references[id] == nil }
        guard shelfGate.allows(job), let ref = references[id], ref.token == job, ref.document == document,
              ref.partition == partition, ref.account == owner?.accountId,
              ref.entryID != nil, proof.current(), let issue,
              issue == BearyPeoplePublicationFence.shared.voiceClaim() else { return false }
        // Exact row admitted by DiaryStamp.sources. The captured revision
        // invalidates on any row change. Do not retain the diary body here.
        return partition == .ordinary || (privateShelf && access?.permits(partition,document,ref.account) == true)
    }
    // A fresh grant never updates the general vault grace period or the
    // public diary reveal cache. Preserve the original source revision.
    private struct ShelfAccess {
        let owner: BearyDiaryLock.MutationIdentity
        let document: Int
        let partition: DiaryStamp.Partition
        let revision: BearyEntrySyncStore.RowSnapshot
        let claim: BearyPeoplePublicationFence.VoiceClaim
        func permits(_ target: DiaryStamp.Partition,_ doc: Int,_ account: Int) -> Bool {
            partition == target && target != .ordinary && document == doc &&
            owner.accountId == account && owner.active && revision.current() &&
            claim == BearyPeoplePublicationFence.shared.voiceClaim()
        }
    }
    private var access: ShelfAccess?
    private func unlock(_ target: DiaryStamp.Partition) {
        guard let owner, !authenticating, target != .ordinary, partition == .ordinary,
              let proof = librarySnapshot, proof.current(), let issue,
              issue == BearyPeoplePublicationFence.shared.voiceClaim(), valid else { return }
        let token = job, doc = document
        authenticating = true
        BearyAppLockSettings.evaluateOutcome(reason: NSLocalizedString("vault.unlock.reason",comment: "")) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, token == self.job else { return }
                self.authenticating = false
                guard case .granted = result, self.shelfGate.allows(token), self.valid, self.document == doc,
                      proof.current(), issue == BearyPeoplePublicationFence.shared.voiceClaim() else { return }
                self.library(target,grant: ShelfAccess(owner: owner,document: doc,partition: target,
                                                      revision: proof,claim: issue))
            }
        }
    }
    private var showingRemoved = false
    private var pageIndex = 0
    private var hasNext = false
    private var duplicates = [UUID:[StampReference]]()
    private func library(_ target: DiaryStamp.Partition,grant: ShelfAccess? = nil,removed: Bool = false,page: Int = 0) {
        closeTray()
        guard valid, let account = owner?.accountId, let proof = grant?.revision ?? BearyEntrySyncStore.RowSnapshot.capture(),
              let claim = BearyPeoplePublicationFence.shared.voiceClaim(), claim.publication == proof.publication,
              target == .ordinary || grant?.permits(target,document,account) == true else { return }
        showingRemoved = removed
        pageIndex = page
        let ticket = owner?.clear
        access = grant
        issue = claim
        librarySnapshot = proof
        partition = target
        let privateOnly = target != .ordinary
        privateShelf = privateOnly
        let token = job, doc = document
        let gate = shelfGate
        gate.set(token)
        let read = BlockOperation()
        shelfRead = read
        read.addExecutionBlock { [weak self, weak read] in
            func live() -> Bool {
                gate.allows(token) && read?.isCancelled == false && proof.current() && BearyPeoplePublicationFence.shared.voiceClaim() == claim
            }
            guard live(),
                  let rows = BearyEntrySyncStore.strictPeopleProjectionEntries(accountId: account,expectedPublication: proof.publication),
                  live(), let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: account,expectedSequence: proof.trash,expectedPublication: proof.publication),
                  live(), let dead = BearyTombstoneStore.strictPeopleBlockedIds(accountId: account) else {
                DispatchQueue.main.async { if self?.job == token { self?.closeTray(); self?.fail() } }
                return
            }
            var keys = [String]()
            var groups = [String:[StampReference]]()
            var list = [(Int,UUID,StampArt,StampArt?)]()
            var refs = [UUID: StampReference]()
            var aliases = [UUID:[StampReference]]()
            let eligible = DiaryStamp.sources(rows,account: account,blocked: trash.union(dead),partition: target)
            for row in eligible {
                guard live(), let id = row.id else { return }
                if let originals = BearyDiaryAttachmentStore.completeExportAttachments(entryId: id,accountId: account),
                   originals.contains(where: { $0.diaryStamp != nil }),live() {
                    _ = BearyLocalClearDurableState.withLocalMutation(ticket) {
                        BearyDiaryAttachmentStore.retainStickers(originals,entry: id,account: account,live: live)
                    }
                }
                guard live(), let items = BearyDiaryAttachmentStore.shelfItems(id,account) else { continue }
                for item in items where item.storedName.hasSuffix(".1.pdf") == removed {
                    guard let hash = item.contentHash else { continue }
                    if groups[hash] == nil { keys.append(hash) }
                    groups[hash,default: []].append(StampReference(entryID: id,item: item,partition: target,
                        account: account,document: doc,token: token))
                }
            }
            for hash in keys.dropFirst(page*16).prefix(16) {
                guard let members = groups[hash] else { continue }
                for ref in members {
                    guard live(), let id = ref.entryID,
                          let url = BearyDiaryAttachmentStore.shelfURL(ref.item,entry: id,account: account),
                          live(), let art = StampArt.load(url,item: ref.item,live: live), live() else { continue }
                    let key = UUID()
                    refs[key] = ref
                    aliases[key] = members
                    list.append((list.count,key,art,nil))
                    break
                }
            }
            let more = keys.count > (page+1)*16
            let copies = aliases
            let permits = refs
            let ready = list
            DispatchQueue.main.async {
                guard let self, self.job == token else { return }
                guard gate.allows(token), !privateOnly || self.access?.permits(target,doc,account) == true, self.valid, self.document == doc, proof.current(), self.issue == claim,
                      claim == BearyPeoplePublicationFence.shared.voiceClaim() else { self.closeTray(); return }
                self.references = permits
                self.duplicates = copies
                self.hasNext = more
                self.choices = ready
                self.showTray()
            }
        }
        work.addOperation(read)
    }
}

extension StampBoard: PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let token = pickerDoc
        picker.dismiss(animated: true) { [weak self] in
            guard let self, self.valid, token == self.job else { return }
            for result in results {
                self.nextSlot += 1
                let slot = self.nextSlot
                result.itemProvider.loadFileRepresentation(forTypeIdentifier: "public.image") { [weak self] url, _ in
                    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,kCGImageSourceThumbnailMaxPixelSize: 1280]
                    let cg = url.flatMap { CGImageSourceCreateWithURL($0 as CFURL,nil) }
                        .flatMap { CGImageSourceCreateThumbnailAtIndex($0,0,options as CFDictionary) }
                    DispatchQueue.main.async {
                        guard let self, self.valid, self.job == token else { return }
                        guard let cg else { self.fail(); return }
                        self.process(UIImage(cgImage: cg),slot: slot,token: token)
                    }
                }
            }
        }
    }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { picker.dismiss(animated: true) }
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let token = pickerDoc
        let image = info[.originalImage] as? UIImage
        picker.dismiss(animated: true) { [weak self] in
            guard let self, let image, token == self.job else { return }
            self.nextSlot += 1
            self.process(image,slot: self.nextSlot,token: token)
        }
    }
}

private final class StampButton: UIButton, UIGestureRecognizerDelegate {
    var key = ""
    var onDrop: ((CGPoint?) -> Void)?
    var onRemove: (() -> Void)?
    private let preview = UIImageView()
    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView?.contentMode = .scaleAspectFit
        addAction(UIAction { [weak self] _ in self?.onDrop?(nil) },for: .touchUpInside)
        configureRemoval("stamp.remove")
        let pan = UIPanGestureRecognizer(target: self,action: #selector(drag(_:)))
        pan.delegate = self
        addGestureRecognizer(pan)
    }
    required init?(coder: NSCoder) { return nil }
    func configureRemoval(_ key: String) {
        let label = NSLocalizedString(key, comment: "")
        menu = UIMenu(children: [UIAction(title: label,attributes: .destructive) { [weak self] _ in self?.onRemove?() }])
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: label) { [weak self] _ in self?.onRemove?(); return true }]
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { preview.removeFromSuperview(); preview.image = nil }
    }
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in: self)
        return -v.y > abs(v.x)
    }
    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        let p = pan.location(in: nil)
        switch pan.state {
        case .began:
            preview.image = currentImage
            preview.contentMode = .scaleAspectFit
            preview.bounds.size = CGSize(width: 124,height: 124)
            window?.addSubview(preview)
            preview.center = p
        case .changed: preview.center = p
        default:
            preview.removeFromSuperview()
            preview.image = nil
            if pan.state == .ended { onDrop?(p) }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
extension StampBoard {
    // Invoke only in a disposable simulator composer with a single inserted
    // opaque-centred synthetic sticker. Uses normal admission and draft writes.
    func checkStickerTailInSyntheticComposer() {
        guard valid, let editor, nodes.count == 1, let node = nodes.values.first,
              editor.editingEntry == nil, editor.textView.text.isEmpty,
              editor.attachmentItems.count == 1, editor.textView.markedTextRange == nil else {
            preconditionFailure()
        }
        let body = editor.textView
        let baseline = body.contentInset.bottom
        body.text = String(repeating: "1234567890\n", count: 120)
        editor.textViewDidChange(body)
        body.layoutIfNeeded()
        let end = body.contentSize.height
        precondition(end > body.bounds.height * 2)
        node.pose.y = (end - 90) / width
        node.pose.angle = 0.42
        commit(node, remove: false)
        body.textStorage.deleteCharacters(in: NSRange(location: 0, length: body.textStorage.length - 1))
        editor.textViewDidChange(body)
        body.layoutIfNeeded()
        layout()
        precondition(body.contentSize.height < node.frame.minY)
        let limit = body.contentSize.height + body.adjustedContentInset.bottom - body.bounds.height
        body.setContentOffset(CGPoint(x: 0, y: limit), animated: false)
        body.layoutIfNeeded()
        precondition(body.bounds.maxY >= node.frame.maxY)
        precondition(body.hitTest(node.center, with: nil) === node)
        precondition(!body.textContainer.exclusionPaths.isEmpty)
        let oldY = node.center.y
        active = node
        node.before = node.pose
        node.held = true
        begin(node)
        node.pose.y -= 24 / width
        place(node)
        commit(node, remove: false)
        precondition(node.center.y < oldY && active == nil)
        precondition(node.accessibilityCustomActions?.isEmpty == false)
        commit(node, remove: true)
        body.layoutIfNeeded()
        precondition(nodes.isEmpty && editor.attachmentItems.isEmpty)
        precondition(body.textContainer.exclusionPaths.isEmpty)
        let geometryTolerance: CGFloat = 0.01
        precondition(abs(body.contentInset.bottom - baseline) < geometryTolerance)
        precondition(body.contentOffset.y <= max(-body.adjustedContentInset.top,
            body.contentSize.height + body.adjustedContentInset.bottom - body.bounds.height) + 1)
    }
}
#endif
