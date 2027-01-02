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
              let art = decodeVerified(bytes, live: live) else { return nil }
        if item.id.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix) { art.originalPDF = bytes }
        return art
    }
    static func decodeVerified(_ bytes: Data, live: () -> Bool) -> StampArt? {
        guard live(), let provider = CGDataProvider(data: bytes as CFData),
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
        guard live() else { return nil }
        return output.cgImage.flatMap(StampArt.init)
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

    // Reference pixels supply the mask, region colors and brush samples only.
    static func crayon(_ cg: CGImage) -> StampArt? {
        let w = cg.width, h = cg.height, count = w*h
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        var source = [UInt8](repeating: 0, count: count*4)
        let ok = source.withUnsafeMutableBytes { bytes -> Bool in
            guard let c = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                    bytesPerRow: w*4, space: space, bitmapInfo: info) else { return false }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        typealias Color = SIMD3<Float>
        func sample(_ p: Int) -> Color {
            let i = p*4
            let scale = 255 / Float(max(1,source[i+3]))
            return Color(Float(source[i]),Float(source[i+1]),Float(source[i+2])) * scale
        }
        let step = max(2,max(w,h)/92)
        let directions = [(-1,0),(1,0),(0,-1),(0,1)]
        var region = [Int32](repeating: -1, count: count)
        var canvas = [UInt8](repeating: 0, count: count*4)
        var detail = [UInt8](repeating: 0, count: count)
        let paper = Color(255,252,244)
        func light(_ color: Color) -> Float {
            simd_dot(color, Color(0.299,0.587,0.114))
        }
        func paint(_ p: Int, _ color: Color) {
            for k in 0..<3 { canvas[p*4+k] = UInt8(clamping: Int(color[k].rounded())) }
        }

        // Four-connected growth. The seed bounds slow color drift while the
        // neighbor test stops a fill at a crease. Weight fringe colors by alpha.
        var queue = [Int32]()
        for seed in 0..<count where region[seed] < 0 && source[seed*4+3] > 0 {
            queue.removeAll(keepingCapacity: true)
            queue.append(Int32(seed))
            region[seed] = Int32(seed)
            let key = sample(seed)
            var sum = Color.zero
            var mass: Float = 0
            var head = 0
            var join = -1
            var best: Float = 1800
            while head < queue.count {
                let p = Int(queue[head])
                head += 1
                let x = p%w, y = p/w
                let c = sample(p)
                let weight = Float(source[p*4+3])/255
                sum += c * weight
                mass += weight
                for (dx,dy) in directions {
                    let u = x+dx, v = y+dy
                    guard u >= 0, u < w, v >= 0, v < h else { continue }
                    let q = v*w+u
                    guard source[q*4+3] > 0, region[q] != Int32(seed) else { continue }
                    let other = sample(q)
                    let gap = simd_distance_squared(c,other)
                    let shadow = min(light(c),light(other)) < 96
                    let limit: Float = shadow ? 540 : 1800
                    if region[q] >= 0 {
                        if head <= step*step && gap < min(best,limit) && simd_distance_squared(key,other) < limit {
                            let j = q*4
                            let base = Color(Float(canvas[j]),Float(canvas[j+1]),Float(canvas[j+2]))
                            if simd_distance_squared(key,base) < limit {
                                join = q
                                best = gap
                            }
                        }
                    } else if gap < (shadow ? 900 : 2600) && simd_distance_squared(key,other) < (shadow ? 1600 : 5800) {
                        region[q] = Int32(seed)
                        queue.append(Int32(q))
                    }
                }
            }
            let tiny = queue.count <= max(3,step*step/2)
            let mean = sum / mass
            let level = light(mean)
            let merge = tiny && join >= 0 &&
                simd_distance_squared(mean,sample(join)) < (level < 96 ? 540 : 1800)
            let wash: Float = (tiny ? 0.045 : 0.18) * min(1,level/180)
            let base = mean + (paper-mean)*wash
            for index in queue {
                let p = Int(index)
                canvas[p*4+3] = source[p*4+3]
                if merge {
                    region[p] = region[join]
                    for k in 0..<3 { canvas[p*4+k] = canvas[join*4+k] }
                } else {
                    paint(p,base)
                    if tiny { detail[p] = 4 } // Filled, exempt from the general edge pass.
                }
            }
            if tiny && !merge {
                // Compact dots need no brush footprint. Larger accents take
                // one or two dabs spread along the flood traversal.
                let n = queue.count
                if n == 1 {
                    detail[seed] = 3
                } else if n >= 12 {
                    detail[Int(queue[n/4])] = 2
                    detail[Int(queue[3*n/4])] = 2
                } else if n >= 5 {
                    detail[Int(queue[n/2])] = 2
                }
            }
        }
        queue.removeAll(keepingCapacity: false)

        // Plan the fine pass before depositing any strokes. Only strong internal
        // boundaries and the silhouette get accents; no uniform outline.
        for p in 0..<count where region[p] >= 0 && detail[p] == 0 {
            let x = p%w, y = p/w
            for (dx,dy) in directions {
                let u = x+dx, v = y+dy
                guard u >= 0, u < w, v >= 0, v < h else { continue }
                let q = v*w+u
                if region[q] == region[p] { continue }
                if region[q] < 0 || simd_distance_squared(sample(p),sample(q)) > 8500 {
                    detail[p] = 1
                    break
                }
            }
        }

        var state: UInt32 = 91631
        func unit() -> Float {
            state = state &* 1664525 &+ 1013904223
            return Float(state >> 16)/65536
        }
        // A short chord inside the component gives the tangent. In a broad
        // interior, nearby dabs share a slowly turning wrist direction.
        let axes = [(1,0),(1,1),(0,1),(-1,1)]
        func stroke(_ x: Int, _ y: Int, fine: Bool) {
            let p = y*w+x, id = region[p]
            guard id >= 0 else { return }
            let radius = fine ? min(3,step) : step
            var longest = -1, shortest = 2*radius
            var axis = 0
            var color = sample(p)*2
            var samples: Float = 2
            for (a,d) in axes.enumerated() {
                var span = 0
                for sign in [-1,1] {
                    for t in 1...radius {
                        let u = x+d.0*t*sign, v = y+d.1*t*sign
                        guard u >= 0, u < w, v >= 0, v < h, region[v*w+u] == id else { break }
                        span += 1
                        if t == 1 || t == radius {
                            color += sample(v*w+u)
                            samples += 1
                        }
                    }
                }
                shortest = min(shortest,span)
                if span > longest { axis = a; longest = span }
            }
            let scale = Float(step)
            let flow = sinf(Float(x)/(scale*6)) + cosf(Float(y)/(scale*5))
            let angle = (longest == shortest ? flow : Float(axis)*Float.pi/4) + (unit()-0.5)*0.36
            let tx = cosf(angle), ty = sinf(angle)
            let length: Float = fine ? 1.4 + unit()*2 : scale*(1.2 + unit()*0.95)
            let width: Float = fine ? 0.8 + unit()*0.65 : scale*(0.38 + unit()*0.42)
            let bend = (unit()-0.5)*width
            let force: Float = fine ? 0.92 : 0.53 + 0.39*unit()
            let tint: Float = fine ? 1 : 0.93 + 0.12*unit()
            let dye = (color / samples) * tint
            let bound = Int(ceilf(length+width*1.6))
            for v in max(0,y-bound)...min(h-1,y+bound) {
                for u in max(0,x-bound)...min(w-1,x+bound) {
                    let q = v*w+u
                    guard region[q] == id else { continue }
                    let dx = Float(u-x), dy = Float(v-y)
                    let t = (dx*tx + dy*ty)/length
                    guard abs(t) < 1 else { continue }
                    let side = abs(dy*tx - dx*ty - bend*t*t)/width
                    let edge = (1 - 0.52*t*t)*(0.81 + 0.34*unit())
                    guard side < edge else { continue }
                    // Fixed paper tooth across passes. Pressure reaches into
                    // more valleys near the center, leaving broken dry tips.
                    var grain = UInt32(q) &* 0x9e3779b9
                    grain = (grain ^ (grain >> 16)) &* 0x85ebca6b
                    let tooth = Float(grain >> 24)/255
                    let load = force * (1 - 0.36*t*t) * (1 - 0.35*side)
                    let amount: Float = fine ? max(0.58,load - tooth*0.13) : min(1,max(0,(load-tooth*0.55)*1.65))
                    let i = q*4
                    let under = Color(Float(canvas[i]),Float(canvas[i+1]),Float(canvas[i+2]))
                    paint(q,under + (dye-under)*amount)
                }
            }
        }
        for y in stride(from: 0,to: h,by: step) {
            for x in stride(from: 0,to: w,by: step) {
                let u = min(w-1,x+Int(unit()*Float(step)))
                let v = min(h-1,y+Int(unit()*Float(step)))
                stroke(u,v,fine: false)
            }
        }
        for p in 0..<count where detail[p] != 0 && detail[p] != 4 {
            if detail[p] == 3 {
                // A one-pixel accent has no chord or neighbors to rasterize.
                let pigment = sample(p)
                paint(p,pigment + (paper-pigment)*(0.015 * min(1,light(pigment)/180)))
            } else if detail[p] == 2 || unit() < 0.48 {
                stroke(p%w,p/w,fine: true)
            }
        }
        for i in stride(from: 0,to: canvas.count,by: 4) {
            let alpha = Int(canvas[i+3])
            for k in 0..<3 { canvas[i+k] = UInt8((Int(canvas[i+k])*alpha + 127)/255) }
        }
        guard let provider = CGDataProvider(data: Data(canvas) as CFData),
              let result = CGImage(width: w,height: h,bitsPerComponent: 8,bitsPerPixel: 32,bytesPerRow: w*4,
                space: space,bitmapInfo: CGBitmapInfo(rawValue: info),
                provider: provider,decode: nil,shouldInterpolate: true,intent: .defaultIntent) else { return nil }
        return StampArt(result)
    }
}

