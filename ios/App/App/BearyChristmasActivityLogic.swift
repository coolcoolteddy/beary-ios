import Foundation

/// 圣诞活动纯逻辑（2026-12-22 Li 定）：只要点进活动页就给 1 币，
/// 按每个北京时间自然日首次进入给 1 币防刷，同日再进不给。
/// 活动期 12月22–28日，1 币开 1 次礼盒；前 4 次四款节日动态
/// 表情保证不重复（顺序等概率随机），累计进入 4 天开满 4 次必
/// 集齐得 7 天 Plus；第 5 次必为重复款（四款等概率），再换
/// 1 天，最多 8 天。不要求连续，不补签。集齐后 2027年1月4日前登录领取。
/// 本文件只放可单测的判定与状态推进，不碰 UIKit 与网络；
/// 进度存本机（游客零外联），服务端只在领取时发天数并防重复。
enum BearyChristmasActivityLogic {
    static let emoteKeys = ["christmastree", "snowglobe", "jinglereindeer", "twinchristmasbells"]
    static let maxCoins = 5
    static let maxBoxes = 5

    /// 活动日（北京时间）：2026-12-22 至 2026-12-28。
    static func isActivityDay(year: Int, month: Int, day: Int) -> Bool {
        year == 2026 && month == 12 && (22...28).contains(day)
    }

    /// 领取截止（北京时间 2027-01-04 23:59 前，含当日）。
    static func isClaimDay(year: Int, month: Int, day: Int) -> Bool {
        if year == 2026 && month == 12 && day >= 22 { return true }
        return year == 2027 && month == 1 && day <= 4
    }

    /// 入口显隐：活动期内恒显；活动后至领取截止前，仅本机已集齐
    /// 且未领取时保留入口领奖；其余撤下（原邀请礼盒位恢复原样，
    /// 邀请本身不复活）。
    static func shouldShowEntry(year: Int, month: Int, day: Int,
                                openedCount: Int, claimed: Bool) -> Bool {
        if claimed { return false }
        if isActivityDay(year: year, month: month, day: day) { return true }
        return isClaimDay(year: year, month: month, day: day)
            && openedCount >= 4 && !claimed
    }

    struct State: Equatable, Codable {
        /// 已给币的北京日期键（yyyy-MM-dd），一天至多一条。
        var grantedDays: [String] = []
        var coins: Int = 0
        /// 已开出的表情 key，按开盒顺序；前 4 个互不相同。
        var opened: [String] = []
        /// 前 4 次的开盒顺序（四款洗牌），首次开盒前生成并落盘，
        /// 中途删 App/换机进度丢失（页面明示），不做服务端记账。
        var order: [String] = []
        var claimedDays: Int = 0
        /// 永久 Plus 集齐纪念已确认（不发天数，本地闭环撤入口）。
        var keepsakeClaimed: Bool = false

        var collectedCount: Int { Set(opened).count }
        var isCollected: Bool { collectedCount >= 4 }
        var claimed: Bool { claimedDays > 0 || keepsakeClaimed }
        /// 集齐可领天数：开满 5 次 8 天，只集齐 7 天。
        /// 领取即结算，领后不补第 5 次的 1 天（页面明示）。
        var claimableDays: Int {
            guard isCollected else { return 0 }
            return opened.count >= 5 ? 8 : 7
        }
    }

    /// 点进活动页给币：活动日内、当天未给过、未达上限才给。
    /// 返回是否真给了（页面据此显示「今日 +1 币」）。
    @discardableResult
    static func grantDailyCoin(state: inout State, dayKey: String,
                               year: Int, month: Int, day: Int) -> Bool {
        guard isActivityDay(year: year, month: month, day: day) else { return false }
        guard !state.grantedDays.contains(dayKey) else { return false }
        guard state.grantedDays.count < maxCoins else { return false }
        state.grantedDays.append(dayKey)
        state.coins = min(state.coins + 1, maxCoins)
        return true
    }

    /// 开一次礼盒：耗 1 币。前 4 次按洗牌顺序不重复，
    /// 第 5 次从四款等概率重复一款。randomIndex 注入便于单测，
    /// 生产走系统随机。返回开出的 key，无币/已开满回 nil。
    @discardableResult
    static func openBox(state: inout State,
                        shuffle: ([String]) -> [String] = { $0.shuffled() },
                        randomIndex: (Int) -> Int = { Int.random(in: 0..<$0) }) -> String? {
        guard state.coins > 0, state.opened.count < maxBoxes else { return nil }
        if state.order.count != emoteKeys.count
            || Set(state.order) != Set(emoteKeys) {
            state.order = shuffle(emoteKeys)
        }
        let key: String
        if state.opened.count < 4 {
            key = state.order[state.opened.count]
        } else {
            key = emoteKeys[randomIndex(emoteKeys.count)]
        }
        state.coins -= 1
        state.opened.append(key)
        return key
    }
}
