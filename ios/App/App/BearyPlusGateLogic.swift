import Foundation

/// Plus 门纯判定（2026-12-20 专家审计 15 主要 3／6）：
/// BearyPlusGate 本体依赖 RevenueCat／保管库／会话／Plus 页，
/// 进不了无宿主单测 target，测试里只能放恒免费替身，Plus 侧
/// （不限、过期降档、登出非 Plus、7 天离线宽限、年度门）全无
/// 守卫。本文件把不碰外部状态的判定抽出来（只依赖
/// Foundation，进 App＋单测 target），BearyPlusGate 逐项转发，
/// 行为一字不变；外部状态（登录、权益同步、快照读取、开发者
/// 覆盖）仍在 BearyPlusGate 组装后传入。
enum BearyPlusGateLogic {
    /// 永久 Plus 阈值（2100-01-01 毫秒）：plusUntil 达到即永久档。
    static let permanentPlusUntilMs = 4102444800000

    /// 离线宽限天数：上次确认的 Plus 状态 7 天内可作宽限。
    static let offlineGraceDays = 7

    /// 免费档上限（2026-12-11 Li 定版）：标签 10 个、日记本默认
    /// 本外 1 本、单份附件 10MB、回收站 30 天（Plus 90 天）。
    static let freeTagLimit = 10
    static let freeDiaryBookLimit = 1
    static let freeAttachmentMaxBytes: Int64 = 10 * 1024 * 1024
    static let freeTrashRetentionDays = 30
    static let plusTrashRetentionDays = 90
    static let freeVideoMaxDurationSeconds: TimeInterval = 60
    static let freeVideoMaxBytes = 100 * 1024 * 1024

    /// Compare measured bytes and unrounded seconds. Neither archive metadata
    /// nor the integer duration kept for presentation is authorization.
    enum VideoAdmission: Equatable {
        case allowed
        case unverifiable
        case overLimit(duration: Bool, size: Bool)
    }

    static func videoAdmission(seconds: TimeInterval, bytes: Int64, plus: Bool) -> VideoAdmission {
        guard seconds.isFinite, seconds > 0, bytes > 0 else { return .unverifiable }
        let duration = seconds > freeVideoMaxDurationSeconds
        let size = bytes > Int64(freeVideoMaxBytes)
        if !plus && (duration || size) { return .overLimit(duration: duration, size: size) }
        return .allowed
    }

    /// Pre-copy rejection uses only known free membership; it never grants
    /// video admission, which still requires the full measured-file checks.
    static func rejectOversizeVideoCopy(bytes: Int64?, confirmedGuest: Bool, confirmedAccount: Bool,
                                        serverPlus: Bool?, storeSynced: Bool, canUsePlus: Bool) -> Bool {
        guard let bytes, bytes > Int64(freeVideoMaxBytes), !canUsePlus else { return false }
        return confirmedGuest || (confirmedAccount && serverPlus == false && storeSynced)
    }

    /// 真实 Plus 三态：true 已确认 Plus；false 已确认不是；
    /// nil 未确认（三字段都缺失，调用方不得直接判非 Plus）。
    static func realPlusState(plus: Bool?, plusFree: Bool?,
                              plusUntil: Int?, nowMs: Int) -> Bool? {
        if plus == true { return true }
        if plusFree == true { return true }
        if let until = plusUntil {
            return until >= permanentPlusUntilMs || until > nowMs
        }
        if plus == false { return false }
        return nil
    }

    /// MCP is an online entitlement, not a local capacity feature. A known
    /// server deadline supersedes stale boolean flags; unknown is not consent.
    /// A separately confirmed, owner-bound store entitlement may still grant.
    static func allowsRemoteMCP(plus: Bool?, plusFree: Bool?, plusUntil: Int?,
                                nowMs: Int, storeConfirmed: Bool) -> Bool {
        if storeConfirmed { return true }
        if let until = plusUntil { return until >= permanentPlusUntilMs || until > nowMs }
        return realPlusState(plus: plus, plusFree: plusFree, plusUntil: nil, nowMs: nowMs) == true
    }

    /// One value copied from the owner-checked RevenueCat publication.
    /// The stamp can reject stale work, never authorize a new operation.
    struct MCPStoreGrant: Equatable {
        let ticket: BearyRevenueCatLane.Ticket
        let expirationDate: Date?
        let stamp: UUID
    }

    /// Keep the original source through asynchronous work. A new SDK login,
    /// even for the same account, must start its own work.
    struct MCPOrigin {
        let owner: BearyRevenueOwner
        let store: MCPStoreGrant?
        private let expirationDate: Date?

        init(owner: BearyRevenueOwner, serverUntil: Int?) {
            self.owner = owner
            store = nil
            if let serverUntil, serverUntil < BearyPlusGateLogic.permanentPlusUntilMs {
                expirationDate = Date(timeIntervalSince1970: Double(serverUntil) / 1000)
            } else {
                expirationDate = nil
            }
        }

        init(owner: BearyRevenueOwner, store: MCPStoreGrant) {
            self.owner = owner
            self.store = store
            expirationDate = store.expirationDate
        }

        // Cheap upper bound for locked writers. A renewal cannot extend
        // work already admitted under the earlier grant.
        func permits(at now: Date) -> Bool {
            expirationDate.map { now < $0 } ?? true
        }

        // Equality covers the original ticket, exact deadline and stamp.
        // A nil live value means no verified active publication.
        func matchesStore(_ live: MCPStoreGrant?, at now: Date) -> Bool {
            guard let store, store.ticket.owner == owner, live == store else { return false }
            return permits(at: now)
        }