// A paper never reads the editor draft, repairs metadata or consults the shelf.
// Serialize the cold projection and PDF rendering, sharing only verified artwork.
private final class PaperStampReader: @unchecked Sendable {
    private let queue = OperationQueue()
    private let images = NSCache<NSString, StampArt>()
    private var snapshot: BearyBookmarkStore.CardPrivacyProof?
    struct Source: Hashable {
        let row: BearyBookmarkStore.CardRowSource
        let lockRevision: Int?

        // This predicate runs on the physical primary, before any local
        // display normalization. Guest writers persist an explicit -1.
        init?(_ entry: Entry, account: Int) {
            guard entry.authorId == account, entry.isMine != false,
                  !entry.isArchived, !entry.isPlaceholder,
                  let source = BearyBookmarkStore.CardRowSource(entry) else { return nil }
            row = source
            lockRevision = entry.faceLockedAt
        }
    }
    private var rows = Set<Source>()
    // A negative hint only. It can skip work but never grant access.
    private var withoutStamps = [String: BearyEditorPreparedFile.Stamp]()
    init() {
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        images.totalCostLimit = 16 << 20
        images.countLimit = 48
    }

    // Check the one bound day before opening a cold manifest. A regular
    // attachment alone must never trigger an archive-wide ownership scan.
    private func hasPlacement(_ requested: Source, account: Int, meta: URL, live: () -> Bool) -> Bool {
        let row = requested.row
        guard live(), BearyEditorPreparedFile.safeRestorePath(meta),
              let stamp = BearyEditorPreparedFile.stamp(meta), stamp != .absent,
              withoutStamps[row.id] != stamp, let created = row.createdAt,
              let day = BearyBeijingDay.dayKey(ofMs: created, tzName: row.timeZone),
              BearyEntrySyncStore.isDayKey(day),
              let url = BearyEntrySyncStore.dayFileURL(accountId: account, dayKey: day),
              case .complete(let entries, _) = BearyEntrySyncStore.strictRepairDayRead(at: url) else { return false }
        let matches = entries.filter { $0.id == row.id }
        guard matches.count == 1, let primary = matches.first,
              Source(primary, account: account) == requested, live() else { return false }
        return BearyPaths.restoreAdmission.withAttachmentRead { _ in
            guard live(), let items = BearyDiaryAttachmentStore.completeExportAttachments(
                entryId: row.id, accountId: account), live(),
                BearyEditorPreparedFile.stamp(meta) == stamp else { return false }
            if items.contains(where: { $0.diaryStamp != nil && !$0.id.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix) }) {
                return true
            }
            self.withoutStamps[row.id] = stamp
            return false
        } == true
    }

    private func admits(_ requested: Source, account: Int, meta: URL, live: () -> Bool) -> Bool {
        if snapshot?.accountId != account || snapshot?.isCurrent() != true {
            guard hasPlacement(requested, account: account, meta: meta, live: live),
                  let proof = BearyBookmarkStore.CardPrivacyProof.current(accountId: account),
                  live(), let entries = BearyEntrySyncStore.strictOrdinaryExportOwners(
                    accountId: account, isCurrent: live),
                  live(), let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: account,
                    expectedSequence: proof.trashSequence, expectedPublication: proof.publication),
                  live(), let dead = BearyTombstoneStore.strictPeopleBlockedIds(accountId: account),
                  live(), proof.isCurrent() else { return false }
            // The export proof checks completeness and cross-day uniqueness.
            // Source additionally binds each unmodified row to its actual author.
            let denied = trash.union(dead)
            rows = Set(entries.compactMap { entry -> Source? in
                guard let id = entry.id, !denied.contains(id) else { return nil }
                return Source(entry, account: account)
            })
            snapshot = proof
        }
        return live() && rows.contains(requested)
    }

    func submit(_ work: BlockOperation, requested: Source, account: Int,
                permit: BearyAppLockReadAuthority.Permit, proof: BearyEntrySyncStore.RowSnapshot,
                ticket: BearyLocalClearDurableState.LocalMutationTicket,
                deliver: @escaping @MainActor ([(DiaryStamp, StampArt)]) -> Void) {
        let row = requested.row
        work.addExecutionBlock { [weak self, weak work] in
            func live() -> Bool {
                work?.isCancelled == false && permit.isCurrent && proof.current() &&
                    BearyLocalClearDurableState.acceptsLocalMutation(ticket)
            }
            guard let self, live(),
                  let dir = BearyDiaryAttachmentStore.entryDirectory(entryId: row.id, accountId: account,
                                                                      createRootDirectory: false),
                  FileManager.default.fileExists(atPath: dir.appendingPathComponent("meta.json").path),
                  self.admits(requested, account: account, meta: dir.appendingPathComponent("meta.json"), live: live),
                  let source = BearyDiaryAttachmentStore.capturePDFStickerProof(account: account, admittedIDs: [row.id]),
                  let files = source.read(entryId: row.id, authorized: live), !files.isEmpty else { return }
            var decoded = [(DiaryStamp, StampArt)]()
            for file in files {
                guard live(), source.current else { return }
                let key = "\(account):\(BearyCrypto.sha256Hex(file.bytes))" as NSString
                guard let art = self.images.object(forKey: key) ?? StampArt.decodeVerified(file.bytes, live: live),
                      live() else { return }
                self.images.setObject(art, forKey: key, cost: Int(art.image.size.width * art.image.size.height) * 4)
                decoded.append((file.pose, art))
            }
            // PDFStickerProof.current uses a nonblocking metadata lock. Don't
            // start another card read while this one awaits its final check.
            let result = decoded
            self.queue.isSuspended = true
            DispatchQueue.main.async { [weak work, queue = self.queue] in
                defer { queue.isSuspended = false }
                guard work?.isCancelled == false, permit.isCurrent, proof.current(), source.current else { return }
                deliver(result)
            }
        }
        queue.addOperation(work)
    }
}

