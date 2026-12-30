import UIKit
import ImageIO
import UniformTypeIdentifiers

// ===== 用户自传 GIF：内联图片记号 [gif:<rand>] =====
// 正文/标题里的自定义心情图只存记号（rand = 服务端 image key 里的随机部分，
// 如 `123/1794482000000_ab12cd34.gif` → `ab12cd34`），完整 key 随日记
// images 数组走（发布/更新/GC 共用照片口径）；旧客户端看不到图时只显示
// 记号原文，不崩。记号名仍叫 gif，常规图片（JPEG/PNG）也走同一记号；
// 只有 .gif 才播动画，非 gif 只显首帧静态图。卡片/详情/时间线用覆盖层
// 播动画（UILabel 不能直接播附件动画）；编辑器正文/标题是 UITextView，
// 附件同样只画首帧，动画走同一覆盖层的 UITextView 宿主版（覆盖视图不收
// 触摸、不拦点按与选区）。减动效下一律首帧静态图；
// 覆盖层监听减动效变化，已显示的 GIF 在开关打开后立即切静帧、关闭后恢复
// 动画（第 25 轮 7）。
// 服务端口径（见 ~/workspace/beary-gif-upload-server.diff）：GIF 解码后
// 1MB 上限（照片仍 5MB）、单边 ≤1000px、帧数 ≤200；取图按 key 鉴权，
// 引用日记作者本人与本人库成员放行；库只引用 key、不复制文件。
// 自定义库放宽到常规图片的服务端 diff 见
// ~/workspace/beary-gif-library-images-server.diff（/add 端点放宽 .gif 校验）。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

enum BearyGIF {

    /// GIF 解码后上限 1MB（服务端同值；超了服务端 413 'gif too large'）。
    static let maxBytes = 1 * 1024 * 1024
    /// 单边 ≤1000px（服务端同值）。
    static let maxSide = 1000
    /// 帧数 ≤200（服务端同值，走 image descriptor 计数）。
    static let maxFrames = 200
    /// 解帧上限：帧压到 200px、最多 40 帧。
    static let maxDecodedFrames = 40
    static let maxDecodedSide: CGFloat = 200
    /// 动画帧槽上限：变速帧按停留时间在动画里占多槽（同一 UIImage 复用，
    /// 只多存数组引用、不复制像素），总槽数封顶，避免长停留帧把槽数撑爆。
    static let maxAnimatedSlots = 200

    /// 解码结果：动画图 + 原始循环次数 + 单次播放总时长。
    /// loopCount：nil = 资源未声明循环块，沿用旧口径无限循环；
    /// 0 = 资源声明无限循环；>0 = 总共播放这么多次。
    struct DecodedGIF {
        let image: UIImage
        let loopCount: Int?
        let duration: TimeInterval
    }

    /// 自定义表情上传尺寸（微信表情包模式，2026-11-20 Li 定）：
    /// 最长边 240px（2x 下约 120pt 显示，够锐利又够小）；静态图 JPEG q0.85。
    /// 240px 的 GIF 压完通常几十到几百 KB，远小于旧的 1MB／1000px 原样上传。
    static let emojiMaxSide: CGFloat = 240
    static let emojiJPEGQuality: CGFloat = 0.85

    /// 压完文件的 SHA-256 指纹（hex 小写）：上传去重用——同一张表情传两次
    /// 是同一个指纹，服务端直接回原来那个 key、不再存一份。只对压完后的
    /// 文件算（GIF 是缩放后的字节、静态图是 JPEG 转码后的字节）。
    static func sha256Hex(_ data: Data) -> String {
        BearyCrypto.sha256Hex(data)
    }

    static func isGIFData(_ data: Data) -> Bool {
        guard data.count >= 6 else { return false }
        return data[0] == 0x47 && data[1] == 0x49 && data[2] == 0x46 && data[3] == 0x38
            && (data[4] == 0x37 || data[4] == 0x39) && data[5] == 0x61
    }

    /// GIF 头信息：逻辑屏宽高 + 帧数（沿块结构走，数 0x2C 的个数，不在
    /// 压缩数据里数裸字节，否则误计）。与服务端 gifInfo 同款走法；
    /// 结构非法返回 nil。
    static func info(_ data: Data) -> (w: Int, h: Int, frames: Int)? {
        guard isGIFData(data), data.count >= 13 else { return nil }
        let w = Int(data[6]) | (Int(data[7]) << 8)
        let h = Int(data[8]) | (Int(data[9]) << 8)
        let packed = data[10]
        var off = 13
        if packed & 0x80 != 0 { off += 3 * (1 << ((Int(packed) & 0x07) + 1)) }
        var frames = 0
        while off < data.count {
            let b = data[off]
            if b == 0x3B { break }
            if b == 0x2C {
                frames += 1
                guard off + 10 <= data.count else { return nil }
                let ipacked = data[off + 9]
                off += 10
                if ipacked & 0x80 != 0 { off += 3 * (1 << ((Int(ipacked) & 0x07) + 1)) }
                off += 1
                while off < data.count {
                    let n = Int(data[off])
                    off += 1 + n
                    if n == 0 { break }
                }
            } else if b == 0x21 {
                off += 2
                while off < data.count {
                    let n = Int(data[off])
                    off += 1 + n
                    if n == 0 { break }
                }
            } else {
                return nil
            }
        }
        return (w, h, frames)
    }