        func allows(current: BearyRevenueOwner, live: MCPStoreGrant?,
                    plus: Bool?, plusFree: Bool?, plusUntil: Int?, nowMs: Int) -> Bool {
            guard current == owner, let id = owner.accountId, id > 0 else { return false }
            let now = Date(timeIntervalSince1970: Double(nowMs) / 1000)
            guard store == nil ? permits(at: now) : matchesStore(live, at: now) else { return false }
            return BearyPlusGateLogic.allowsRemoteMCP(plus: plus, plusFree: plusFree, plusUntil: plusUntil,
                                                       nowMs: nowMs, storeConfirmed: store != nil)
        }
    }

    /// 保管库快照是否在宽限内确认过 Plus：plusUntil 未过期／永久
    /// 本身就是确认，不看快照年龄；否则快照须在宽限期内且本身
    /// 为 Plus。无保存时刻（旧记录）不宽限，保存时刻在未来
    /// （时钟错乱）不宽限。
    static func snapshotWithinGrace(plus: Bool?, plusUntil: Int?, plusFree: Bool?,
                                    plusSavedAtMs: Double?, nowMs: Double) -> Bool {
        if let until = plusUntil,
           until >= permanentPlusUntilMs || Double(until) > nowMs {
            return true
        }
        guard let savedAt = plusSavedAtMs,
              nowMs - savedAt <= Double(offlineGraceDays) * 24 * 3600 * 1000,
              savedAt <= nowMs else { return false }
        return plus == true || plusFree == true
    }

    /// 功能门组合：全开期恒放行；真实 Plus 放行；其余只认离线
    /// 宽限。登出／过期在组装侧已判非 Plus 且不宽限。
    static func canUsePlusFeature(openAll: Bool, isRealPlus: Bool,
                                  withinOfflineGrace: Bool) -> Bool {
        openAll || isRealPlus || withinOfflineGrace
    }

    /// 回收站保留天数：强制关 Plus 恒 Plus 档（绝不按免费真删）；
    /// 可用 Plus 90 天；已登录但状态未知 fail-safe 90 天；
    /// 游客与已确认免费 30 天。
    static func trashRetentionDays(canUsePlus: Bool, isLoggedIn: Bool,
                                   realStateUnknown: Bool,
                                   plusForcedOff: Bool) -> Int {
        if plusForcedOff { return plusTrashRetentionDays }
        if canUsePlus { return plusTrashRetentionDays }
        if isLoggedIn && realStateUnknown { return plusTrashRetentionDays }
        return freeTrashRetentionDays
    }

    /// Plus 已过期证据：plusUntil 是过去时刻（非永久档）且当前
    /// 已确认非 Plus。plusUntil 缺失不算过期证据。
    static func hasExpiredPlus(plusUntil: Int?, nowMs: Int,
                               canUsePlus: Bool) -> Bool {
        guard let until = plusUntil, until < permanentPlusUntilMs else { return false }
        return until <= nowMs && !canUsePlus
    }

    /// 置顶上限：Plus 不限；免费满上限（目标篇除外计数由调用方
    /// 给）即拦。免费上限 3 篇由 BearyDiaryPin.maxPinnedCount 定。
    static func isAtPinLimit(pinnedCountExcludingTarget: Int,
                             maxPinnedCount: Int, canUsePlus: Bool) -> Bool {
        if canUsePlus { return false }
        return pinnedCountExcludingTarget >= maxPinnedCount
    }

    /// Plus 来源文案 key（2026-12-21 Li 定分来源）：服务端 plus_source
    /// 四值各一句；未知／缺失回 nil，页面不显、不编造来源。
    static func plusSourceMessageKey(source: String?) -> String? {
        switch source {
        case "testflight": return "plus.source.testflight"
        case "redeem_code": return "plus.source.redeem_code"
        case "purchase": return "plus.source.purchase"
        case "gift": return "plus.source.gift"
        default: return nil
        }
    }

    /// 永久免费、永不进 Plus 权益清单的 id（2026-12-21 Li 定
    /// 上锁免费）：日记上锁与暗格只验 Face ID，四入口（时间线／
    /// 详情／标签／日记本）均无 Plus 门；服务端权益清单若误加
    /// 下列 id，客户端 normalize 时滤掉，防 admin 回加成 Plus
    /// 权益。精确集合＋大小写／连字符规范化，不做前缀匹配，
    /// 免误伤 privacy_shield（后台遮罩，确为 Plus 权益）。
    static func isFreeForeverBenefitID(_ id: String) -> Bool {
        let normalized = id.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        return freeForeverBenefitIDs.contains(normalized)
    }

    private static let freeForeverBenefitIDs: Set<String> = [
        "lock", "app_lock", "diary_lock", "entry_lock",
        "lock_entries", "locked_entries", "biometric_lock",
        "faceid_lock", "passcode", "secure_diary",
        "vault", "diary_vault", "vault_access", "private_vault",
    ]

    /// 年度报告门：页数超过免费页数且非 Plus 才锁；页数不足
    /// 免费页数（无篇年份）全免费，不设门。免费页数现行 4 页
    /// （BearyAnnualReportViewController.freePageCount）。
    static func isAnnualReportLocked(pageCount: Int, freePageCount: Int,
                                     canUsePlus: Bool) -> Bool {
        pageCount > freePageCount && !canUsePlus
    }
}
