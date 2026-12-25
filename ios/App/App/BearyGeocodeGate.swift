import Foundation

/// 坐标反解外发闸（专家 C 组 L15-01，2026-12-25）：纯判定、无状态，
/// 由 BearyLocationDisplayNames 收口调用，测试 target 直接编本文件。
/// 口径：成功缓存命中不外发（调用方先查，不进本闸）；只有新发请求
/// 才过闸——自动反解须自动定位开关开且负缓存未命中；用户主动点开
/// 详情的单次解析不受开关与负缓存拦（一次一发，成功即清负缓存）。
enum BearyGeocodeGate {
    /// 失败／无结果负缓存有效期：约 7 天。期内自动渲染不重复外发
    /// 同一精确坐标；到期后下一次自动渲染可再试。
    static let negativeCacheTTL: TimeInterval = 7 * 24 * 3600

    static func isNegativeCacheFresh(failedAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard let failedAt else { return false }
        let age = now - failedAt
        return age >= 0 && age < negativeCacheTTL
    }

    /// 是否可新发一次反解请求。userInitiated 只认用户点开详情这类
    /// 单次动作；卡片滚动、地图批量补齐都是自动面，传 false。
    static func shouldRequest(autoLocationEnabled: Bool, userInitiated: Bool,
                              negativeFailedAt: TimeInterval?, now: TimeInterval) -> Bool {
        if userInitiated { return true }
        guard autoLocationEnabled else { return false }
        return !isNegativeCacheFresh(failedAt: negativeFailedAt, now: now)
    }

    /// 载入时清掉过期负缓存条目，防失败记录无限攒。
    static func prunedNegativeCache(_ cache: [String: TimeInterval],
                                    now: TimeInterval) -> [String: TimeInterval] {
        cache.filter { isNegativeCacheFresh(failedAt: $0.value, now: now) }
    }
}
