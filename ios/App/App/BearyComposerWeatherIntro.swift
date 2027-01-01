import UIKit
import ImageIO

/// 编辑器的一次性天气层。不持有编辑器或正文。
@MainActor
final class BearyComposerWeatherIntro {
    private static let duration: CFTimeInterval = 2.4
    private static let paperWidth: CGFloat = 88
    // 与 BearyText 的九个公开键及三个历史键一致。moon 仅是夜间的资源名。
    private enum Kind: String {
        case sun, cloud, cloudy, rain, snow, fog, thunder, wind, night, drizzle, hail, overcast
    }
    private var requested: Kind?
    var pending: String? { requested?.rawValue }
    private(set) var scene: CALayer?
    private var editedDocument: Int?

    // 删空、保存或旧天气回填不等于换稿。仅拦截自动展示，手动选择仍由编辑器校验。
    func recordInput(in document: Int) {
        if editedDocument != document { editedDocument = document }
    }

    func allowsAutomaticPlayback(in document: Int) -> Bool {
        editedDocument != document
    }

    func request(_ key: String?, offscreen: Bool) {
        cancel()
        guard !offscreen, let key else { return }
        requested = Kind(rawValue: key)
    }

    func cancel() {
        requested = nil
        guard let old = scene else { return }
        scene = nil
        old.removeFromSuperlayer()
        old.removeAllAnimations()
    }

    func finish(_ completed: CALayer) {
        guard scene === completed else { return }
        cancel()
    }

    // 串行准备，单个编辑器最多保留最近一种天气。仅传递只读轨迹和不可变位图。
    actor Loader {
        private var cached: Prepared?

        func prepare(_ key: String) -> Prepared? {
            guard !Task.isCancelled else { return nil }
            if let cached, cached.key == key { return cached }
            guard let result = Prepared.read(key), !Task.isCancelled else { return nil }
            cached = result
            return result
        }
    }

    struct Prepared: Sendable {
        let key: String
        fileprivate let strokes: [Stroke]
        fileprivate let fade: [Double]
        fileprivate let textures: [String: CGImage]

        static func read(_ key: String) -> Prepared? {
            guard Kind(rawValue: key) != nil, !Task.isCancelled,
                  let folder = Bundle(for: BearyComposerWeatherIntro.self)
                    .resourceURL?.appendingPathComponent("BreezeWeather"),
                  let data = try? Data(contentsOf: folder.appendingPathComponent(key + ".plist")), // local-first: allow Bundled BreezeWeather plist only, key validated by Kind
                  !Task.isCancelled,
                  let motion = try? PropertyListDecoder().decode(Motion.self, from: data),
                  motion.fade.count == 73, (1...43).contains(motion.marks.count),
                  motion.marks.allSatisfy({ $0.valid }) else { return nil }

            var textures = [String: CGImage]()
            let options = [kCGImageSourceShouldCache: true,
                           kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            for name in Set(motion.marks.map(\.name)).union(["edge"]) {
                let url = folder.appendingPathComponent(name + ".png")
                guard !Task.isCancelled,
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
                textures[name] = image
            }
            var strokes = [Stroke]()
            for mark in motion.marks {
                guard !Task.isCancelled else { return nil }
                strokes.append(Stroke(mark))
            }
            return Prepared(key: key, strokes: strokes, fade: motion.fade, textures: textures)
        }
    }

    private static func paperTop(width: CGFloat, hintWidth: CGFloat, hintBottom: CGFloat) -> CGFloat {
        width >= hintWidth + 4 + paperWidth ? 34 : max(34, hintBottom + 4)
    }

    // The approved 120pt region is the ordinary one-line case. A wrapped
    // prompt can legitimately leave free space farther down the same body.
    // Extend only the transparent scene, never the art or the text layout.
    static func requiredSceneHeight(width: CGFloat, hintWidth: CGFloat, hintBottom: CGFloat) -> CGFloat {
        max(120, paperTop(width: width, hintWidth: hintWidth, hintBottom: hintBottom) + 76)
    }