    /// 首帧静态图（减动效 / 编辑器 / 占位都用它；CGImageSource 首帧解码
    /// 对 JPEG/PNG 同样成立，不只限 GIF——非 gif 的自定义心情图也靠它显静态图）。
    static func firstFrameImage(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// 首帧静态图压到解帧上限边长（共享解帧缓存用）：展示尺寸由附件
    /// 字号定（正文 16pt 下约 30pt），200px 足够，不存全分辨率首帧。
    static func firstFrameImageCapped(_ data: Data) -> UIImage? {
        guard let first = firstFrameImage(data) else { return nil }
        return BearyImagePrep.resized(first, maxSide: maxDecodedSide)
    }

    /// 解帧成 animated UIImage：帧压到 200px、最多 40 帧；延时取
    /// UnclampedDelayTime → DelayTime，<0.02 按 0.1 计；减动效只回首帧。
    /// 兼容旧调用：只取动画图时用它；要循环次数与单次时长时用 decodedImage。
    static func animatedImage(_ data: Data) -> UIImage? {
        return decodedImage(data)?.image
    }

    /// 解帧成动画（含循环次数与单次时长）：
    /// - 全程抽帧（第 25 轮 64）：帧数超上限时按总帧数均匀取 maxDecodedFrames
    ///   帧覆盖全程，不再只取前 40 帧；解出的像素量与旧口径相同，不加内存。
    /// - 帧延时（第 25 轮 65）：UIImage.animatedImage 只能均分时长，这里按
    ///   各帧实际停留时间占槽——一帧在动画数组里重复出现多次（同一 UIImage
    ///   复用，不复制像素），停留久的帧占槽多，总时长仍为各帧延时之和；
    ///   被抽掉的帧的延时并进代表它的采样帧。
    /// - 循环次数（第 25 轮 66）：读 GIF 循环块（NETSCAPE2.0 loop count）；
    ///   未声明或声明 0 均为无限循环，声明 N>0 为总共播 N 次。
    /// 减动效时只回首帧（loopCount 为 nil、duration 为 0，调用方按静帧处理）。
    static func decodedImage(_ data: Data) -> DecodedGIF? {
        if UIAccessibility.isReduceMotionEnabled {
            guard let first = firstFrameImage(data) else { return nil }
            return DecodedGIF(image: first, loopCount: nil, duration: 0)
        }
        guard isGIFData(data), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        // 全程抽帧：≤ 上限全解；超上限按总帧数均匀取帧。
        var indices: [Int] = []
        if count <= maxDecodedFrames {
            indices = Array(0..<count)
        } else {
            for i in 0..<maxDecodedFrames { indices.append(i * count / maxDecodedFrames) }
        }
        // 各采样帧的有效延时 = 它所代表的那段原帧的延时之和。
        var frames: [(image: UIImage, delay: TimeInterval)] = []
        for (j, index) in indices.enumerated() {
            let end = j + 1 < indices.count ? indices[j + 1] : count
            var delay: TimeInterval = 0
            for k in index..<end { delay += delayForFrame(source: source, index: k) }
            guard let cg = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            let raw = UIImage(cgImage: cg)
            frames.append((BearyImagePrep.resized(raw, maxSide: maxDecodedSide), delay))
        }
        guard !frames.isEmpty else { return nil }
        let totalDuration = frames.reduce(0) { $0 + $1.delay }
        if frames.count == 1 { return DecodedGIF(image: frames[0].image, loopCount: loopCount(of: source), duration: max(totalDuration, 0.1)) }
        // 按停留时间占槽：量化单位取最小有效延时，总槽数超上限时放大单位重算。
        var unit = frames.map { $0.delay }.min() ?? 0.1
        if unit < 0.02 { unit = 0.02 }
        var slots = frames.map { max(1, Int(round($0.delay / unit))) }
        if slots.reduce(0, +) > maxAnimatedSlots {
            unit = max(totalDuration / TimeInterval(maxAnimatedSlots), 0.02)
            slots = frames.map { max(1, Int(round($0.delay / unit))) }
        }
        var images: [UIImage] = []
        for (j, frame) in frames.enumerated() {
            for _ in 0..<slots[j] { images.append(frame.image) }
        }
        guard !images.isEmpty else { return nil }
        guard let animated = UIImage.animatedImage(with: images, duration: max(totalDuration, 0.1)) else { return nil }
        return DecodedGIF(image: animated, loopCount: loopCount(of: source), duration: max(totalDuration, 0.1))
    }

    /// GIF 循环块读数：无循环块返回 nil（调用方按无限循环处理，沿用旧口径）。
    private static func loopCount(of source: CGImageSource) -> Int? {
        guard let props = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
              let gifProps = props[kCGImagePropertyGIFDictionary] as? [CFString: Any],
              let loop = gifProps[kCGImagePropertyGIFLoopCount] as? NSNumber else { return nil }
        return loop.intValue
    }

    private static func delayForFrame(source: CGImageSource, index: Int) -> TimeInterval {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let gifProps = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] else { return 0.1 }
        let delay = (gifProps[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gifProps[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        return delay < 0.02 ? 0.1 : delay
    }

    /// GIF 帧版式（逐帧缩放合成用）：每帧在逻辑屏里的矩形 + 该帧播完后的
    /// disposal（0 未指定／1 保留／2 清掉本帧矩形／3 恢复到本帧绘制前）。
    /// 与 info() 同款块结构走法（图形控制扩展的 packed 在 0x21 0xF9 后
    /// 第 3 字节，disposal 占 bit 2-4）；结构非法返回 nil。
    private static func gifFrameLayouts(_ data: Data) -> [(left: Int, top: Int, w: Int, h: Int, disposal: Int)]? {
        guard isGIFData(data), data.count >= 13 else { return nil }
        let packed = data[10]
        var off = 13
        if packed & 0x80 != 0 { off += 3 * (1 << ((Int(packed) & 0x07) + 1)) }
        var frames: [(left: Int, top: Int, w: Int, h: Int, disposal: Int)] = []
        var disposal = 0
        while off < data.count {
            let b = data[off]
            if b == 0x3B { break }
            if b == 0x2C {
                guard off + 10 <= data.count else { return nil }
                let left = Int(data[off + 1]) | (Int(data[off + 2]) << 8)
                let top = Int(data[off + 3]) | (Int(data[off + 4]) << 8)
                let w = Int(data[off + 5]) | (Int(data[off + 6]) << 8)
                let h = Int(data[off + 7]) | (Int(data[off + 8]) << 8)
                frames.append((left, top, w, h, disposal))
                disposal = 0
                let ipacked = data[off + 9]
                off += 10
                if ipacked & 0x80 != 0 { off += 3 * (1 << ((Int(ipacked) & 0x07) + 1)) }
                off += 1
                while off < data.count {
                    let n = Int(data[off])
                    off += 1 + n
                    if n == 0 { break }
                }
            } else if b == 0x21 {
                guard off + 7 < data.count else { return nil }
                if data[off + 1] == 0xF9 {
                    disposal = (Int(data[off + 3]) >> 2) & 0x07
                }
                off += 2
                while off < data.count {
                    let n = Int(data[off])
                    off += 1 + n
                    if n == 0 { break }
                }
            } else {
                return nil
            }
        }
        return frames.nilIfEmpty
    }

    /// 把 GIF 逐帧缩放到表情尺寸（最长边 emojiMaxSide），保住动画：
    /// 每帧按逻辑屏尺寸缩放合成到位移帧与 disposal 都正确的位置，
    /// 延时与循环次数原样保留。已够小（最长边 ≤240）时原样返回；
    /// 结构异常或写出失败返回 nil（调用方回落原数据上传，不静默丢帧、
    /// 不改成只传首帧静态图）。位移帧与 disposal 全按规范处理，
    /// 不是只缩每帧原图——位移帧直接缩放会错位。
    static func resizedEmojiGIFData(_ data: Data) -> (data: Data, w: Int, h: Int)? {
        guard let info = info(data), info.w > 0, info.h > 0, info.frames > 0,
              let layouts = gifFrameLayouts(data),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let sourceCount = CGImageSourceGetCount(source)
        guard sourceCount > 0, layouts.count == sourceCount else { return nil }
        let longest = max(info.w, info.h)
        guard CGFloat(longest) > emojiMaxSide else { return (data, info.w, info.h) }
        let scale = emojiMaxSide / CGFloat(longest)
        let targetW = max(1, Int(round(CGFloat(info.w) * scale)))
        let targetH = max(1, Int(round(CGFloat(info.h) * scale)))
        guard let canvas = CGContext(data: nil, width: targetW, height: targetH, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // 翻成左上原点，与 GIF 描述符坐标一致（帧矩形直接按左上算）。
        canvas.translateBy(x: 0, y: CGFloat(targetH))
        canvas.scaleBy(x: 1, y: -1)
        let fullRect = CGRect(x: 0, y: 0, width: targetW, height: targetH)
        // 循环次数：顶层 GIF 字典的 LoopCount，缺省为 0（无限循环，GIF 默认）。
        var loopCount = 0
        if let topProps = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
           let gifProps = topProps[kCGImagePropertyGIFDictionary] as? [CFString: Any],
           let loop = gifProps[kCGImagePropertyGIFLoopCount] as? Int {
            loopCount = loop
        }
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.gif.identifier as CFString, sourceCount, nil) else { return nil }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: loopCount]] as CFDictionary)
        var restoreSnapshot: CGImage?
        for i in 0..<sourceCount {
            let layout = layouts[i]
            // 上一帧的 disposal 在本帧绘制前生效：2=清掉上一帧矩形，
            // 3=恢复到上一帧绘制前的画面（disposal 1/0=保留画布不动）。
            if i > 0 {
                let prev = layouts[i - 1]
                if prev.disposal == 2 {
                    let prevRect = CGRect(x: CGFloat(prev.left) * scale, y: CGFloat(prev.top) * scale, width: CGFloat(prev.w) * scale, height: CGFloat(prev.h) * scale)
                    canvas.clear(prevRect)
                } else if prev.disposal == 3, let snap = restoreSnapshot {
                    canvas.clear(fullRect)
                    canvas.draw(snap, in: fullRect)
                }
            }
            // disposal 3 的帧：画之前先存快照，播完后靠它恢复。
            if layout.disposal == 3 {
                restoreSnapshot = canvas.makeImage()
            }
            guard let raw = CGImageSourceCreateImageAtIndex(source, i, nil) else { return nil }
            let rect = CGRect(x: CGFloat(layout.left) * scale, y: CGFloat(layout.top) * scale, width: CGFloat(layout.w) * scale, height: CGFloat(layout.h) * scale)
            canvas.draw(raw, in: rect)
            guard let snap = canvas.makeImage() else { return nil }
            let delay = delayForFrame(source: source, index: i)
            let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary
            CGImageDestinationAddImage(dest, snap, frameProps)
        }
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (outData as Data, targetW, targetH)
    }

