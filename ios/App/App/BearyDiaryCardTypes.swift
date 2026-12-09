import UIKit

// O-2 拆分：卡片模式／图标缓存／无障碍标签／图片条类型（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

enum BearyDiaryCardMode {
    case feed
    case profile
}

// MARK: - E1-5：本文件内图标重绘缓存（原首页文件内私有，现共享给两页 cell 与引用卡）

/// BearyIconImages 每次调用都重绘一次 PNG；卡片内的调用全部经此缓存，
/// key = 名字 + 尺寸（template 图与 tint 无关，深浅模式共用同一缓存图）。
enum BearyFeedIconCache {
    // 审计-性能：图标重绘缓存补条数上限（名字 × 尺寸组合本就有限，
    // countLimit 只作后备，不作日常淘汰依据；NSCache 内存压力下仍自动逐出）。
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 300
        return cache
    }()
    static func image(named name: String, pointSize: CGFloat) -> UIImage? {
        let key = "\(name)#\(pointSize)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let made = BearyIconImages.image(named: name, pointSize: pointSize) else { return nil }
        cache.setObject(made, forKey: key)
        return made
    }
}

// MARK: - 操作行无障碍标签（详情页与卡片共用）

/// 操作行读屏标签：点赞只读状态（“点赞”/“已点赞”，不读计数，
/// 2026-12-06 本地优先收窄：点赞计数全删）。
/// 文案走 action_a11y.* 语义 key。口径只定这一处，详情页与卡片共用。
enum BearyActionAccessibility {
    static func labels(liked: Bool) -> String {
        let like = NSLocalizedString(liked ? "action_a11y.liked" : "action_a11y.like", comment: "")
        return like
    }
}