@MainActor final class PaperStampBody: UITextView {
    private static var reader: PaperStampReader?
    private let board = StampBoard()
    private weak var original: UILabel?

    static func retireReader() { reader = nil }

    static func load(_ work: BlockOperation, entry: Entry, window: UIWindow,
                     owner: BearyBookmarkProjection.Owner, label: UILabel,
                     display: @escaping @MainActor (PaperStampBody) -> Void) {
        guard let requested = PaperStampReader.Source(entry, account: owner.accountId),
              let identity = BearyDiaryLock.MutationIdentity(), identity.accountId == owner.accountId,
              let proof = BearyEntrySyncStore.RowSnapshot.capture(),
              let permit = BearyAppLockManager.shared.capturePrivateRead(on: window,
                owner: BearyAppLockOwner(id: owner.accountId, generation: owner.sessionGeneration)) else { return }
        if reader == nil { reader = PaperStampReader() }
        reader?.submit(work, requested: requested, account: identity.accountId, permit: permit,
                      proof: proof, ticket: identity.clear) { [weak label, weak window] stamps in
            guard let label, let window, label.window === window, identity.active,
                  owner == BearyBookmarkStore.currentOwner(), !BearyDiaryLock.isLockedUnrevealed(entry: entry) else { return }
            let body = BearyFusionLayout.makeView { PaperStampBody(frame: .zero, textContainer: $0) }
            body.isEditable = false
            body.isSelectable = false
            body.isScrollEnabled = false
            body.isUserInteractionEnabled = false
            body.backgroundColor = .clear
            body.contentInsetAdjustmentBehavior = .never
            body.translatesAutoresizingMaskIntoConstraints = false
            body.textContainerInset = .zero
            body.textContainer.lineFragmentPadding = 0
            body.textContainer.maximumNumberOfLines = label.numberOfLines
            body.textContainer.lineBreakMode = label.lineBreakMode
            body.original = label
            body.isAccessibilityElement = label.isAccessibilityElement
            body.accessibilityElementsHidden = label.accessibilityElementsHidden
            body.accessibilityLabel = label.accessibilityLabel
            body.accessibilityHint = label.accessibilityHint
            body.accessibilityTraits = label.accessibilityTraits
            body.bounds.size.width = label.bounds.width
            body.updateText(label)
            body.board.installPaper(stamps, in: body)
            display(body)
        }
    }