    /// 自定义心情图片后缀（GIF 与常规图；与服务端 imageKey 允许的扩展一致，
    /// 见 ~/workspace/beary-gif-upload-server.diff）。
    static let imageExtensions = ["gif", "jpg", "jpeg", "png", "webp"]

    /// 本地表情 key：字节的 SHA-256 哈希本身（64 位小写十六进制）。
    /// rand 段即完整哈希——落在现行 [gif:[a-z0-9]+] 正则内，记号
    /// 格式不变；日记 images 里放哈希，解析找回哈希后经哈希伪 URL
    /// 由图片加载器拦截只读本机。旧服务端 key 仍按旧路解析。
    static func isLocalEmojiKey(_ key: String) -> Bool {
        key.count == 64 && key.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// key 是不是自定义心情图片 key（本地哈希，或旧服务端 key 的
    /// 后缀；是不是“内联进正文”另见 isInlineImageKey——普通照片
    /// 也是同款 key，只看后缀分不出来）。
    static func isImageKey(_ key: String) -> Bool {
        if isLocalEmojiKey(key) { return true }
        let lower = key.lowercased()
        return imageExtensions.contains { lower.hasSuffix(".\($0)") }
    }

    /// 完整 key → rand 部分（`123/1794482000000_ab12cd34.gif` → `ab12cd34`；
    /// 常规图同款，`..._ab12cd34.jpg` → `ab12cd34`；本地哈希 key
    /// 的 rand 就是哈希本身）。
    static func randKey(from fullKey: String) -> String? {
        if isLocalEmojiKey(fullKey) { return fullKey }
        let last = fullKey.split(separator: "/").last.map(String.init) ?? fullKey
        guard let underscore = last.lastIndex(of: "_") else { return nil }
        let rand = String(last[last.index(after: underscore)...])
        guard let dot = rand.lastIndex(of: ".") else { return nil }
        let ext = String(rand[rand.index(after: dot)...]).lowercased()
        guard imageExtensions.contains(ext) else { return nil }
        let bare = String(rand[..<dot])
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
        guard !bare.isEmpty, bare.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return bare
    }

    /// key 是不是内联进正文/标题的自定义心情图（只进 inlineGifKeys、不进图片条/
    /// 图条；其余 key 仍按普通照片走）。GIF 沿旧口径一律算内联（老数据里删掉
    /// 记号的孤儿 GIF 仍不进图条，与改前一致）；常规图只认标题或正文里的 [gif:]
    /// 记号引用——普通照片也是同款 key，不看记号分不出来。
    static func isInlineImageKey(_ key: String, content: String, title: String = "") -> Bool {
        if key.lowercased().hasSuffix(".gif") { return true }
        // 本地哈希：普通照片也是哈希 key，只认记号引用（与常规图同口径）。
        if isLocalEmojiKey(key) {
            return (title + "\n" + content).contains("[gif:\(key)]")
        }
        guard let rand = randKey(from: key) else { return false }
        return (title + "\n" + content).contains("[gif:\(rand)]")
    }

    /// rand → 完整 key（在 entry.images 里按 rand 后缀找回）。
    static func fullKey(for randKey: String, in keys: [String]) -> String? {
        return keys.first { BearyGIF.randKey(from: $0) == randKey }
    }
}

// MARK: - 全 App 共享 GIF 解帧缓存

/// 同一份 GIF 字节全 App 只解一次：之前每个 BearyInlineGIFOverlay 各自
/// 调 decodedImage/firstFrameImage、各自存三份字典，同一张 GIF 在 10 张
/// 卡片里就解 10 次、存 10 份像素（最坏 40 帧×200×200×4 ≈ 6.1MB 一份）。
/// 本缓存只换“解码”一层：各 overlay 仍各自持有解出的 UIImage 引用
/// （仅保留当前排版的条目），有限循环停末帧、流量
/// 节省点播、减动效三套逻辑原样保留。
///
/// 缓存 key = 账号桶 | 本地逐出代次 | 数据 SHA-256 | 减动效标志：
/// - 账号桶：BearyImageLoader.shared.currentAccountId（与 loader 同款桶，
///   未登录走 guest 桶），切账号即换桶、不串图；
/// - 逐出代次：本地代次，账号变化（.bearyUserDidChange，覆盖 loader 的
///   setAccount 与退出/401 走的 purgeAccount）与内存警告时推进并清库；
///   与 loader 的 generation 同款口径，但 loader 的代次是私有的、
///   逐出（evictEntryImages/evictURLs/purgeAccount）又不发通知，本文件
///   内读不到——逐出事件本身只由 10 分钟 TTL 兜底（见 entryTTL），
///   不在此冒充已对齐；要把逐出做到零窗口，须在 BearyImageLoader 上加
///   一个公开的代次读口或逐出通知，那是第二个文件的改动，本支不动；
/// - 数据 SHA-256：解码是字节的纯函数，按内容寻址——同一张图换 key 也
///   命中，不同字节绝不误命中；首帧同样按内容存；
/// - 减动效标志：减动效下只回首帧，key 不区分会拿到错的帧。
///
/// 在途合并：查缓存与解码都在同一条串行队列上走，并发请求自然排队、
/// 后到的直接命中缓存，不另起在途表（BearyEmotePlayer 的 inFlightParses
/// 同款思路，串行队列即合并机制）。
/// 首帧进缓存前已压到 200px（firstFrameImageCapped）；减动效下 decoded
/// 的 image 也换成压过的首帧，不存全分辨率图。
/// 条目只放内存（NSCache，像素预算 32MB），不落盘；解失败（坏数据）
/// 不缓存，调用方按原口径重试。
final class BearySharedGIFDecodeCache: NSObject {