    static func paperFrame(in frame: CGRect, hintWidth: CGFloat, hintBottom: CGFloat) -> CGRect? {
        // An unmeasured prompt may sit beside the artwork, never above it.
        guard frame.width.isFinite, frame.height.isFinite, hintWidth.isFinite, frame.width >= paperWidth,
              frame.height >= requiredSceneHeight(width: frame.width, hintWidth: hintWidth, hintBottom: hintBottom) else { return nil }
        let y = paperTop(width: frame.width, hintWidth: hintWidth, hintBottom: hintBottom)
        return CGRect(x: frame.width - paperWidth, y: y, width: paperWidth, height: 76)
    }

    // 风有 43 笔。分批构造离屏图层，期间主线程可处理输入，不跨暂停点持有事务。
    // 暂停父层并给子动画指定非零的本地起点，避免不同批次各自从提交时刻开始计时。
    private static let windStart: CFTimeInterval = 0.000001

    static func stageWind(_ prepared: Prepared,
                          afterBatch: ((CALayer, CFTimeInterval) -> Void)? = nil) async throws -> CALayer {
        try Task.checkCancellation()
        let paper = CALayer()
        paper.speed = 0
        let count = prepared.strokes.count
        let batch = 11
        for start in stride(from: 0, to: count, by: batch) {
            if start > 0 { try await Task.sleep(nanoseconds: 10_000_000) }
            try Task.checkCancellation()
            // 只有测试传入观察者。计时仅覆盖当前批次的同步构造，不包含挂起等待。
            let began = afterBatch == nil ? 0 : CACurrentMediaTime()
            appendWindBatch(prepared, range: start..<min(start + batch, count), to: paper)
            afterBatch?(paper, CACurrentMediaTime() - began)
        }
        try Task.checkCancellation()
        return paper
    }

    private static func appendWindBatch(_ prepared: Prepared, range: Range<Int>, to paper: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        appendStrokes(prepared, range: range, to: paper, startTime: windStart)
        CATransaction.commit()
    }