    override func accessibilityActivate() -> Bool { original?.accessibilityActivate() ?? false }

    func updateText(_ label: UILabel) {
        font = label.font
        attributedText = label.attributedText
        board.layout()
    }

    func prepareForWidth(_ width: CGFloat) {
        guard width > 1, abs(bounds.width - width) > 0.5 else { return }
        bounds.size.width = width
        board.layout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        board.layout()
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
    private var transforming = false
    @objc func handleStickerGesture(_ g: UIGestureRecognizer) {
        guard let board, let text = board.text, let editor = board.editor else { return }
        let point = g.location(in: editor.view)
        if g.state == .began && !held {
            guard board.valid, text.markedTextRange == nil, board.active == nil,
                  !editor.publishButton.isHidden, !editor.isClosing, !editor.isDraftExitSaving else { return }
            board.active = self
            held = true
            moved = false
            transforming = false
            before = pose
            start = point
            board.begin(self)
        }
        guard held else { return }
        guard board.valid, text.markedTextRange == nil else { board.cancel(); return }
        if g.state == .began && !(g is UILongPressGestureRecognizer) {
            transforming = true
            board.target(nil)
        }
        if g.state == .cancelled || g.state == .failed {
            if gestureRecognizers?.contains(where: { $0 !== g && ($0.state == .changed || $0.state == .began) }) != true { board.cancel() }
            return
        }
        if g.state == .changed {
            if let pinch = g as? UIPinchGestureRecognizer {
                pose.width *= pinch.scale
                pinch.scale = 1
            } else if let spin = g as? UIRotationGestureRecognizer {
                pose.angle += spin.rotation
                spin.rotation = 0
            } else if g.numberOfTouches == 1 && !transforming {
                board.move(from: start, to: point)
                board.target(point)
                start = point
                moved = true
                return
            } else { return }
            moved = true
            board.resize(self)
        }
        if g.state == .ended {
            if gestureRecognizers?.contains(where: { $0.state == .changed || $0.state == .began }) == true { return }
            guard moved else { board.cancel(); return }
            if !transforming { board.move(from: start, to: point) }
            board.drop(self, at: transforming ? nil : point)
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
    private let bin = UIImageView(image: UIImage(systemName: "trash.fill"))
    private let lift = UIImageView()
    fileprivate weak var active: StampView?
    private var deleting = false
    var isDraggingStamp: Bool { active != nil }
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
        if active != nil { positionBin() }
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
    private var paperNodes: [(StampView, DiaryStamp)] = []

    fileprivate func installPaper(_ stamps: [(DiaryStamp, StampArt)], in body: UITextView) {
        text = body
        for (index, stamp) in stamps.enumerated() {
            let (pose, art) = stamp
            let node = StampView(art, id: String(index), pose: pose)
            node.isAccessibilityElement = false
            nodes[node.id] = node
            body.addSubview(node)
            paperNodes.append((node, pose))
        }
        paperNodes.sort { $0.1.y < $1.1.y }
        reflow()
    }

    // Constrain only the display copy. Collapse empty gaps beyond the preview,
    // keeping the original poses for every subsequent width or font change.
    private func fitPaper(_ body: UITextView) {
        body.textContainer.exclusionPaths = []
        body.layoutManager.ensureLayout(for: body.textContainer)
        var end = body.layoutManager.usedRect(for: body.textContainer).maxY
        var skipped: CGFloat = 0
        for (node, pose) in paperNodes {
            node.pose = pose
            place(node)
            if node.frame.width > width {
                node.pose.width *= width / node.frame.width
                place(node)
            }
            let edge = node.frame.width / (2 * width)
            node.pose.x = max(edge, min(1 - edge, pose.x))
            let half = node.frame.height / 2
            let y = node.center.y - skipped
            if y - half > end + 6 { skipped += y - half - end - 6 }
            node.pose.y = max(half, node.center.y - skipped) / width
            end = max(end, node.pose.y * width + half)
        }
    }

    private func flush() {
        guard active == nil, let text,
              flow.take(ready: width > 1 && text.markedTextRange == nil) else { return }
        lastWidth = width
        lastFont = text.font?.pointSize ?? 17
        if !paperNodes.isEmpty { fitPaper(text) }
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
        guard let editor, let text else { return }
        flow.suspended = true
        // Keep the recognizers on the original view. Only its artwork travels
        // above both scroll views, in the same space as the finger and the bin.
        lift.image = node.art.image
        lift.bounds = node.bounds
        lift.center = text.convert(node.center, to: editor.view)
        lift.transform = node.transform
        lift.alpha = 1
        node.image = nil
        scroll = (editor.scrollView.isScrollEnabled,editor.textView.isScrollEnabled)
        editor.scrollView.isScrollEnabled = false
        editor.textView.isScrollEnabled = false
        editor.publishButton.cancelTracking(with: nil)
        editor.publishButton.isHidden = true
        bin.contentMode = .center
        bin.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        bin.tintColor = .white
        bin.backgroundColor = .systemRed
        bin.layer.borderColor = UIColor.white.cgColor
        bin.layer.borderWidth = 0
        bin.isUserInteractionEnabled = true
        bin.accessibilityLabel = NSLocalizedString("stamp.delete", comment: "")
        bin.isAccessibilityElement = true
        editor.view.addSubview(bin)
        positionBin()
        editor.view.addSubview(lift)
        place(node)
        UIView.animate(withDuration: BearyMotion.stickerPickup, delay: 0, options: [.allowUserInteraction]) {
            self.lift.transform = node.transform
            self.lift.alpha = 0.91
        }
        BearyHaptics.stickerImpact(style: .soft, intensity: 0.45)
    }

    private func positionBin() {
        guard let editor else { return }
        let button = editor.publishButton
        bin.frame = button.convert(button.bounds, to: editor.view)
        bin.layer.cornerRadius = bin.bounds.height / 2
    }

    fileprivate func resize(_ node: StampView) {
        place(node)
        lift.bounds = node.bounds
        lift.transform = node.transform
    }

    fileprivate func move(from start: CGPoint, to point: CGPoint) {
        lift.center = CGPoint(x: lift.center.x + point.x - start.x, y: lift.center.y + point.y - start.y)
        if let text, let editor { active?.center = text.convert(lift.center, from: editor.view) }
    }

    fileprivate func target(_ point: CGPoint?) {
        positionBin()
        let over = point.map { UIBezierPath(roundedRect: bin.frame, cornerRadius: bin.layer.cornerRadius).contains($0) } ?? false
        guard over != deleting else { return }
        deleting = over
        bin.layer.borderWidth = over ? 2 : 0
        bin.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: over ? 24 : 20, weight: .semibold)
        lift.alpha = over ? 0.42 : 0.91
        BearyHaptics.selection()
    }

    fileprivate func drop(_ node: StampView, at point: CGPoint?) {
        guard valid, let editor, let text, let window = text.window else { cancel(); return }
        let finger = point ?? lift.center
        if let keyboard = editor.weatherKeyboardScreenFrame,
           window.screen.coordinateSpace.convert(keyboard, to: window).contains(editor.view.convert(finger, to: window)) {
            cancel()
            return
        }
        target(point)
        if deleting { commit(node, remove: true); return }
        let viewport = editor.scrollView
        guard editor.view.bounds.contains(finger),
              viewport.bounds.contains(viewport.convert(finger, from: editor.view)),
              text.bounds.contains(text.convert(finger, from: editor.view)) else { cancel(); return }
        // Convert once, using both live scroll offsets. commit applies the
        // original size and position limits before encoding the attachment.
        let center = text.convert(lift.center, from: editor.view)
        node.pose.x = center.x / width
        node.pose.y = center.y / width
        commit(node, remove: false)
    }

    func cancel() {
        guard active != nil else { return }
        release()
        flow.suspended = false
        flush()
    }
    private func release() {
        guard let node = active else { return }
        active = nil
        node.held = false
        if let before = node.before { node.pose = before }
        node.before = nil
        lift.layer.removeAllAnimations()
        lift.removeFromSuperview()
        lift.image = nil
        bin.removeFromSuperview()
        deleting = false
        editor?.publishButton.isHidden = false
        editor?.scrollView.isScrollEnabled = scroll.0
        editor?.textView.isScrollEnabled = scroll.1
        node.image = node.art.image
        place(node)
        node.alpha = 0.91
        UIView.animate(withDuration: BearyMotion.stickerRelease) { node.alpha = 1 }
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

    private var trayPanel: StampTrayPanel?
    private var pickerReturnsToShelf = false
    private var choices = [(Int,UUID,StampArt,StampArt?)]()
    private var nextSlot = 0
    private var job = UUID()
    private var requests = [VNGenerateForegroundInstanceMaskRequest]()
    private let work = OperationQueue()
    private var pickerDoc = UUID()
    private var busy = Set<UUID>()
    private var librarySnapshot: BearyEntrySyncStore.RowSnapshot?
    private var privateShelf = false
    // Organizer and editor cleanup retire the same real shelf, not a second
    // view or a toggle. Drag cancellation remains its own operation.
    func closeToolbarDock() { closeTray() }

    func closeForTextInput() {
        guard trayPanel != nil || librarySnapshot != nil || pickerDoc == job || authenticating || !requests.isEmpty else { return }
        closeToolbarDock()
    }

    // Only the actual toolbar button toggles. Other source and pagination
    // commands continue through their existing library/open implementations.
    func toggleToolbarDock() {
        if trayPanel != nil { closeToolbarDock(); return }
        open("file")
    }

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
        editor?.setStickerDock(nil, height: 0)
        trayPanel?.clear()
        trayPanel = nil
        pickerReturnsToShelf = false
        choices.removeAll()
        busy.removeAll()
        librarySnapshot = nil
        privateShelf = false
    }
    func open(_ id: String) {
        guard valid, let editor, editor.toolbarEditor == nil, !editor.isClosing,
              !editor.isDraftExitSaving, editor.presentedViewController == nil else { return }
        // The dock replaces the keyboard area; keep the editor's existing
        // keyboard layout and dismissal hooks responsible for actual geometry.
        editor.view.endEditing(true)
        guard valid, editor.toolbarEditor == nil else { return }
        if id == "file" { library(.ordinary); return }
        let fromShelf = librarySnapshot != nil
        if fromShelf { closeTray() }
        pickerReturnsToShelf = fromShelf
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
        guard let editor, valid, editor.toolbarEditor == nil, !editor.isClosing,
              !editor.isDraftExitSaving else { closeTray(); return }
        if let proof = librarySnapshot {
            guard let owner, proof.current(), shelfGate.allows(job),
                  !privateShelf || access?.permits(partition, document, owner.accountId) == true else { closeTray(); return }
        }
        let panel = trayPanel ?? StampTrayPanel()
        let bar = panel.strip
        if trayPanel == nil, librarySnapshot == nil, !UserDefaults.standard.bool(forKey: "beary.sticker.hint.seen") {
            let hint = NSLocalizedString("stamp.hint", comment: "")
            editor.showToast(message: hint)
            UIAccessibility.post(notification: .announcement, argument: hint)
            UserDefaults.standard.set(true, forKey: "beary.sticker.hint.seen")
        }
        if trayPanel == nil {
            trayPanel = panel
            panel.done.addAction(UIAction { [weak self] _ in self?.closeTray() }, for: .touchUpInside)
            panel.heightDidChange = { [weak self, weak panel] in
                guard let self, let panel, self.trayPanel === panel,
                      let editor = self.editor, self.valid, editor.toolbarEditor == nil else { return }
                editor.setStickerDock(panel, height: panel.desiredHeight)
            }
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(dismissTray))
            swipe.direction = .down
            bar.addGestureRecognizer(swipe)
        }

        // Preserve the shelf's exact admission and pagination, but keep the
        // extra commands in one secondary native menu rather than a blue row.
        let token = job, shelf = librarySnapshot != nil
        func command(_ key: String, _ symbol: String, _ action: @escaping (StampBoard) -> Void) -> UIAction {
            UIAction(title: NSLocalizedString(key, comment: ""), image: UIImage(systemName: symbol)) { [weak self] _ in
                guard let self, self.valid, self.job == token, self.editor?.toolbarEditor == nil,
                      !shelf || self.librarySnapshot?.current() == true else { return }
                action(self)
            }
        }
        var actions: [UIAction] = []
        if shelf {
            if pageIndex > 0 {
                actions.append(command("stamp.previous", "chevron.left") { board in
                    board.library(board.partition, grant: board.access, removed: board.showingRemoved, page: board.pageIndex - 1)
                })
            }
            if hasNext {
                actions.append(command("stamp.next", "chevron.right") { board in
                    board.library(board.partition, grant: board.access, removed: board.showingRemoved, page: board.pageIndex + 1)
                })
            }
            actions.append(command(showingRemoved ? "stamp.back" : "stamp.removed",
                                   showingRemoved ? "arrow.uturn.backward" : "clock.arrow.circlepath") { board in
                board.library(board.partition, grant: board.access, removed: !board.showingRemoved)
            })
            if !showingRemoved {
                if privateShelf {
                    actions.append(command("stamp.back", "arrow.uturn.backward") { $0.library(.ordinary) })
                } else {
                    actions.append(command("stamp.private", "lock") { $0.unlock(.locked) })
                    actions.append(command("stamp.vault", "archivebox") { $0.unlock(.vault) })
                }
            }
        } else {
            actions.append(command("stamp.back", "arrow.uturn.backward") { $0.library(.ordinary) })
        }
        panel.more.menu = UIMenu(children: actions)
        panel.more.isHidden = actions.isEmpty

        choices.sort { $0.0 < $1.0 }
        var tiles: [UIView] = []
        if !privateShelf && !showingRemoved {
            let add = panel.add
            var sources = [command("timeline.composer.add_image", "photo.on.rectangle") { $0.open("image") }]
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                sources.append(command("composer.camera.take_photo", "camera") { $0.open("camera") })
            }
            add.menu = UIMenu(children: sources)
            if add.superview !== bar { bar.addSubview(add) }
            tiles.append(add)
        } else {
            panel.add.menu = nil
            panel.add.removeFromSuperview()
        }
        let old = bar.subviews.compactMap { $0 as? StampButton }
        var keep = Set<ObjectIdentifier>()
        for (_, id, original, wax) in choices {
            for (style, art) in [original, wax].enumerated() {
                guard let art else { continue }
                let key = id.uuidString + String(style)
                let button = old.first { $0.key == key } ?? StampButton()
                if button.superview == nil {
                    button.key = key
                    button.setImage(art.image, for: .normal)
                    button.imageView?.contentMode = .scaleAspectFit
                    button.accessibilityLabel = NSLocalizedString(style == 0 ? "stamp.original" : "stamp.wax", comment: "")
                    button.accessibilityHint = NSLocalizedString("stamp.hint", comment: "")
                    button.accessibilityTraits = style == 0 && wax != nil ? [.button, .selected] : .button
                    button.onDrop = { [weak self] location in self?.insert(art, id: id, point: location) }
                    button.onRemove = { [weak self] in self?.discard(id) }
                    if shelf {
                        button.configureRemoval(showingRemoved ? "stamp.restore" : "stamp.forget")
                        if showingRemoved { button.accessibilityHint = NSLocalizedString("stamp.restore", comment: "") }
                    }
                    bar.addSubview(button)
                    button.alpha = 0
                    if !UIAccessibility.isReduceMotionEnabled {
                        button.transform = CGAffineTransform(translationX: 0, y: 5).scaledBy(x: 0.88, y: 0.88)
                    }
                    UIView.animate(withDuration: BearyMotion.stickerReveal) {
                        button.alpha = 1
                        button.transform = .identity
                    }
                }
                tiles.append(button)
                keep.insert(ObjectIdentifier(button))
            }
        }
        for button in old where !keep.contains(ObjectIdentifier(button)) { button.removeFromSuperview() }
        panel.setTiles(tiles)
        editor.setStickerDock(panel, height: panel.desiredHeight)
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
        // Pending Vision work may still be producing other selected photos.
        // Keep its existing job alive even when the last ready stamp is used.
        showTray()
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
        guard valid, let editor, editor.toolbarEditor == nil, !editor.isClosing,
              !editor.isDraftExitSaving, let account = owner?.accountId,
              let proof = grant?.revision ?? BearyEntrySyncStore.RowSnapshot.capture(),
              let claim = BearyPeoplePublicationFence.shared.voiceClaim(), claim.publication == proof.publication,
              target == .ordinary || grant?.permits(target,document,account) == true else { return }
        showingRemoved = removed
        pageIndex = page
        hasNext = false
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
        // Show the real chrome immediately; admitted thumbnails arrive through
        // the existing asynchronous proof-gated read above.
        showTray()
        work.addOperation(read)
    }
}