    static let shared = BearySharedGIFDecodeCache()

    /// 条目在内存里最长存活 10 分钟：同屏多卡片的共享发生在秒级，10 分钟
    /// 已覆盖来回滚动的复用；同时把 loader 逐出后残留窗口收进 10 分钟，
    /// 远小于 loader 自身接受的 24 小时 TTL（BearyNativeCommon
    /// evictEntryImages 注释：他人设备旧缓存受 24 小时 TTL 约束）。
    private static let entryTTL: TimeInterval = 600
    /// 解码像素预算 32MB（最坏一份约 6.1MB，约 5 张满帧 GIF；NSCache
    /// 超预算自动逐出，正在播的视图自持引用、不受影响）。
    private static let totalCostLimit = 32 * 1024 * 1024
    private static let countLimit = 64

    /// 解帧条目：decoded 为 nil 时是非 GIF 静态图（只有首帧）。
    final class Entry: NSObject {
        let decoded: BearyGIF.DecodedGIF?
        let firstFrame: UIImage?
        let storedAt: Date
        init(decoded: BearyGIF.DecodedGIF?, firstFrame: UIImage?, storedAt: Date) {
            self.decoded = decoded
            self.firstFrame = firstFrame
            self.storedAt = storedAt
            super.init()
        }
    }

    /// 串行解码队列（userInitiated）：查缓存与解码串行走，不占主线程。
    private let decodeQueue = DispatchQueue(label: "com.beary.gif-shared-decode", qos: .userInitiated)
    private let cache = NSCache<NSString, Entry>()
    private let generationLock = NSLock()
    private var generation: UInt64 = 0

    private override init() {
        super.init()
        cache.totalCostLimit = Self.totalCostLimit
        cache.countLimit = Self.countLimit
        NotificationCenter.default.addObserver(self, selector: #selector(accountDidChange), name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(memoryWarning), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    @objc private func accountDidChange() { invalidate() }

    @objc private func memoryWarning() { invalidate() }

    private func invalidate() {
        generationLock.lock()
        generation += 1
        generationLock.unlock()
        cache.removeAllObjects()
    }

    private func currentGeneration() -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generation
    }

    private static func cacheKey(bucket: Int?, generation: UInt64, sha256: String, reduceMotion: Bool) -> String {
        let bucketName = bucket.map(String.init) ?? "local"
        return "\(bucketName)|\(generation)|\(sha256)|\(reduceMotion ? "rm1" : "rm0")"
    }

    /// 解帧结果的像素成本（按像素 ×4 字节计；动画槽里重复引用的同一帧
    /// 只计一次，不复制像素）。
    private static func cost(of entry: Entry) -> Int {
        var seen = Set<ObjectIdentifier>()
        var pixels = 0
        func add(_ image: UIImage?) {
            guard let image = image, let cg = image.cgImage else { return }
            guard seen.insert(ObjectIdentifier(image)).inserted else { return }
            pixels += cg.width * cg.height
        }
        if let decoded = entry.decoded {
            for frame in decoded.image.images ?? [] { add(frame) }
            add(decoded.image)
        }
        add(entry.firstFrame)
        return pixels * 4
    }

    /// 取一份数据的解帧结果：命中直接回，未命中在串行队列上解一次再回。
    /// completion 在解码队列（非主线程）上回调，调用方自行切主线程贴图。
    func decoded(data: Data, bucket: Int?, isCurrent: @escaping () -> Bool, completion: @escaping (Entry?) -> Void) {
        decodeQueue.async { [weak self] in
            guard let self = self, isCurrent() else { return }
            // 减动效标志在解码时刻读：与解出的内容同一时刻，不会出
            // “key 是旧标志、内容是新标志”的错配。
            let reduceMotion = UIAccessibility.isReduceMotionEnabled
            let generation = self.currentGeneration()
            let key = Self.cacheKey(bucket: bucket, generation: generation, sha256: BearyGIF.sha256Hex(data), reduceMotion: reduceMotion) as NSString
            if let entry = self.cache.object(forKey: key),
               Date().timeIntervalSince(entry.storedAt) < Self.entryTTL {
                completion(entry)
                return
            }
            let firstFrame = BearyGIF.firstFrameImageCapped(data)
            var decoded = BearyGIF.decodedImage(data)
            if reduceMotion, let decodedValue = decoded, let first = firstFrame {
                decoded = BearyGIF.DecodedGIF(image: first, loopCount: decodedValue.loopCount, duration: decodedValue.duration)
            }
            guard firstFrame != nil || decoded != nil else {
                completion(nil)
                return
            }
            let entry = Entry(decoded: decoded, firstFrame: firstFrame, storedAt: Date())
            guard isCurrent() else { return }
            if generation == self.currentGeneration() {
                self.cache.setObject(entry, forKey: key, cost: Self.cost(of: entry))
            }
            completion(entry)
        }
    }
}

// MARK: - UILabel 上的 GIF 覆盖层（卡片 / 详情 / 时间线）

/// UILabel 不能直接播附件动画：附件本身只画占位（surface2 圆角矩形），
/// 本管理器按 NSLayoutManager 算出每个 GIF 附件的矩形，在 label 上贴
/// UIImageView 播 animated UIImage。只对实际排版出的字形贴图（折叠后
/// 6 行外的、标题截断掉的都不贴）；宽变时刷新；复用时清理。
/// 可见性：setVisible(false) 时换首帧静态图（滚动出屏、切 tab、复用前），
/// setVisible(true) 时换回动画；减动效下 animatedImage 本身即首帧。
/// 减动效监听（第 25 轮 7）：init 即注册减动效变化通知，开关打开后已显示
/// 的 GIF 立即切静帧、关闭后恢复动画；只改 GIF 路径，不动 Lottie。
/// 失败重试（第 25 轮 68）：加载失败的 key 标记失败；下次 update
/// （即使布局签名不变）、回前台（网络常在此时恢复）与 retryFailedGIFs()
/// 都会重载；失败时不写缓存，加载器下次仍会重新请求网络。

/// 静态附件图隐藏（2026-12-13 Li 报表情静态动态叠显）：内联表情附件本身
/// 画静态图（心情 PNG／GIF 首帧／占位），覆盖层再贴动态层；动态层透明
/// 像素与非方形留边会透出底下静态图，看着两份叠在一起。覆盖层接管的
/// 文本把附件 image 换透明图（bounds 不变、布局不动），只剩动态层一
/// 份；无覆盖层的纯文本面不走这里，静态图照常显示。
enum BearyInlineAttachmentHider {
    private static var transparentCache: [Int: UIImage] = [:]