    func play(_ prepared: Prepared, stagedWind: CALayer? = nil, in stack: CALayer, below body: CALayer,
              frame: CGRect, hintWidth: CGFloat, hintBottom: CGFloat = .infinity,
              empty: Bool, today: Bool, active: Bool, reduceMotion: Bool, constrained: Bool,
              rightToLeft: Bool, dark: Bool) {
        guard let key = requested, prepared.key == key.rawValue else { return }
        requested = nil
        guard empty, today, active, !reduceMotion, !constrained, !rightToLeft,
              body.superlayer === stack,
              let placement = Self.paperFrame(in: frame, hintWidth: hintWidth, hintBottom: hintBottom) else { return }
        if let stagedWind {
            guard key == .wind, stagedWind.superlayer == nil, stagedWind.speed == 0,
                  stagedWind.sublayers?.count == prepared.strokes.count else { return }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let root = CALayer()
        root.frame = CGRect(origin: frame.origin, size: CGSize(width: frame.width,
            height: Self.requiredSceneHeight(width: frame.width, hintWidth: hintWidth, hintBottom: hintBottom)))
        root.masksToBounds = true
        root.opacity = 0
        stack.insertSublayer(root, below: body)
        scene = root

        let paper = stagedWind ?? CALayer()
        paper.frame = placement
        paper.masksToBounds = true
        let edge = CALayer()
        edge.frame = paper.bounds
        edge.contents = prepared.textures["edge"]
        paper.mask = edge
        root.addSublayer(paper)
        CATransaction.setCompletionBlock { [weak self, weak root] in
            guard let root else { return }
            self?.finish(root)
        }

        let fadeStart: CFTimeInterval
        if stagedWind != nil {
            // Detached batches may have crossed a CA commit without a render tree.
            // Restore only discarded tracks while the paper clock is still paused.
            for (stroke, track) in zip(paper.sublayers ?? [], prepared.strokes) {
                let expected = (track.points == nil ? 0 : 1) + (track.sizes == nil ? 0 : 1)
                    + (track.angles == nil ? 0 : 1) + (track.alpha == nil ? 0 : 1)
                if (stroke.animationKeys()?.count ?? 0) != expected {
                    Self.installTracks(track, on: stroke, startTime: Self.windStart)
                }
            }
            paper.beginTime = root.convertTime(CACurrentMediaTime(), from: nil)
            paper.speed = 1
            fadeStart = paper.beginTime + Self.windStart
        } else {
            Self.appendStrokes(prepared, range: prepared.strokes.indices, to: paper, startTime: 0)
            fadeStart = 0
        }
        Self.animate(root, "opacity", prepared.fade.map { $0 * (dark ? 0.86 : 1) }, startTime: fadeStart)
        CATransaction.commit()
    }

    private static func appendStrokes(_ prepared: Prepared, range: Range<Int>, to paper: CALayer,
                                      startTime: CFTimeInterval) {
        for track in prepared.strokes[range] {
            let mark = track.mark
            let stroke = CALayer()
            stroke.contents = prepared.textures[mark.name]
            stroke.opacity = Float(mark.a[0])
            stroke.position = mark.point(0)
            stroke.bounds.size = mark.size(0)
            stroke.transform = CATransform3DMakeRotation(CGFloat(mark.r[0]), 0, 0, 1)
            paper.addSublayer(stroke)
            installTracks(track, on: stroke, startTime: startTime)
        }
    }

    private static func installTracks(_ track: Stroke, on stroke: CALayer, startTime: CFTimeInterval) {
        let times = track.times
        if let points = track.points { animate(stroke, "position", points, times, startTime: startTime) }
        if let sizes = track.sizes { animate(stroke, "bounds.size", sizes, times, startTime: startTime) }
        if let angles = track.angles { animate(stroke, "transform.rotation.z", angles, times, startTime: startTime) }
        if let alpha = track.alpha { animate(stroke, "opacity", alpha, times, startTime: startTime) }
    }

    // 按曲率精简的轨迹由合成器插值。固定属性只保存初值，无计时器或逐帧绘制。
    private static func animate(_ layer: CALayer, _ path: String, _ values: [Any], _ times: [NSNumber]? = nil,
                                startTime: CFTimeInterval) {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.beginTime = startTime
        animation.duration = Self.duration
        animation.values = values
        animation.keyTimes = times
        animation.calculationMode = .linear
        layer.add(animation, forKey: path)
    }

    // 只封装新建的不可变 NSNumber / NSValue，不跨线程传递图层或动画对象。
    fileprivate struct Stroke: @unchecked Sendable {
        let mark: Mark
        let times: [NSNumber]
        let points, sizes: [NSValue]?
        let angles, alpha: [NSNumber]?

        init(_ source: Mark) {
            mark = source
            times = source.t.map { NSNumber(value: $0) }
            points = source.x.count > 1 || source.y.count > 1
                ? source.t.indices.map { NSValue(cgPoint: source.point($0)) } : nil
            sizes = source.w.count > 1 || source.h.count > 1
                ? source.t.indices.map { NSValue(cgSize: source.size($0)) } : nil
            angles = source.r.count > 1 ? source.r.map { NSNumber(value: $0) } : nil
            alpha = source.a.count > 1 ? source.a.map { NSNumber(value: $0) } : nil
        }
    }

    fileprivate struct Motion: Decodable, Sendable {
        let marks: [Mark]
        let fade: [Double]
    }

    fileprivate struct Mark: Decodable, Sendable {
        let name: String
        let t, x, y, w, h, r, a: [Double]

        var valid: Bool {
            (2...64).contains(t.count) && t.first == 0 && t.last == 1 &&
                zip(t, t.dropFirst()).allSatisfy { $0.0 < $0.1 } &&
                [x, y, w, h, r, a].allSatisfy { $0.count == 1 || $0.count == t.count }
        }

        func point(_ i: Int) -> CGPoint {
            CGPoint(x: x[x.count == 1 ? 0 : i], y: y[y.count == 1 ? 0 : i])
        }

        func size(_ i: Int) -> CGSize {
            CGSize(width: w[w.count == 1 ? 0 : i], height: h[h.count == 1 ? 0 : i])
        }
    }
}