extension StampBoard: PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let token = pickerDoc, returnToShelf = pickerReturnsToShelf
        picker.dismiss(animated: true) { [weak self] in
            guard let self, self.valid, token == self.job else { return }
            self.pickerReturnsToShelf = false
            if results.isEmpty, returnToShelf { self.library(.ordinary); return }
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
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        let token = pickerDoc, returnToShelf = pickerReturnsToShelf
        picker.dismiss(animated: true) { [weak self] in
            guard let self, self.valid, token == self.job else { return }
            self.pickerReturnsToShelf = false
            if returnToShelf { self.library(.ordinary) }
        }
    }
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let token = pickerDoc, returnToShelf = pickerReturnsToShelf
        let image = info[.originalImage] as? UIImage
        picker.dismiss(animated: true) { [weak self] in
            guard let self, self.valid, token == self.job else { return }
            self.pickerReturnsToShelf = false
            guard let image else {
                if returnToShelf { self.library(.ordinary) }
                return
            }
            self.nextSlot += 1
            self.process(image,slot: self.nextSlot,token: token)
        }
    }
}

// The actual editor dock: one 58pt horizontal row, six visible cells when
// space permits, with the original vertical drag-to-insert gesture intact.
private final class StampTrayPanel: UIView {
    let strip = UIScrollView()
    let done = BearyHit44Button(type: .system)
    let more = BearyHit44Button(type: .system)
    let add = StampAddButton()
    private let title = UILabel()
    private let divider = UIView()
    private var tiles: [UIView] = []
    private weak var scrollAnchor: UIView?
    private var anchorDelta: CGFloat = 0
    private var lastHeight: CGFloat = 0
    var heightDidChange: (() -> Void)?