    private static func transparentImage(side: CGFloat) -> UIImage? {
        let key = Int((side * 100).rounded())
        if let cached = transparentCache[key] { return cached }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: max(1, side), height: max(1, side)), format: format).image { _ in }
        transparentCache[key] = image
        return image
    }

    /// 文本里带指定记号属性的附件 image 全换透明；无可换（已透明／无
    /// 附件）返回 nil，调用方不重设文本。附件对象逐个复制，不改原文本
    /// 共享的附件实例。
    static func hidingStaticImages(in attributed: NSAttributedString, attribute: NSAttributedString.Key) -> NSAttributedString? {
        var replacements: [(NSRange, NSTextAttachment)] = []
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length), options: []) { attrs, range, _ in
            guard attrs[attribute] != nil,
                  let attachment = attrs[.attachment] as? NSTextAttachment,
                  let image = attachment.image else { return }
            let side = max(attachment.bounds.width, attachment.bounds.height)
            guard let transparent = transparentImage(side: side), image !== transparent else { return }
            let copy = NSTextAttachment()
            copy.image = transparent
            copy.bounds = attachment.bounds
            copy.accessibilityLabel = attachment.accessibilityLabel
            replacements.append((range, copy))
        }
        guard !replacements.isEmpty else { return nil }
        let result = NSMutableAttributedString(attributedString: attributed)
        for (range, attachment) in replacements {
            result.addAttribute(.attachment, value: attachment, range: range)
        }
        return result
    }

    /// UITextView 版：换附件图时保光标选区与 typingAttributes，只动
    /// 附件 image、不动字符，落库记号（属性）原样保留。
    static func hideStaticImages(in textView: UITextView, attribute: NSAttributedString.Key) {
        // 输入法组字中不换文本，防 markedText 被清；组字结束后的
        // 下一次 update 会补上。
        guard textView.markedTextRange == nil,
              let attributed = textView.attributedText,
              let hidden = hidingStaticImages(in: attributed, attribute: attribute) else { return }
        let selected = textView.selectedRange
        let typing = textView.typingAttributes
        textView.attributedText = hidden
        textView.selectedRange = selected
        textView.typingAttributes = typing
    }

    /// UILabel 版：显示副本换透明附件，原模型文本不受影响。
    static func hideStaticImages(in label: UILabel, attribute: NSAttributedString.Key) {
        guard let attributed = label.attributedText,
              let hidden = hidingStaticImages(in: attributed, attribute: attribute) else { return }
        label.attributedText = hidden
    }
}

final class BearyInlineGIFOverlay: NSObject {

    private weak var label: UILabel?
    /// 编辑器宿主（UITextView）：与 label 二选一；textView 的覆盖视图
    /// 不收触摸（点按／选区／滚动全落到 textView 本身），不挂长按／
    /// 点按手势、不设读屏入口（读屏走 textView 自身）。
    private weak var textView: UITextView?
    private var gifKeys: [String] = []
    private var views: [String: UIImageView] = [:]
    typealias Entry = BearySharedGIFDecodeCache.Entry
    typealias LoadResult = Result<Entry?, BearyImageLoadError>
    typealias Load = (URL, Int?, @escaping () -> Bool, @escaping (LoadResult) -> Void) -> () -> Void

    // Identity is the generation, including A → B → A and retries of the same URL.
    private final class Request {
        var cancel: (() -> Void)?
        deinit { cancel?() }
    }

    private final class Binding {
        let fullKey: String
        var entry: Entry?
        var request: Request?
        var failed = false
        var stop: DispatchWorkItem? {
            didSet { oldValue?.cancel() }
        }

        init(_ fullKey: String) { self.fullKey = fullKey }
        deinit { stop?.cancel() }
    }

