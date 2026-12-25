import Foundation
import ImageIO
import UIKit

/// 冷启动同步门闩与首屏图解码。只依赖 Foundation／UIKit，编进 App 与 BearyCoreTests。

enum BearyColdStartSyncGate {
    /// 延后的启动同步只有在首屏已显示、且账号与 authEpoch 都还是排队时的那一份，才允许执行。
    static func shouldRun(firstScreenShown: Bool, pendingUserId: Int, pendingEpoch: Int,
                          currentUserId: Int?, currentEpoch: Int) -> Bool {
        firstScreenShown && currentUserId == pendingUserId && currentEpoch == pendingEpoch
    }
}

/// 首屏启动静帧预解码。最多保留深浅两张，内存警告或新一轮启动时丢掉旧图。
enum BearyFirstScreenImagePredecode {
    static let maxCachedImages = 2
    private static let queue = DispatchQueue(label: "beary.coldstart.predecode", qos: .userInitiated)
    private static let lock = NSLock()
    private static var generation = 0
    private static var images: [String: UIImage] = [:]
    private static var memoryObserver: NSObjectProtocol?

    static func start() {
        lock.lock()
        generation += 1
        let token = generation
        images.removeAll(keepingCapacity: true)
        lock.unlock()
        observeMemoryWarningIfNeeded()
        queue.async {
            var decoded: [String: UIImage] = [:]
            for dark in [false, true] {
                let name = dark ? "keep_v3_hold_dark" : "keep_v3_hold_light"
                guard let path = Bundle.main.path(forResource: name, ofType: "png"),
                      let image = decode(path: path) else { continue }
                decoded[name] = image
            }
            lock.lock()
            if token == generation {
                images = decoded
                trimLocked()
            }
            lock.unlock()
        }
    }

    static func cachedHoldImage(dark: Bool) -> UIImage? {
        let name = dark ? "keep_v3_hold_dark" : "keep_v3_hold_light"
        lock.lock()
        let image = images[name]
        lock.unlock()
        return image
    }

    /// 立即解码，像素与 `UIImage(contentsOfFile:)` 首次绘制时解出的图一致。
    static func decode(path: String) -> UIImage? {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(
                source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    private static func observeMemoryWarningIfNeeded() {
        lock.lock()
        let already = memoryObserver != nil
        lock.unlock()
        guard !already else { return }
        let observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: nil) { _ in
            lock.lock()
            generation += 1
            images.removeAll()
            lock.unlock()
        }
        lock.lock()
        memoryObserver = observer
        lock.unlock()
    }

    private static func trimLocked() {
        if images.count > maxCachedImages {
            let extra = Array(images.keys.sorted().dropFirst(maxCachedImages))
            for key in extra { images.removeValue(forKey: key) }
        }
    }
}