    private var headerHeight: CGFloat {
        max(44, ceil(max(title.font.lineHeight, done.titleLabel?.font.lineHeight ?? 0)) + 8)
    }
    var desiredHeight: CGFloat { 4 + headerHeight + 58 + 8 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        divider.backgroundColor = BearyColors.line
        title.text = NSLocalizedString("stamp.name", comment: "")
        title.font = BearyDynamicType.buttonFont()
        title.adjustsFontForContentSizeCategory = true
        title.textColor = BearyColors.ink
        title.textAlignment = .center
        title.accessibilityTraits = .header
        done.setTitle(NSLocalizedString("common.done", comment: ""), for: .normal)
        done.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        done.titleLabel?.font = BearyDynamicType.secondarySemiboldFont()
        done.titleLabel?.adjustsFontForContentSizeCategory = true
        done.bearyAddPressFeedback()
        more.tintColor = BearyColors.ink
        more.setImage(BearyIconImages.image(named: "icon_more", pointSize: 20) ?? UIImage(systemName: "ellipsis"), for: .normal)
        more.accessibilityLabel = NSLocalizedString("settings.help.more_title", comment: "")
        more.showsMenuAsPrimaryAction = true
        strip.showsHorizontalScrollIndicator = false
        strip.showsVerticalScrollIndicator = false
        strip.alwaysBounceVertical = false
        strip.delaysContentTouches = false
        strip.contentInsetAdjustmentBehavior = .never
        add.showsMenuAsPrimaryAction = true
        let chrome: [UIView] = [divider, title, more, done, strip]
        for child in chrome { addSubview(child) }
        lastHeight = desiredHeight
    }
    required init?(coder: NSCoder) { return nil }