    private var bindings: [String: Binding] = [:]
    private var authority: BearyImageLoader.ImageAuthority?
    private let center: NotificationCenter
    private let readAuthority: () -> BearyImageLoader.ImageAuthority?
    private let load: Load
    private var lastSignature: String = ""
    private var lastWidth: CGFloat = 0
    private var visible: Bool = true
    init(center: NotificationCenter = .default,
         readAuthority: @escaping () -> BearyImageLoader.ImageAuthority? = { BearyImageLoader.shared.imageAuthority },
         load: @escaping Load = BearyInlineGIFOverlay.fetch) {
        self.center = center
        self.readAuthority = readAuthority
        self.load = load
        super.init()
        for name in [BearyImageLoader.ImageAuthority.didChange, .bearyUserDidChange] {
            center.addObserver(self, selector: #selector(authChanged), name: name, object: nil)
        }
        for name in [BearyLocalClearDurableState.didBeginNotification, .bearyLocalDataDidClear] {
            center.addObserver(self, selector: #selector(clear), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(foregroundEntered), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    deinit {
        center.removeObserver(self)
    }

    /// 减动效变化：打开后所有已显示 GIF 立即切静帧并停掉有限循环的停播
    /// 任务；关闭后恢复动画（有限循环的重新从头计时）。
    @objc private func reduceMotionChanged() {
        refreshViewImages()
    }

    /// 回前台：网络常在此时恢复，重载之前失败的 GIF。
    @objc private func foregroundEntered() {
        retryFailedGIFs()
    }

    /// 按当前减动效/可见状态重刷全部覆盖视图的图；有限循环 GIF 在此
    /// （重）新计时，播完停在末帧。textView 宿主末尾再按可见区刷每张图的
    /// 播／停（滚出屏的仍切首帧）。
    private func refreshViewImages() {
        for (id, view) in views {
            let rand = id.components(separatedBy: "#").first ?? ""
            applyOverlayImage(to: view, rand: rand)
        }
        rearmLoopStops()
        if textView != nil { updateVisibility() }
    }

    /// 有限循环 GIF：播完（单次时长 × 次数）后停在末帧；无限循环/减动效/
    /// 不可见时不计时。旧任务先取消，避免复用后旧计时把新图切掉。
    private func rearmLoopStops() {
        for binding in bindings.values { binding.stop = nil }
        guard visible, !UIAccessibility.isReduceMotionEnabled else { return }
        for (rand, binding) in bindings {
            guard let info = binding.entry?.decoded,
                  let count = info.loopCount, count > 0, info.duration > 0 else { continue }
            let delay = info.duration * TimeInterval(count)
            let item = DispatchWorkItem { [weak self, weak binding] in
                guard let self = self, let binding = binding, self.bindings[rand] === binding,
                      self.visible, !UIAccessibility.isReduceMotionEnabled else { return }
                let last = binding.entry?.decoded?.image.images?.last ?? binding.entry?.firstFrame
                for (id, view) in self.views {
                    let r = id.components(separatedBy: "#").first ?? ""
                    guard r == rand else { continue }
                    view.image = last
                }
            }
            binding.stop = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    /// 绑 label + 本篇 images 里的 key；调后即按当前 attributedText 贴图。
    /// 宽变或文本重建后重复调（同一 label + 同一批 key 时不重置签名，
    /// update 内部按文本/宽度签名短路；换篇/换 key 时重置，强制重算矩形）。
    func attach(to label: UILabel, gifKeys: [String]) {
        // UILabel 默认不收触摸：覆盖层读屏入口须先开交互（label 本身无
        // 手势、不拦点按与滚动，卡片行选、详情滚动都不受影响）。
        label.isUserInteractionEnabled = true
        guard let snapshot = readAuthority() else {
            clear()
            return
        }
        if self.label !== label || authority?.sameLocalOwner(as: snapshot) != true { clear() }
        if self.label !== label || self.gifKeys != gifKeys {
            if authority == nil { authority = snapshot }
            self.label = label
            self.textView = nil
            self.gifKeys = gifKeys
            lastSignature = ""
            lastWidth = 0
        }
        update()
    }

    /// 绑 UITextView（编辑器正文／标题）+ 本篇 images 里的 key；调后即按
    /// 当前 attributedText 贴图。打字／删字／重建后重复调（同一 textView +
    /// 同一批 key 时不重置签名，update 内部按文本／宽度签名短路）。
    /// 与 label 版不同：不改 textView 的交互（它本身收触摸），覆盖视图
    /// 不收触摸、不挂手势，点按／选区／滚动全落到 textView 本身。
    func attach(to textView: UITextView, gifKeys: [String]) {
        guard let snapshot = readAuthority() else {
            clear()
            return
        }
        if self.textView !== textView || authority?.sameLocalOwner(as: snapshot) != true { clear() }
        if self.textView !== textView || self.gifKeys != gifKeys {
            if authority == nil { authority = snapshot }
            self.label = nil
            self.textView = textView
            self.gifKeys = gifKeys
            lastSignature = ""
            lastWidth = 0
        }
        update()
    }

    private var hasCurrentAuthority: Bool {
        authority != nil && authority == readAuthority()
    }

    @objc private func authChanged() {
        guard authority != nil, !hasCurrentAuthority else { return }
        update()
    }

    private func retireRequests() {
        for binding in bindings.values where binding.request != nil {
            binding.request = nil
            binding.failed = true
        }
    }

    @objc func clear() {
        label = nil
        textView = nil
        gifKeys = []
        authority = nil
        resetRendering()
    }

    // A zero-width host may receive update() without another attach after layout.
    private func resetRendering() {
        bindings.removeAll()
        for view in views.values { view.removeFromSuperview() }
        views.removeAll()
        lastSignature = ""
        lastWidth = 0
    }

    /// 当前该 GIF 该显示的图：减动效或不可见时首帧；其余情况播动画
    /// （未解出时先用首帧）。
    private func effectiveImage(for rand: String) -> UIImage? {
        if UIAccessibility.isReduceMotionEnabled || !visible {
            return bindings[rand]?.entry?.firstFrame
        }
        return bindings[rand]?.entry?.decoded?.image ?? bindings[rand]?.entry?.firstFrame
    }

    /// 覆盖视图贴图：有图透底显示动态层；没图（未加载/失败）露
    /// surface2 圆角占位，与旧附件占位同观感，不留空白格。
    private func applyOverlayImage(to view: UIImageView, rand: String) {
        view.image = effectiveImage(for: rand)
        if view.image == nil {
            view.backgroundColor = BearyColors.surface2
            view.layer.cornerRadius = view.frame.width * 0.2
        } else {
            view.backgroundColor = .clear
            view.layer.cornerRadius = 0
        }
    }

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        if !visible { retireRequests() }
        if authority != nil && !hasCurrentAuthority { update() }
        refreshViewImages()
        if visible { retryFailedGIFs() }
    }

    /// 手动重试之前加载失败的 GIF（调用方可挂到失败态入口；无失败 key 时空转）。
    func retryFailedGIFs() {
        guard visible else { return }
        for (rand, binding) in bindings where binding.failed { loadGIF(randKey: rand) }
    }

    /// 宽或文本变化时重算矩形（label 布局落位后调；无 GIF 附件时直接返回）。
    /// textView 宿主走 updateTextView（矩形用 textView 自身 layoutManager 算）。
    func update() {
        guard let previous = authority, let current = readAuthority(),
              previous.sameLocalOwner(as: current) else {
            clear()
            return
        }
        // Cloud expiry retires outstanding deliveries, not the local document.
        // Reconcile any changed attachments before resubscribing.
        let rotated = previous.epoch != current.epoch
        if rotated {
            retireRequests()
            authority = current
        }
        defer { if rotated { retryFailedGIFs() } }
        if let textView = textView {
            updateTextView(textView)
            return
        }
        if let label = label {
            BearyInlineAttachmentHider.hideStaticImages(in: label, attribute: BearyText.inlineGifKeyAttribute)
        }
        guard let label = label, let attributed = label.attributedText, attributed.length > 0,
              label.bounds.width > 0 else {
            resetRendering()
            return
        }
        let signature = layoutSignature(label: label, attributed: attributed)
        if signature == lastSignature {
            // 签名不变时不再重算矩形，但之前失败的 GIF 要重载（第 25 轮 68）：
            // 网络恢复后同一页不靠布局变化也能重新拿到图。
            retryFailedGIFs()
            return
        }
        lastSignature = signature
        lastWidth = label.bounds.width
        let rects = attachmentRects(label: label, attributed: attributed)
        reconcile(Set(rects.map { $0.rand }))
        var seen: Set<String> = []
        for (offset, item) in rects.enumerated() {
            let (id, rand, rect) = item
            seen.insert(id)
            if let view = views[id] {
                if view.frame != rect { view.frame = rect }
                applyGIFAccessibility(to: view, rand: rand, index: offset + 1)
                continue
            }
            let view = UIImageView()
            view.contentMode = .scaleAspectFit
            view.clipsToBounds = true
            view.isUserInteractionEnabled = true
            view.frame = rect
            applyOverlayImage(to: view, rand: rand)
            applyGIFAccessibility(to: view, rand: rand, index: offset + 1)
            label.addSubview(view)
            views[id] = view
            loadGIF(randKey: rand)
        }
        for (id, view) in views where seen.contains(id) == false {
            view.removeFromSuperview()
            views.removeValue(forKey: id)
        }
    }

    /// UITextView 宿主版 update：矩形用 textView 自身 layoutManager 算
    /// （内容坐标，覆盖视图是 textView 的子视图、随内容一起滚，滚动时
    /// 不用重算位置）；打字只动附件位置时签名变化即重算；签名不变时
    /// 只重试失败的 GIF。末尾按可见区刷每张图的播／停。
    private func updateTextView(_ textView: UITextView) {
        // 编辑器无 GIF 时不必逐键哈希全文或计算布局签名。粘贴、回填时
        // 记号可能先于 key 到达，仍以当前富文本为准。
        if gifKeys.isEmpty, let text = textView.attributedText, text.length > 0 {
            var hasGIF = false
            text.enumerateAttribute(BearyText.inlineGifKeyAttribute, in: NSRange(location: 0, length: text.length)) { value, _, stop in
                if value != nil { hasGIF = true; stop.pointee = true }
            }
            if !hasGIF {
                resetRendering()
                return
            }
        }
        BearyInlineAttachmentHider.hideStaticImages(in: textView, attribute: BearyText.inlineGifKeyAttribute)
        guard let attributed = textView.attributedText, attributed.length > 0,
              textView.bounds.width > 0 else {
            resetRendering()
            return
        }
        let signature = layoutSignature(textView: textView, attributed: attributed)
        if signature == lastSignature {
            // 签名不变时不再重算矩形，但之前失败的 GIF 要重载（第 25 轮 68
            // 同款）；可见性仍要刷（滚动可能刚把某张 GIF 带进／带出屏）。
            retryFailedGIFs()
            updateVisibility()
            return
        }
        lastSignature = signature
        lastWidth = textView.bounds.width
        let rects = attachmentRects(textView: textView, attributed: attributed)
        reconcile(Set(rects.map { $0.rand }))
        var seen: Set<String> = []
        for item in rects {
            let (id, rand, rect) = item
            seen.insert(id)
            if let view = views[id] {
                if view.frame != rect { view.frame = rect }
                continue
            }
            let view = UIImageView()
            view.contentMode = .scaleAspectFit
            view.clipsToBounds = true
            // 编辑器里覆盖视图不收触摸：点按落点、选区、滚动全走 textView；
            // 不挂长按／点按手势，不设读屏入口（读屏走 textView 自身）。
            view.isUserInteractionEnabled = false
            view.frame = rect
            applyOverlayImage(to: view, rand: rand)
            textView.addSubview(view)
            views[id] = view
            loadGIF(randKey: rand)
        }
        for (id, view) in views where seen.contains(id) == false {
            view.removeFromSuperview()
            views.removeValue(forKey: id)
        }
        updateVisibility()
    }

    /// UITextView 宿主版逐张可见性：每张覆盖视图按自身矩形是否落在当前
    /// 可见区（含 80pt 预留边）切动画／首帧；滚动时调用方调这里即可，
    /// 矩形是内容坐标、不用重算。label 宿主不用（整 label 一起显隐）。
    /// 同图重复赋值会让 UIImageView 从头播，滚动每 tick 都赋值即反复
    /// 重播、看着像卡住，故只在目标图变了时才赋值（sameImage 判同一实例）。
    func updateVisibility() {
        guard let textView = textView else { return }
        let visibleRect = CGRect(origin: textView.contentOffset, size: textView.bounds.size).insetBy(dx: 0, dy: -80)
        for (id, view) in views {
            let rand = id.components(separatedBy: "#").first ?? ""
            let onScreen = visibleRect.intersects(view.frame)
            let want: UIImage? = onScreen ? effectiveImage(for: rand) : bindings[rand]?.entry?.firstFrame
            if !sameImage(view.image, want) { view.image = want }
        }
    }

    private func sameImage(_ a: UIImage?, _ b: UIImage?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let x?, let y?): return x === y
        default: return false
        }
    }

    /// 布局缓存签名（第 25 轮 67）：除旧口径的文本 hash、行数、宽度外，
    /// 再含 label 字体、全文段落行高参数与各 GIF 附件尺寸；任一变化都
    /// 作废缓存、重算矩形。
    private func layoutSignature(label: UILabel, attributed: NSAttributedString) -> String {
        var parts: [String] = []
        parts.append("\(attributed.string.hashValue)")
        parts.append("\(label.numberOfLines)")
        parts.append("\(label.bounds.width)")
        parts.append("\(label.font.fontName)-\(label.font.pointSize)")
        var paraParts: [String] = []
        attributed.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: attributed.length), options: []) { value, _, _ in
            guard let style = value as? NSParagraphStyle else { return }
            let p = "\(style.lineSpacing)/\(style.minimumLineHeight)/\(style.maximumLineHeight)/\(style.lineHeightMultiple)"
            if !paraParts.contains(p) { paraParts.append(p) }
        }
        parts.append(paraParts.joined(separator: ","))
        appendAttachmentSignature(attributed, to: &parts)
        return parts.joined(separator: "#")
    }