    func setTiles(_ next: [UIView]) {
        scrollAnchor = tiles.first { $0.superview === strip && $0.frame.maxX > strip.contentOffset.x }
        anchorDelta = (scrollAnchor?.frame.minX ?? 0) - strip.contentOffset.x
        tiles = next
        setNeedsLayout()
    }

    func clear() {
        heightDidChange = nil
        more.menu = nil
        add.menu = nil
        tiles.forEach { $0.removeFromSuperview() }
        tiles.removeAll()
        scrollAnchor = nil
        strip.contentSize = .zero
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inner = max(0, bounds.width - 20)
        let actualHeader = min(headerHeight, max(0, bounds.height - 4))
        let side = min(max(44, done.sizeThatFits(CGSize(width: inner, height: headerHeight)).width + 10), max(44, inner / 3))
        divider.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1 / max(1, traitCollection.displayScale))
        let headerVisible = actualHeader >= 44 && inner >= 88
        more.frame = CGRect(x: 10, y: 4, width: side, height: actualHeader)
        done.frame = CGRect(x: 10 + inner - side, y: 4, width: side, height: actualHeader)
        title.frame = CGRect(x: 10 + side, y: 4, width: max(0, inner - 2 * side), height: actualHeader)
        more.isUserInteractionEnabled = headerVisible
        done.isUserInteractionEnabled = headerVisible
        more.accessibilityElementsHidden = !headerVisible
        done.accessibilityElementsHidden = !headerVisible
        let rowHeight = min(58, max(0, bounds.height - actualHeader - 12))
        strip.frame = CGRect(x: 10, y: 4 + actualHeader, width: inner, height: rowHeight)
        strip.isHidden = rowHeight < 44
        strip.accessibilityElementsHidden = strip.isHidden
        // Do not compress hit targets on a narrow split view.
        let visible = max(1, min(6, Int((inner + 3) / 47)))
        let width = max(44, (inner - CGFloat(visible - 1) * 3) / CGFloat(visible))
        for (i, tile) in tiles.enumerated() {
            tile.bounds.size = CGSize(width: width, height: max(44, rowHeight))
            tile.center = CGPoint(x: CGFloat(i) * (width + 3) + width / 2, y: max(44, rowHeight) / 2)
        }
        let contentWidth = max(inner, CGFloat(tiles.count) * (width + 3) - 3)
        strip.contentSize = CGSize(width: contentWidth, height: max(44, rowHeight))
        let maxOffset = max(0, contentWidth - inner)
        if let anchor = scrollAnchor, tiles.contains(where: { $0 === anchor }) {
            strip.contentOffset.x = min(maxOffset, max(0, anchor.frame.minX - anchorDelta))
        } else if strip.contentOffset.x > maxOffset {
            strip.contentOffset.x = maxOffset
        }
        scrollAnchor = nil
        if abs(lastHeight - desiredHeight) > 0.5 {
            lastHeight = desiredHeight
            DispatchQueue.main.async { [weak self] in self?.heightDidChange?() }
        }
    }
}

private final class StampAddButton: BearyHit44Button {
    private let outline = CAShapeLayer()
    private let plus = UIImageView(image: UIImage(systemName: "plus"))
    private let caption = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityLabel = NSLocalizedString("stamp.add", comment: "")
        accessibilityTraits = .button
        outline.fillColor = UIColor.clear.cgColor
        outline.lineDashPattern = [3, 3]
        outline.lineWidth = 1
        layer.addSublayer(outline)
        plus.tintColor = BearyColors.ink
        plus.contentMode = .scaleAspectFit
        plus.isUserInteractionEnabled = false
        caption.text = NSLocalizedString("stamp.add", comment: "")
        caption.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 11))
        caption.adjustsFontForContentSizeCategory = true
        caption.textColor = BearyColors.gray
        caption.textAlignment = .center
        caption.isUserInteractionEnabled = false
        caption.isAccessibilityElement = false
        addSubview(plus)
        addSubview(caption)
    }
    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        outline.frame = bounds
        outline.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: BearyCorners.single).cgPath
        outline.strokeColor = BearyColors.ink.withAlphaComponent(0.27).resolvedColor(with: traitCollection).cgColor
        let measured = caption.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        let showCaption = measured.width <= bounds.width - 4 && measured.height + 26 <= bounds.height
        caption.isHidden = !showCaption
        let height = showCaption ? 24 + 2 + measured.height : 24
        let y = (bounds.height - height) / 2
        plus.frame = CGRect(x: (bounds.width - 24) / 2, y: y, width: 24, height: 24)
        caption.frame = CGRect(x: 2, y: y + 26, width: max(0, bounds.width - 4), height: measured.height)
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
    override func imageRect(forContentRect contentRect: CGRect) -> CGRect {
        let side = max(0, min(48, min(contentRect.width - 8, contentRect.height - 8)))
        return CGRect(x: contentRect.midX - side / 2, y: contentRect.midY - side / 2, width: side, height: side)
    }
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