    /// UITextView 宿主版布局签名：文本 hash、视图宽、textView 字体、
    /// 全文段落行高参数与各 GIF 附件尺寸；任一变化都作废缓存、重算矩形。
    /// 附件尺寸本身随生效字号变（字号 ×1.875），故字号不用另进签名。
    private func layoutSignature(textView: UITextView, attributed: NSAttributedString) -> String {
        var parts: [String] = []
        parts.append("\(attributed.string.hashValue)")
        parts.append("\(textView.bounds.width)")
        if let font = textView.font { parts.append("\(font.fontName)-\(font.pointSize)") }
        var paraParts: [String] = []
        attributed.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: attributed.length), options: []) { value, _, _ in
            guard let style = value as? NSParagraphStyle else { return }
            let p = "\(style.lineSpacing)/\(style.minimumLineHeight)/\(style.maximumLineHeight)/\(style.lineHeightMultiple)"
            if !paraParts.contains(p) { paraParts.append(p) }
        }
        parts.append(paraParts.joined(separator: ","))
        appendAttachmentSignature(attributed, to: &parts)
        return parts.joined(separator: "#")
    }

    private func appendAttachmentSignature(_ attributed: NSAttributedString, to parts: inout [String]) {
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attrs, range, _ in
            if let attachment = attrs[.attachment] as? NSTextAttachment {
                parts.append("\(range.location):\(attachment.bounds.size.width)x\(attachment.bounds.size.height)")
            }
            if let rand = attrs[BearyText.inlineGifKeyAttribute] as? String {
                parts.append("\(range.location):\(range.length):\(rand)")
            }
        }
    }

    /// 正文 GIF 附件的读屏入口——按正文顺序编号区分。
    private func applyGIFAccessibility(to view: UIImageView, rand: String, index: Int) {
        view.isAccessibilityElement = true
        view.accessibilityLabel = String(format: NSLocalizedString("emote_picker.gif_indexed_accessibility", comment: ""), index)
        view.accessibilityTraits = [.image]
    }

    /// 用 NSLayoutManager 按 label 实际排版算 GIF 附件矩形（label 坐标系）；
    /// id = rand + 字符位置（同一 GIF 出现两次各贴一张）。
    private func attachmentRects(label: UILabel, attributed: NSAttributedString) -> [(id: String, rand: String, rect: CGRect)] {
        let storage = NSTextStorage(attributedString: attributed)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: label.bounds.width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = label.numberOfLines
        container.lineBreakMode = label.lineBreakMode
        layout.addTextContainer(container)
        let textRect = label.textRect(forBounds: label.bounds, limitedToNumberOfLines: label.numberOfLines)
        var out: [(String, String, CGRect)] = []
        attributed.enumerateAttribute(BearyText.inlineGifKeyAttribute, in: NSRange(location: 0, length: attributed.length), options: []) { value, range, _ in
            guard let rand = value as? String, !rand.isEmpty else { return }
            let glyphRange = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.location != NSNotFound, glyphRange.length > 0 else { return }
            var rect = layout.boundingRect(forGlyphRange: glyphRange, in: container)
            rect = rect.offsetBy(dx: textRect.origin.x, dy: textRect.origin.y)
            guard rect.width > 0, rect.height > 0, textRect.intersects(rect) else { return }
            out.append(("\(rand)#\(range.location)", rand, rect))
        }
        return out
    }

    /// 用 textView 自身 layoutManager 算 GIF 附件矩形（textView 坐标系
    /// = 容器坐标 + textContainerInset）；id = rand + 字符位置。
    /// glyphRange／boundingRect 会按需排版该段，不另建 NSTextStorage、
    /// 不全量 ensureLayout。只认 [gif:] 附件（inlineGifKeyAttribute），
    /// [mood:] 熊脸是静态 PNG、不贴覆盖层。
    private func attachmentRects(textView: UITextView, attributed: NSAttributedString) -> [(id: String, rand: String, rect: CGRect)] {
        let layout = textView.layoutManager
        let container = textView.textContainer
        let inset = textView.textContainerInset
        var out: [(String, String, CGRect)] = []
        attributed.enumerateAttribute(BearyText.inlineGifKeyAttribute, in: NSRange(location: 0, length: attributed.length), options: []) { value, range, _ in
            guard let rand = value as? String, !rand.isEmpty else { return }
            let glyphRange = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.location != NSNotFound, glyphRange.length > 0 else { return }
            var rect = layout.boundingRect(forGlyphRange: glyphRange, in: container)
            rect = rect.offsetBy(dx: inset.left, dy: inset.top)
            guard rect.width > 0, rect.height > 0 else { return }
            out.append(("\(rand)#\(range.location)", rand, rect))
        }
        return out
    }

    private func reconcile(_ rendered: Set<String>) {
        var current: [String: Binding] = [:]
        // Match fullKey(for:in:) first-wins semantics in one pass over the entry.
        for key in gifKeys {
            if current.count == rendered.count { break }
            guard let rand = BearyGIF.randKey(from: key), rendered.contains(rand),
                  current[rand] == nil else { continue }
            if let existing = bindings[rand], existing.fullKey == key {
                current[rand] = existing
            } else {
                current[rand] = Binding(key)
            }
        }
        // A different full key can occupy the exact same rand and character position.
        for (id, view) in views {
            let rand = id.components(separatedBy: "#").first ?? ""
            if current[rand] !== bindings[rand] {
                view.removeFromSuperview()
                views.removeValue(forKey: id)
            }
        }
        bindings = current
    }

    private static func fetch(url: URL, bucket: Int?, isCurrent: @escaping () -> Bool,
                              completion: @escaping (LoadResult) -> Void) -> () -> Void {
        BearyImageLoader.shared.subscribeImageData(url: url, bucket: bucket) { result in
            guard isCurrent() else { return }
            switch result {
            case .failure(let error):
                DispatchQueue.main.async { completion(.failure(error)) }
            case .success(let data):
                BearySharedGIFDecodeCache.shared.decoded(data: data, bucket: bucket, isCurrent: isCurrent) { entry in
                    DispatchQueue.main.async { completion(.success(entry)) }
                }
            }
        }
    }

    private func loadGIF(randKey: String) {
        guard let binding = bindings[randKey], binding.request == nil, binding.entry == nil,
              let authority = authority, authority == readAuthority(),
              let url = BearyImageURLs.imageURL(key: binding.fullKey, thumb: false) else { return }
        guard visible else {
            binding.failed = true
            return
        }
        let request = Request()
        binding.request = request
        let snapshot = readAuthority
        request.cancel = load(url, authority.bucket, { [weak request] in
            request != nil && authority == snapshot()
        }) { [weak self, weak binding, weak request] result in
            guard let self = self, let binding = binding, let request = request,
                  self.bindings[randKey] === binding, binding.request === request,
                  self.visible, self.authority == authority, self.hasCurrentAuthority else { return }
            request.cancel = nil
            binding.request = nil
            guard case .success(let entry) = result else {
                binding.failed = true
                return
            }
            binding.failed = false
            guard let entry = entry else { return }
            binding.entry = entry
            for (id, view) in self.views where id.hasPrefix(randKey + "#") {
                self.applyOverlayImage(to: view, rand: randKey)
            }
            self.rearmLoopStops()
            if self.textView != nil { self.updateVisibility() }
        }
    }
}
