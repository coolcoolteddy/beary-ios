import Foundation
import UIKit

// ===== MCP 收编清源（本地化批4支20）=====
// 现状：MCP 写的篇只在服务端 beary_entries，时间线直读服务器列表，
// 本地副本靠收藏／上锁／编辑才 seed（批2支8 止血）。收编后：
//   1. 服务端中转队列：MCP 创建照常落 beary_entries，同时登记
//      beary_mcp_inbox（未消费）；存量服务器篇不预登记，靠下面第 3 步
//      一次性扫入。
//   2. App 拉队列（GET /beary/api/mcp-inbox）→ 逐篇 seed 落本地
//      （localOrigin＋版本指纹基线，同 id 已编辑本地版不被盖，见
//      seedLocalCopyIfAbsent）→ 落盘成功才 ACK（POST .../ack），
//      服务端立刻删该篇（Li 定：一台设备拉到确认即删，未 ACK
//      永不删；其他设备靠已拉到那台的同步路拿到）。
//   3. 存量扫入：未退役账号分页读一遍服务器时间线列表、逐篇落本地
//      并 ACK 同一批 id；扫完且队列拉空后置本机退役标记。
//   4. 退役后时间线首屏／增量／分页／当日面板停读服务器列表，改读
//      本地存档（BearyTimelineFetch／DayPanel 的 retired 分支）；
//      MCP 新篇经队列落本地后广播刷新。
// 无未吊销 key 时整引擎停（专家48第三批5）：不拉队列、不扫入、
// 不轮询指令；重新加 key 后 kick 自动恢复，未退役账号届时再扫。
// 服务端未部署时队列接口 404：本引擎静默失败、不置退役标记、
// 时间线照旧读服务器列表——App 支可先合，服务端部署须 Li 点头。
// 失败静默下次 kick 重试（登录／切号／回前台），不弹 toast。

/// MCP 全部 UserDefaults 持久键前缀的唯一登记处（2026-12-30
/// 专家 A 组）：三本账都含日记衍生标识，清本机与注销都必须
/// 全清。新增 MCP 持久键先在此登记、键构造只许拼这里的前缀，
/// 两处清除都遍历 allPrefixes 自动跟上，不靠人记清单；
/// scripts/test-expert-a-sync-privacy-contract.py 钉住
/// 「源码里每个 beary.mcp. 字面量都在登记内」。
enum BearyMCPPersistentKeys {
    static let executedPrefix = "beary.mcp.executed."
    static let inboxDeadLettersPrefix = "beary.mcp.inboxDeadLetters."
    // Legacy cleanup only. No failed landing may be acknowledged through this counter.
    static let inboxLandFailuresPrefix = "beary.mcp.inboxLandFailures."
    static let allPrefixes = [
        executedPrefix, inboxDeadLettersPrefix, inboxLandFailuresPrefix,
    ]
}

/// One immutable origin per kick. Never adopt the foreground account or a
/// later SDK login to finish old work. The server may grant Plus independently.
private final class BearyMCPExecutionGate {
    let accountId: Int
    var owner: BearyRevenueOwner { source.owner }
    private let credentialDigest: String
    private let sessionRevision: UUID
    let deletion: UUID?
    let localTicket: BearyLocalClearDurableState.LocalMutationTicket
    let bookmarkOwner: BearyBookmarkProjection.Owner
    let admission: UUID
    let clearEpoch: Int
    let purgeGeneration: Int
    private let cancellationLock = NSLock()
    private var cancelled = false
    private let source: BearyPlusGateLogic.MCPOrigin

    /// SessionManager confirms /me on main. Retain no cookie in queued work.
    /// A credential can change before its epoch notification reaches main.
    private static func liveToken() -> String? {
        guard let host = BearyAPI.baseURL.host else { return nil }
        let matches = (HTTPCookieStorage.shared.cookies ?? []).filter {
            $0.name == "teddy_session" && $0.domain.lowercased().drop(while: { $0 == "." }) == host
        }
        guard matches.count == 1, let cookie = matches.first, cookie.path == "/",
              cookie.expiresDate.map({ $0 > Date() }) ?? true,
              !cookie.value.isEmpty else { return nil }
        return cookie.value
    }

    init?(accountId: Int) {
        let session = SessionManager.shared
        let owner = BearyRevenueOwner.current
        sessionRevision = session.mcpSessionRevision
        deletion = BearyMCPCommandSync.deletionRevision(accountId: accountId)
        guard Thread.isMainThread, accountId > 0, owner.accountId == accountId,
              let token = Self.liveToken(),
              session.confirmsMCPCredential(token, accountId: accountId, epoch: owner.epoch),
              let user = session.currentUser, user.id == accountId,
              !BearyLocalClearDurableState.hasUnresolved,
              let localTicket = BearyLocalClearDurableState.captureLocalMutation() else { return nil }
        self.accountId = accountId
        self.localTicket = localTicket
        bookmarkOwner = BearyBookmarkStore.currentOwner()
        admission = BearyBookmarkSyncStore.remoteAdmission()
        clearEpoch = BearyCloudKitCheckpointStore.currentClearEpoch
        purgeGeneration = BearyEntrySync.shared.purgeGeneration(forAccountId: accountId)
        credentialDigest = BearyCrypto.sha256Hex(token)
        let now = Date()
        let server = BearyPlusGateLogic.allowsRemoteMCP(
            plus: user.plus, plusFree: user.plusFree, plusUntil: user.plusUntil,
            nowMs: Int(now.timeIntervalSince1970 * 1000), storeConfirmed: false)
        let ticket = server ? nil : BearyRevenueCat.shared.currentMCPTicket(for: owner, now: now)
        guard server || ticket != nil else { return nil }
        if let ticket {
            source = BearyPlusGateLogic.MCPOrigin(owner: owner, store: ticket)
        } else {
            source = BearyPlusGateLogic.MCPOrigin(owner: owner, serverUntil: user.plusUntil)
        }
        guard canRun() else { return nil }
    }

    func cancel() {
        cancellationLock.withLock { cancelled = true }
    }

    // Used under writer locks. No SDK, cookie, durable marker, or bookmark
    // admission read here. The clear condition is released before every write.
    var stillAdmitted: Bool {
        guard sessionRevision == SessionManager.shared.mcpSessionRevision,
              BearyLocalClearDurableState.acceptsLocalMutation(localTicket),
              !cancellationLock.withLock({ cancelled }) else { return false }
        // Serialize the last store admission with publication, independently
        // of notifications. No lock above is held while checking RevenueCat.
        guard source.store == nil ? source.permits(at: Date()) : BearyRevenueCat.shared.isCurrentMCPGrant(source)
        else { cancel(); return false }
        return true
    }

    // A short writer-side check; no bookmark/token/network operation while
    // the physical writer or book lock is held.
    var inboxWriteStillAdmitted: Bool {
        stillAdmitted && BearyCloudKitCheckpointStore.currentClearEpoch == clearEpoch &&
            BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purgeGeneration
    }

    // Only outside the bookmark lock. The ledger also uses this lifetime,
    // independently of permission to send a result.
    var storageIsCurrent: Bool {
        !BearyLocalClearDurableState.hasUnresolved
            && BearyCloudKitCheckpointStore.currentClearEpoch == clearEpoch
            && BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purgeGeneration
            && BearyBookmarkSyncStore.remoteAdmissionIsCurrent(admission)
            && BearyLocalClearDurableState.acceptsLocalMutation(localTicket)
    }

    func canRun() -> Bool { validatedToken() != nil }

    /// This closure retains only the origin and optional physical scope.
    /// The exact validated token goes straight into the isolated request.
    func authorization(while admitted: @escaping () -> Bool = { true }) -> BearyAPI.MCPRequestAuthorization {
        BearyAPI.MCPRequestAuthorization(epoch: owner.epoch) {
            guard admitted() else { return nil }
            return self.validatedToken()
        }
    }

    func submitResult(preparedToken: String, proof: BearyMCPCommandExecutor.ResultProof,
                      resume: () -> Void) -> Bool {
        guard validatedToken() == preparedToken, accountId == proof.accountId else { return false }
        return proof.submit { self.submitAuthorized(resume) }
    }

    // Request and explicit credential are already staged. Revalidate them
    // outside locks, then admit only the actual synchronous task.resume.
    // All inverted-order authority acquisitions are try-only.
    func submitInboxAck(preparedToken: String, receipt: BearyEntrySyncStore.MCPInboxReceipt,
                        bookReceipt: BearyDiaryBookStore.InboxAssignmentProof,
                        resume: () -> Void) -> Bool {
        guard validatedToken() == preparedToken, receipt.current(), bookReceipt.isCurrent else { return false }
        return receipt.submitIfCurrent {
            bookReceipt.submitIfCurrent {
                submitAuthorized(resume)
            }
        }
    }

    private func submitAuthorized(_ resume: () -> Void) -> Bool {
        SessionManager.shared.submitIfCurrentMCPRevision(sessionRevision, accountId: accountId) {
            guard cancellationLock.try() else { return false }
            defer { cancellationLock.unlock() }
            guard !cancelled else { return false }
            return BearyMCPCommandSync.submitIfDeletionCurrent(accountId: accountId, expected: deletion) {
                if source.store == nil {
                    guard source.permits(at: Date()) else { return false }
                    resume()
                    return true
                }
                return BearyRevenueCat.shared.submitIfCurrentMCPGrant(source) {
                    resume()
                    return true
                }
            }
        }
    }

    private func validatedToken() -> String? {
        let session = SessionManager.shared
        guard stillAdmitted, storageIsCurrent, owner == .current, BearyMCPCommandSync.hasActiveKey(userId: accountId),
              deletion == BearyMCPCommandSync.deletionRevision(accountId: accountId),
              !session.authUnknown, !session.cloudSessionExpired,
              session.identityResolved, let user = session.currentUser, user.id == accountId,
              BearyAPI.shared.authAccountId == accountId else { cancel(); return nil }
        let now = Date()
        let live = source.store == nil ? nil : BearyRevenueCat.shared.currentMCPTicket(for: owner, now: now)
        guard source.allows(current: .current, live: live, plus: user.plus, plusFree: user.plusFree,
                            plusUntil: user.plusUntil, nowMs: Int(now.timeIntervalSince1970 * 1000)),
              let token = Self.liveToken(), BearyCrypto.sha256Hex(token) == credentialDigest,
              storageIsCurrent, owner == .current, stillAdmitted else { cancel(); return nil }
        return token
    }
}

final class BearyMCPInboxSync {
    static let shared = BearyMCPInboxSync()

    /// 落本地新篇后广播（时间线据此刷新；退役置位也发同一广播）。
    static let didLandNotification = Notification.Name("bearyMCPInboxDidLand")

    private let queue = DispatchQueue(label: "com.beary.mcpInboxSync")
    private var inFlight = false
    private var pendingKick: BearyMCPExecutionGate?

    // Main-thread only. Concurrent kicks may share one still-valid origin.
    // Retire it synchronously on loss, even if the next notification restores Plus.
    private var activeOrigin: BearyMCPExecutionGate?
    private var plusObservers: [NSObjectProtocol] = []

    private init() {
        plusObservers = [.bearyPlusStatusChanged, BearyRevenueCat.entitlementSnapshotDidUpdateNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, let accountId = SessionManager.shared.currentUser?.id else { return }
                if self.activeOrigin?.canRun() == false { self.stop(userId: accountId) }
                if UIApplication.shared.applicationState == .active {
                    self.kick(userId: accountId)
                }
            }
        }
    }

    // MARK: - 退役标记

    private static func retiredDefaultsKey(userId: Int) -> String {
        "beary_server_list_retired_\(userId)"
    }

    /// 该账号是否已完成收编、时间线停读服务器列表（本机标记；
    /// 换设备各自扫入一遍；已 ACK 的篇服务端已删，未 ACK 的仍可扫）。
    static func isServerListRetired(userId: Int) -> Bool {
        UserDefaults.standard.bool(forKey: retiredDefaultsKey(userId: userId))
    }

    private static func setServerListRetired(userId: Int) {
        UserDefaults.standard.set(true, forKey: retiredDefaultsKey(userId: userId))
    }

    private func stop(userId: Int) {
        if activeOrigin?.accountId == userId {
            activeOrigin?.cancel()
            activeOrigin = nil
        }
        BearyMCPCommandSync.shared.stopPolling(userId: userId)
        queue.async { [weak self] in
            if self?.pendingKick?.accountId == userId { self?.pendingKick = nil }
        }
    }

    // MARK: - 触发

    func kick(userId: Int) {
        // 专家48第三批5（Li 2026-12-20 定）：无未吊销 key 一律停——
        // 不拉收件箱队列、不启指令轮询、不跑存量扫入，并清掉排队
        // 中的待拉；重新加 key 后下一次 kick 自动恢复（设置页刷新
        // key 列表后会 kick）。key 元数据以本机缓存为准，在其他
        // 设备新建／吊销时进 MCP 设置页刷新缓存后生效。
        guard Thread.isMainThread, SessionManager.shared.currentUser?.id == userId else { return }
        if activeOrigin?.canRun() == false { activeOrigin = nil }
        guard let origin = activeOrigin ?? BearyMCPExecutionGate(accountId: userId) else {
            stop(userId: userId)
            return
        }
        activeOrigin = origin
        BearyMCPCommandSync.shared.kick(origin: origin)
        queue.async { [weak self] in
            guard let self, origin.canRun() else { return }
            guard !self.inFlight else {
                self.pendingKick = origin
                return
            }
            self.inFlight = true
            self.drainInbox(origin: origin, landedAny: false)
        }
    }

    func kickForCurrentUser() {
        guard let userId = SessionManager.shared.currentUser?.id else { return }
        kick(userId: userId)
    }

    func noteLoggedOut() {
        activeOrigin?.cancel()
        activeOrigin = nil
        BearyMCPCommandSync.shared.noteLoggedOut()
        queue.async { [weak self] in
            self?.pendingKick = nil
        }
    }

    private func finish(origin: BearyMCPExecutionGate, landedAny: Bool) {
        if landedAny {
            DispatchQueue.main.async {
                guard origin.owner == .current, origin.storageIsCurrent else { return }
                BearyBroadcast.post(name: Self.didLandNotification, object: nil)
            }
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.inFlight = false
            guard let next = self.pendingKick else { return }
            self.pendingKick = nil
            guard next.canRun() else { return }
            self.inFlight = true
            self.drainInbox(origin: next, landedAny: false)
        }
    }

    // MARK: - 拉队列落本地 ACK

    /// 拉一页未消费队列：落本地成功才 ACK；ACK 失败不回滚本地，
    /// 下轮重拉同批（seed 幂等）再 ACK。队列拉空后接存量扫入。
    private func drainInbox(origin: BearyMCPExecutionGate, landedAny: Bool) {
        // 在途链中最后一把 key 被吊销：下一页起停拉（已落盘的
        // 篇不回滚，未 ACK 的留在服务端队列等重新加 key）。
        guard origin.canRun() else {
            finish(origin: origin, landedAny: landedAny)
            return
        }
        BearyAPI.shared.mcpInboxList(limit: 50, authorization: origin.authorization()) { [weak self] result in
            guard let self = self else { return }
            self.queue.async {
            switch result {
            case .failure(let error):
                // 服务端未部署（404）／离线：静默，不置退役标记。
                BearyLog.debug(tag: "BearyMCPInboxSync", "inbox list failed error=%@", error.localizedDescription)
                self.finish(origin: origin, landedAny: landedAny)
            case .success(let entries):
                // 请求在途时最后一把 key 被吊销：不落盘、不 ACK，
                // 整批留服务端队列等重新加 key。
                guard origin.canRun() else {
                    self.finish(origin: origin, landedAny: landedAny)
                    return
                }
                if entries.isEmpty {
                    self.sweepLegacyIfNeeded(origin: origin, landedAny: landedAny)
                    return
                }
                let landed = self.land(entries, origin: origin)
                let landedIds = landed.ackIds
                let hasFailedLanding = landedIds.count + landed.deadSkipped != entries.count
                guard !landedIds.isEmpty else {
                    if landed.deadSkipped == entries.count {
                        // 整页都是已记死信的毒丸（无 id 不可 ACK）：
                        // 跳过本页接存量扫入，不再堵死队列。
                        self.sweepLegacyIfNeeded(origin: origin, landedAny: landedAny, mayRetire: false)
                    } else {
                        // 整页落盘失败：不 ACK、不死循环，下轮 kick 重试。
                        self.finish(origin: origin, landedAny: landedAny)
                    }
                    return
                }
                // 落盘期间最后一把 key 被吊销：不 ACK，服务端
                // 队列留着等重新加 key（本地已落盘，seed 幂等）。
                guard origin.canRun() else {
                    self.finish(origin: origin, landedAny: true)
                    return
                }
                BearyAPI.shared.mcpInboxAck(ids: landedIds, authorization: origin.authorization(while: {
                    landed.receipt?.current() == true && landed.bookReceipt?.isCurrent == true
                }), submit: { token, resume in
                    guard let row = landed.receipt, let book = landed.bookReceipt else { return false }
                    return origin.submitInboxAck(preparedToken: token, receipt: row, bookReceipt: book, resume: resume)
                }) { [weak self] ackResult in
                    guard let self = self else { return }
                    switch ackResult {
                    case .failure(let error):
                        BearyLog.debug(tag: "BearyMCPInboxSync", "inbox ack failed error=%@", error.localizedDescription)
                        self.finish(origin: origin, landedAny: true)
                    case .success:
                        // 本轮只确认已落盘项。有未完成的有效项则等下次 kick，
                        // 不因同一条写盘失败连续拉取，也不删服务端原件。
                        if hasFailedLanding {
                            self.finish(origin: origin, landedAny: true)
                        } else {
                            self.drainInbox(origin: origin, landedAny: true)
                        }
                    }
                }
            }
            }
        }
    }

    /// 逐篇落本地，返回可 ACK 的 id 与死信跳过数（专家 G 组
    /// 28 MCP 毒丸隔离）：落盘成功才 ACK；无 id／不可落项记
    /// 本地死信指纹跳过——无 id 的服务端无从 ACK，靠指纹让
    /// drain／sweep 不再被同一页堵死。有 id 的项不论失败次数，
    /// 未取得完整落盘证明都不能 ACK；旧版本的 id: 死信也不作
    /// 已落盘的凭据，下轮 kick 重新尝试。
    /// MCP create 的 date／book_name／location_name 在此认：
    /// date 改 createdAt 到指定日（按原篇时区保留当地时刻）、
    /// location_name 已在 Entry 里直解随篇落盘、book 按 id／名
    /// 找本机日记本指派（无此本落未分类，不新建本）。
    private func land(_ items: [MCPInboxItem], origin: BearyMCPExecutionGate)
        -> (ackIds: [String], deadSkipped: Int, receipt: BearyEntrySyncStore.MCPInboxReceipt?, bookReceipt: BearyDiaryBookStore.InboxAssignmentProof?) {
        var ackIds: [String] = []
        var assignmentRequests = [BearyDiaryBookStore.InboxAssignmentRequest]()
        var deadSkipped = 0
        let duplicates = Set(Dictionary(grouping: items.compactMap { $0.entry.id }.filter { !$0.isEmpty },
                                        by: { $0 }).filter { $0.value.count > 1 }.keys)
        for item in items {
            var entry = item.entry
            guard let entryId = entry.id, !entryId.isEmpty else {
                Self.recordDeadLetter(accountId: origin.accountId,
                                      fingerprint: Self.inboxFingerprint(entry))
                deadSkipped += 1
                continue
            }
            guard !duplicates.contains(entryId) else { continue }
            // N106/N108/N110/N111：MCP 落篇边界归一（标签/天气/气温/空图 key）。
            entry.tags = entry.tags?.normalizedTags
            if !BearyText.isValidWeatherKey(entry.weather) { entry.weather = nil }
            entry.temperatureC = BearyText.validatedTemperatureC(entry.temperatureC)
            entry.images = entry.images?.filter { $0.nonBlank != nil }
            if let date = item.date, let createdAt = entry.createdAt,
               let moved = BearyMCPDateMove.movingCreatedAt(createdAt, toDate: date, tzName: entry.tzName, strict: false) {
                entry.createdAt = moved
                if entry.publishAt != nil { entry.publishAt = moved }
            }
            guard origin.canRun() else { break }
            let complete = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: origin.accountId) {
                // Use the same serialized diary writer as MCP update and normal edits.
                BearyLocalClearDurableState.withLocalMutation(origin.localTicket) {
                    guard origin.canRun() else { return false }
                    return BearyCommitCompletion.run(primary: {
                        origin.stillAdmitted && BearyEntrySyncStore.seedLocalCopyIfAbsent(
                            accountId: origin.accountId, entry: entry, requirePrimaryReceipt: true,
                            inboxAuthorized: { origin.inboxWriteStillAdmitted })
                    }, sidecars: [{
                        origin.canRun() && BearyDiaryBookStore.completeInboxAssignment(accountId: origin.accountId,
                            entryId: entryId, bookId: item.bookId, bookName: item.bookName,
                            ownerIsCurrent: { origin.inboxWriteStillAdmitted })
                    }])
                } ?? false
            }
            guard origin.canRun() else { break }
            if complete == true {
                ackIds.append(entryId)
                assignmentRequests.append(.init(entryId: entryId, bookId: item.bookId, bookName: item.bookName))
            }
        }
        guard !ackIds.isEmpty, Set(ackIds).count == ackIds.count else { return ([], deadSkipped, nil, nil) }
        guard origin.canRun(), let receipt = BearyEntrySyncStore.mcpInboxReceipt(
            accountId: origin.accountId, ids: Set(ackIds)),
              let bookReceipt = BearyDiaryBookStore.confirmInboxAssignments(accountId: origin.accountId, requests: assignmentRequests,
                  ownerIsCurrent: { origin.inboxWriteStillAdmitted }),
              receipt.current(), bookReceipt.isCurrent, origin.canRun() else {
            return ([], deadSkipped, nil, nil)
        }
        return (ackIds, deadSkipped, receipt, bookReceipt)
    }

    // MARK: - 收件箱死信（毒丸隔离账本）

    private static func deadLetterKey(accountId: Int) -> String {
        BearyMCPPersistentKeys.inboxDeadLettersPrefix + "\(accountId)"
    }

    /// 无 id 项的指纹：整篇编码哈希，只存哈希不存正文。
    private static func inboxFingerprint(_ entry: Entry) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entry) else { return "unencodable" }
        return "fp:" + BearyCrypto.sha256Hex(data)
    }

    private static func recordDeadLetter(accountId: Int, fingerprint: String) {
        var letters = UserDefaults.standard.array(forKey: deadLetterKey(accountId: accountId)) as? [String] ?? []
        guard !letters.contains(fingerprint) else { return }
        letters.append(fingerprint)
        // 只留最近 200 条指纹，防 UserDefaults 无限涨。
        if letters.count > 200 { letters.removeFirst(letters.count - 200) }
        UserDefaults.standard.set(letters, forKey: deadLetterKey(accountId: accountId))
    }

    // MARK: - 存量扫入与退役

    /// 未退役账号：分页读服务器时间线列表逐篇落本地＋ACK，扫完置
    /// 退役标记。任一页失败即停（不置标记），下轮从头重扫（seed 与
    /// ACK 均幂等，已 ACK 的篇服务端已立刻删、不再进队列也不在
    /// 列表里，重扫落盘是空操作）。
    private func sweepLegacyIfNeeded(origin: BearyMCPExecutionGate, landedAny: Bool, mayRetire: Bool = true) {
        guard !Self.isServerListRetired(userId: origin.accountId) else {
            finish(origin: origin, landedAny: landedAny)
            return
        }
        sweepLegacyPage(origin: origin, before: nil, beforeId: nil, landedAny: landedAny, mayRetire: mayRetire)
    }

    private func sweepLegacyPage(origin: BearyMCPExecutionGate, before: Int?, beforeId: String?,
                                 landedAny: Bool, mayRetire: Bool) {
        guard origin.canRun() else {
            finish(origin: origin, landedAny: landedAny)
            return
        }
        BearyAPI.shared.mcpLegacyPage(before: before, beforeId: beforeId, authorization: origin.authorization()) { [weak self] result in
            guard let self = self else { return }
            self.queue.async {
            switch result {
            case .failure(let error):
                BearyLog.debug(tag: "BearyMCPInboxSync", "legacy sweep failed error=%@", error.localizedDescription)
                self.finish(origin: origin, landedAny: landedAny)
            case .success(let list):
                guard origin.canRun() else {
                    self.finish(origin: origin, landedAny: landedAny)
                    return
                }
                guard let entries = list.entries else {
                    self.finish(origin: origin, landedAny: landedAny)
                    return
                }
                let landed = self.land(entries.map { MCPInboxItem(entry: $0) }, origin: origin)
                let landedIds = landed.ackIds
                let hasFailedLanding = landedIds.count + landed.deadSkipped != entries.count
                let pageMayRetire = mayRetire && landed.deadSkipped == 0
                let isLastPage = entries.count < 50
                let nextBefore = entries.last?.createdAt
                let nextBeforeId = entries.last?.id
                let proceed: () -> Void = { [weak self] in
                    guard let self = self else { return }
                    guard origin.canRun() else {
                        self.finish(origin: origin, landedAny: landedAny || !landedIds.isEmpty)
                        return
                    }
                    guard !hasFailedLanding else {
                        self.finish(origin: origin, landedAny: landedAny || !landedIds.isEmpty)
                        return
                    }
                    if isLastPage {
                        guard pageMayRetire else {
                            self.finish(origin: origin, landedAny: landedAny || !landedIds.isEmpty)
                            return
                        }
                        let retired = BearyLocalClearDurableState.withLocalMutation(origin.localTicket) {
                            guard origin.canRun() else { return false }
                            Self.setServerListRetired(userId: origin.accountId)
                            return true
                        }
                        guard retired == true, origin.canRun() else {
                            self.finish(origin: origin, landedAny: landedAny || !landedIds.isEmpty)
                            return
                        }
                        // 扫入退役后无 key 不再轮询指令（有 key 照常）。
                        BearyMCPCommandSync.shared.stopPollingIfNoActiveKey(userId: origin.accountId)
                        self.finish(origin: origin, landedAny: true)
                    } else {
                        guard nextBefore != nil, nextBeforeId?.isEmpty == false else {
                            self.finish(origin: origin, landedAny: landedAny || !landedIds.isEmpty)
                            return
                        }
                        self.sweepLegacyPage(
                            origin: origin, before: nextBefore, beforeId: nextBeforeId,
                            landedAny: landedAny || !landedIds.isEmpty, mayRetire: pageMayRetire)
                    }
                }
                guard !landedIds.isEmpty else {
                    // 无 id 的指纹仍允许跳过，但不是已确认空页；
                    // 有有效 id 未完成则停下，不置标记，下轮重试。
                    if entries.isEmpty || landed.deadSkipped == entries.count {
                        proceed()
                    } else {
                        self.finish(origin: origin, landedAny: landedAny)
                    }
                    return
                }
                guard origin.canRun() else {
                    self.finish(origin: origin, landedAny: true)
                    return
                }
                BearyAPI.shared.mcpInboxAck(ids: landedIds, authorization: origin.authorization(while: {
                    landed.receipt?.current() == true && landed.bookReceipt?.isCurrent == true
                }), submit: { token, resume in
                    guard let row = landed.receipt, let book = landed.bookReceipt else { return false }
                    return origin.submitInboxAck(preparedToken: token, receipt: row, bookReceipt: book, resume: resume)
                }) { [weak self] ackResult in
                    guard let self = self else { return }
                    switch ackResult {
                    case .failure(let error):
                        BearyLog.debug(tag: "BearyMCPInboxSync", "legacy ack failed error=%@", error.localizedDescription)
                        self.finish(origin: origin, landedAny: true)
                    case .success:
                        proceed()
                    }
                }
            }
            }
        }
    }
}


// ===== MCP 指令执行（2026-12-15 MCP 完整化，定版 plan-final）=====
// AI 工具调用在服务端入队（beary_mcp_commands，原子 claim＋租约
// 120s），App 登录会话拉一批、本地执行、回传 result。日记正文
// 不经服务器常驻：查类结果只在 result 里暂存（服务端短 TTL），
// 写类走现有本地写路径（upsert＋localOrigin＋kick .save／墓碑
// 传播／评论 profile-assets 腿／日记本 assign）触发同步。
//
// 隐私口径（定版）：仅本机（deviceOnly）、暗格（archived）与
// 上锁（faceLocked）篇对 MCP 一律 not_found，与不存在不可
// 区分；search／list／stats 过滤仅本机／暗格／上锁／回收站
// （restore 除外，它查回收站，但仅本机／暗格／上锁的回收站
// 条目同样 not_found）。删评论只删 MCP 建的
// （uuid 以 mcp- 开头，add_comment 用指令 id 派生 uuid，
// 跨设备可认、重试不重复建）。
//
// 防重：executed command id 本地记录（按账号，含 result），
// 同 id 再 claim 到只重发 result、不再执行。base_version
// 冲突：写类 payload 带 base_version 时与当前 version
// （updatedAt ?? createdAt 毫秒）比对，不一致回 conflict，
// 不落盘。查类回包带 version／base_version 供 AI 下一步写带上。

final class BearyMCPCommandSync {
    static let shared = BearyMCPCommandSync()

    private let queue = DispatchQueue(label: "com.beary.mcpCommandSync")
    private var inFlight = false
    private var pendingKick: BearyMCPExecutionGate?
    private var pollWorkItem: DispatchWorkItem?
    private var pollingOrigin: BearyMCPExecutionGate?

    private init() {}

    // MARK: - 触发与前台轮询

    fileprivate static func hasActiveKey(userId: Int) -> Bool {
        (BearyMCPKeyMetadataCache.load(accountId: userId) ?? []).contains { $0.revokedAt == nil }
    }

    fileprivate func kick(origin: BearyMCPExecutionGate) {
        queue.async { [weak self] in
            guard let self, origin.canRun() else { return }
            self.pollingOrigin = origin
            self.schedulePollLocked(origin: origin, after: 20)
            guard !self.inFlight else {
                self.pendingKick = origin
                return
            }
            self.inFlight = true
            self.claimAndExecute(origin: origin)
        }
    }

    func noteLoggedOut() {
        stopPolling(userId: nil)
    }

    private func stopPollingLocked() {
        pollingOrigin?.cancel()
        pendingKick = nil
        pollingOrigin = nil
        pollWorkItem?.cancel()
        pollWorkItem = nil
    }

    func stopPolling(userId: Int?) {
        queue.async { [weak self] in
            guard let self else { return }
            if let userId, self.pollingOrigin?.accountId != userId { return }
            self.stopPollingLocked()
        }
    }

    func stopPollingIfNoActiveKey(userId: Int) {
        if !Self.hasActiveKey(userId: userId) {
            stopPolling(userId: userId)
        }
    }

    private func schedulePollLocked(origin: BearyMCPExecutionGate, after seconds: TimeInterval) {
        pollWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.pollingOrigin === origin else { return }
            DispatchQueue.main.async {
                let isActive = UIApplication.shared.applicationState == .active
                self.queue.async {
                    guard self.pollingOrigin === origin else { return }
                    guard origin.canRun() else {
                        self.stopPollingLocked()
                        return
                    }
                    self.schedulePollLocked(origin: origin, after: 20)
                    guard isActive, !self.inFlight else { return }
                    self.inFlight = true
                    self.claimAndExecute(origin: origin)
                }
            }
        }
        pollWorkItem = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func finish(userId: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            self.inFlight = false
            guard let next = self.pendingKick else { return }
            self.pendingKick = nil
            guard self.pollingOrigin === next, next.canRun() else { return }
            self.inFlight = true
            self.claimAndExecute(origin: next)
        }
    }

    // MARK: - claim 一批、逐条执行回传

    private func claimAndExecute(origin: BearyMCPExecutionGate) {
        let userId = origin.accountId
        guard pollingOrigin === origin, origin.canRun() else {
            if pollingOrigin === origin { stopPollingLocked() }
            finish(userId: userId)
            return
        }
        let favoriteScope = BearyMCPCommandExecutor.FavoriteCommandScope(origin: origin)
        guard favoriteScope.isCurrent() else { finish(userId: userId); return }
        BearyAPI.shared.mcpCommandsClaim(authorization: favoriteScope.authorization) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                // 服务端未部署（404）／离线：静默，下轮轮询重试。
                BearyLog.debug(tag: "BearyMCPCommandSync", "claim failed error=%@", error.localizedDescription)
                self.finish(userId: userId)
            case .success(let object):
                guard favoriteScope.isCurrent() else { self.finish(userId: userId); return }
                let commands = Self.parseCommands(object)
                guard !commands.isEmpty else {
                    self.finish(userId: userId)
                    return
                }
                self.execute(commands, index: 0, userId: userId, favoriteScope: favoriteScope)
            }
        }
    }

    private struct Command {
        var id: String
        var type: String
        var payload: [String: Any]
    }

    private static func parseCommands(_ object: [String: Any]) -> [Command] {
        let rawList = (object["commands"] as? [[String: Any]])
            ?? (object["items"] as? [[String: Any]])
            ?? []
        return rawList.compactMap { raw in
            guard let id = stringValue(raw["id"] ?? raw["command_id"]), !id.isEmpty,
                  let type = stringValue(raw["type"] ?? raw["tool"]), !type.isEmpty else {
                return nil
            }
            var payload: [String: Any] = [:]
            if let dict = (raw["payload"] ?? raw["arguments"] ?? raw["args"]) as? [String: Any] {
                payload = dict
            } else if let text = (raw["payload"] ?? raw["arguments"]) as? String,
                      let data = text.data(using: .utf8),
                      let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                payload = dict
            }
            return Command(id: id, type: type, payload: payload)
        }
    }

    private func execute(_ commands: [Command], index: Int, userId: Int,
                         favoriteScope: BearyMCPCommandExecutor.FavoriteCommandScope,
                         consecutiveFailures: Int = 0) {
        guard index < commands.count else {
            // 一批执行完再 claim 下一批（队列可能还有），空批自然停。
            queue.async { [weak self] in
                guard let self else { return }
                guard favoriteScope.isCurrent() else { self.finish(userId: userId); return }
                self.claimAndExecute(origin: favoriteScope.origin)
            }
            return
        }
        // 在途批次中最后一把 key 被吊销：剩余指令停执行、不回传，
        // 服务端租约到期后自然失效。
        let command = commands[index]
        guard favoriteScope.isCurrent() else { finish(userId: userId); return }
        if let stored = Self.executedResult(accountId: userId, commandId: command.id) {
            // Rechecking actual primary and bookmark tables is disk work.
            // A claim/result callback may arrive on main.
            queue.async { [weak self] in
                guard let self else { return }
                guard favoriteScope.isCurrent() else { self.finish(userId: userId); return }
                self.post(command: command, result: stored, userId: userId, favoriteScope: favoriteScope, includeContent: false) { [weak self] in
                    self?.execute(commands, index: index + 1, userId: userId, favoriteScope: favoriteScope,
                                  consecutiveFailures: 0)
                }
            }
            return
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            guard favoriteScope.isCurrent() else { self.finish(userId: userId); return }
            // Only the synchronous local command and its executed receipt
            // share a lease. A clear drains both before removing either.
            var executed: [String: Any]?
            var readProof: BearyMCPCommandExecutor.ResultProof?
            var didWrite = false
            _ = BearyLocalClearDurableState.withLocalMutation(favoriteScope.origin.localTicket) {
                var commandScope = favoriteScope
                commandScope.didWrite = { didWrite = true }
                commandScope.didRead = { readProof = $0 }
                guard let result = BearyMCPCommandExecutor.execute(commandId: command.id, type: command.type,
                    payload: command.payload, accountId: userId, favoriteScope: commandScope) else { return }
                // A completed local write stays idempotent after a 401 or
                // entitlement loss, but never reappears in a cleared store.
                guard favoriteScope.receiptScopeIsCurrent() else { return }
                Self.recordExecuted(accountId: userId, commandId: command.id, result: result,
                    deletion: favoriteScope.deletion, mayRecord: { didWrite || favoriteScope.origin.stillAdmitted })
                executed = result
            }
            guard let result = executed else {
                // 毒丸隔离（专家 G 组 28 MCP）：权限／会话失效仍
                // 整批停；单项永久失败（评论提交失败等）回传
                // failed＋记 executed 账本防重、继续下一条，
                // 不再堵死整队等租约重 claim。连续失败满 3 条
                // 停本批防热循环，余下指令租约到期后下轮再来。
                guard favoriteScope.isCurrent() else { self.finish(userId: userId); return }
                let failures = consecutiveFailures + 1
                let failed: [String: Any] = ["ok": false, "error": "write_failed",
                                             "message": "local write failed"]
                _ = BearyLocalClearDurableState.withLocalMutation(favoriteScope.origin.localTicket) {
                    guard favoriteScope.receiptScopeIsCurrent() else { return }
                    Self.recordExecuted(accountId: userId, commandId: command.id, result: failed,
                        deletion: favoriteScope.deletion,
                        mayRecord: { didWrite || favoriteScope.origin.stillAdmitted })
                }
                guard failures < 3 else { self.finish(userId: userId); return }
                self.post(command: command, result: failed, userId: userId, favoriteScope: favoriteScope, includeContent: true) { [weak self] in
                    self?.execute(commands, index: index + 1, userId: userId, favoriteScope: favoriteScope,
                                  consecutiveFailures: failures)
                }
                return
            }
            guard favoriteScope.isCurrent() else { self.finish(userId: userId); return }
            self.post(command: command, result: result, userId: userId, favoriteScope: favoriteScope, includeContent: true, readProof: readProof) { [weak self] in
                self?.execute(commands, index: index + 1, userId: userId, favoriteScope: favoriteScope,
                              consecutiveFailures: 0)
            }
        }
    }

    private func post(command: Command, result: [String: Any], userId: Int,
                      favoriteScope: BearyMCPCommandExecutor.FavoriteCommandScope, includeContent: Bool,
                      readProof: BearyMCPCommandExecutor.ResultProof? = nil,
                      completion: @escaping () -> Void) {
        guard favoriteScope.isCurrent() else { finish(userId: userId); return }
        var result = result
        let committedBeforePost = result["committed_fields"] as? [String] ?? []
        var favoriteProof: BearyBookmarkStore.CardPrivacyProof?
        var snapshotProof: BearyMCPCommandExecutor.SnapshotCommandProof?
        if BearyMCPCommandExecutor.isSnapshotCommand(type: command.type) {
            guard favoriteScope.isCurrent(), Self.hasActiveKey(userId: userId) else {
                finish(userId: userId)
                return
            }
            if (result["ok"] as? Bool) == true {
                // Executed restore is never replayed. Lists may be freshly
                // read, but a replay remains redacted exactly as before.
                let verified = BearyMCPCommandExecutor.verifiedSnapshotReply(type: command.type,
                    payload: command.payload, previous: result, accountId: userId, scope: favoriteScope)
                result = verified.result
                snapshotProof = verified.proof
            }
            if !includeContent {
                result = Self.sanitizedForStorage(result) as? [String: Any] ?? ["ok": false, "error": "write_failed"]
            }
            guard favoriteScope.isCurrent(), Self.hasActiveKey(userId: userId) else {
                finish(userId: userId)
                return
            }
        }
        if BearyMCPCommandExecutor.isFavoriteUpdate(type: command.type, payload: command.payload) {
            guard favoriteScope.isCurrent(), Self.hasActiveKey(userId: userId) else {
                finish(userId: userId)
                return
            }
            // Old executed records may contain a speculative favorite bit.
            // Replays never mutate again, and only return an actually verified
            // current state. Cached success never resurrects now-private data.
            if (result["ok"] as? Bool) == true {
                let verified = BearyMCPCommandExecutor.verifiedFavoriteReply(payload: command.payload,
                    accountId: userId, scope: favoriteScope, includeContent: includeContent)
                result = verified.result
                favoriteProof = verified.privacy
            }
            if !includeContent {
                // Preserve legacy de-duplication's redaction of title/body/location.
                result = Self.sanitizedForStorage(result) as? [String: Any] ?? ["ok": false, "error": "write_failed"]
            }
            guard favoriteScope.isCurrent(), Self.hasActiveKey(userId: userId) else {
                finish(userId: userId)
                return
            }
        }
        // At the actual response boundary retain the exposure certificate,
        // not only login identity. A newly hidden row must not leave here.
        if BearyMCPCommandExecutor.isFavoriteUpdate(type: command.type, payload: command.payload) {
            guard favoriteScope.isCurrent(), Self.hasActiveKey(userId: userId) else {
                finish(userId: userId)
                return
            }
            if (result["ok"] as? Bool) == true, favoriteProof?.isCurrent() != true {
                result = ["ok": false, "error": "not_found", "message": "entry not found"]
            }
        }
        if BearyMCPCommandExecutor.isSnapshotCommand(type: command.type) {
            guard favoriteScope.isCurrent(), Self.hasActiveKey(userId: userId) else {
                finish(userId: userId)
                return
            }
            if (result["ok"] as? Bool) == true {
                if snapshotProof?.isCurrent(scope: favoriteScope) != true {
                    result = ["ok": false, "error": "not_found", "message": "entry not found"]
                }
            } else if BearyMCPCommandExecutor.snapshotEntryNoLongerVisible(type: command.type,
                        payload: command.payload, accountId: userId, scope: favoriteScope) {
                // A previously visible entry may have become protected, so
                // even a cached failure must not distinguish its snapshots.
                result = ["ok": false, "error": "not_found", "message": "entry not found"]
            }
        }
        var submission: BearyAPI.MCPSubmission?
        if !BearyMCPCommandExecutor.isFavoriteUpdate(type: command.type, payload: command.payload),
           !BearyMCPCommandExecutor.isSnapshotCommand(type: command.type) {
            guard favoriteScope.isCurrent() else { finish(userId: userId); return }
            let proof: BearyMCPCommandExecutor.ResultProof
            if let readProof {
                proof = readProof
            } else {
                let unsupported = result["error"] as? String == "unsupported" && result["ok"] as? Bool == false
                guard let fresh = BearyMCPCommandExecutor.ResultProof.capture(
                    accountId: userId, command: unsupported ? nil : command.type) else {
                    finish(userId: userId)
                    return
                }
                proof = fresh
                if !includeContent, let build = BearyMCPCommandExecutor.reader(
                    type: command.type, payload: command.payload, accountId: userId) {
                    // Rebuild even aggregate totals on retry. Never re-execute a write.
                    guard let rows = fresh.entries(),
                          let redacted = Self.sanitizedForStorage(build(rows)) as? [String: Any] else {
                        finish(userId: userId)
                        return
                    }
                    result = redacted
                } else if (result["ok"] as? Bool) == true {
                    guard let rows = fresh.entries() else { finish(userId: userId); return }
                    if !BearyMCPCommandExecutor.resultEntriesStillVisible(result, rows: rows, accountId: userId) {
                        result = ["ok": false, "error": "not_found", "message": "entry not found"]
                    }
                }
            }
            submission = { token, resume in
                guard favoriteScope.isCurrent() else { return false }
                return favoriteScope.origin.submitResult(preparedToken: token, proof: proof, resume: resume)
            }
        }
        // Defense in depth: internal restore proof is ledger-only, never wire data.
        result.removeValue(forKey: "_local_restore_receipt")
        let ok = (result["ok"] as? Bool) ?? false
        if !ok, !committedBeforePost.isEmpty, result["partial"] == nil,
           (result["error"] as? String) != "not_found" {
            result["partial"] = true
            result["committed_fields"] = committedBeforePost
            result["unconfirmed_fields"] = ["bookmark"]
        }
        guard favoriteScope.isCurrent() else { finish(userId: userId); return }
        BearyAPI.shared.mcpCommandResult(id: command.id, status: ok ? "done" : "failed",
                                         result: result, authorization: favoriteScope.authorization,
                                         submit: submission) { postResult in
            if case .failure(.unauthorized) = postResult { self.finish(userId: userId); return }
            if case .failure(.cancelled) = postResult { self.finish(userId: userId); return }
            if case .failure(let error) = postResult {
                BearyLog.debug(tag: "BearyMCPCommandSync", "result post failed error=%@",
                               error.localizedDescription)
            }
            guard favoriteScope.isCurrent() else { self.finish(userId: userId); return }
            completion()
        }
    }

    // MARK: - executed 防重记录

    // A 401 or an account switch must not erase an already executed
    // command. Only a physical clear or deletion may retire that ledger.
    private static let receiptLock = NSLock()
    private static var deletions: [Int: UUID] = [:]

    fileprivate static func deletionRevision(accountId: Int) -> UUID? {
        receiptLock.withLock { deletions[accountId] }
    }

    fileprivate static func submitIfDeletionCurrent(accountId: Int, expected: UUID?,
                                                     _ start: () -> Bool) -> Bool {
        guard receiptLock.try() else { return false }
        defer { receiptLock.unlock() }
        guard deletions[accountId] == expected else { return false }
        return start()
    }

    /// 注销清 MCP 全部持久账本（executed 防重＋收件箱死信＋
    /// 落盘失败计数）：都含日记衍生标识，遍历登记处前缀全清，
    /// 新增账本登记后自动跟上。
    static func clearExecutedForDeletedAccount(accountId: Int) {
        receiptLock.withLock {
            deletions[accountId] = UUID()
            for prefix in BearyMCPPersistentKeys.allPrefixes {
                UserDefaults.standard.removeObject(forKey: prefix + "\(accountId)")
            }
        }
    }

    private static func executedKey(accountId: Int) -> String {
        BearyMCPPersistentKeys.executedPrefix + "\(accountId)"
    }

    private static func executedResult(accountId: Int, commandId: String) -> [String: Any]? {
        guard let store = UserDefaults.standard.dictionary(forKey: executedKey(accountId: accountId)),
              let record = store[commandId] as? [String: Any],
              let json = record["result"] as? String,
              let data = json.data(using: .utf8),
              let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return result
    }

    /// 去重记录只留状态与标识：正文/标题/地点不进 UserDefaults 明文 plist。
    /// 回传失败重发的是脱敏结果，命令不会重复执行。
    private static func sanitizedForStorage(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, item) in dict where key != "content" && key != "title" && key != "location_name" {
                out[key] = sanitizedForStorage(item)
            }
            return out
        }
        if let array = value as? [Any] { return array.map(sanitizedForStorage) }
        return value
    }

    // Rejected writes and reads need live admission even at ledger publication.
    private static func recordExecuted(accountId: Int, commandId: String, result: [String: Any],
                                       deletion: UUID?, mayRecord: () -> Bool) {
        let stored = sanitizedForStorage(result) as? [String: Any] ?? [:]
        guard let data = try? JSONSerialization.data(withJSONObject: stored),
              let json = String(data: data, encoding: .utf8) else { return }
        receiptLock.lock()
        defer { receiptLock.unlock() }
        guard deletions[accountId] == deletion else { return }
        var store = UserDefaults.standard.dictionary(forKey: executedKey(accountId: accountId)) ?? [:]
        store[commandId] = ["result": json, "ts": Date().timeIntervalSince1970]
        // 只留最近 300 条，防 UserDefaults 无限涨。
        if store.count > 300 {
            let sorted = store.sorted {
                (($0.value as? [String: Any])?["ts"] as? Double ?? 0)
                    < (($1.value as? [String: Any])?["ts"] as? Double ?? 0)
            }
            for (key, _) in sorted.prefix(store.count - 300) {
                store.removeValue(forKey: key)
            }
        }
        guard mayRecord() else { return }
        UserDefaults.standard.set(store, forKey: executedKey(accountId: accountId))
    }

    static func stringValue(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }
}

// MARK: - 指令执行器（同步本地操作，回传在清除租约外）

enum BearyMCPCommandExecutor {

    typealias ResultDict = [String: Any]

    /// MCP has no guest authority. Freeze the actual login and physical
    /// clear admission before claiming a command, including same-ID relogin.
    struct FavoriteCommandScope {
        fileprivate let origin: BearyMCPExecutionGate
        // Installed only on a single synchronous command's copy of the scope.
        // Includes partially applied writes. Never infer this from a wire result.
        fileprivate var didWrite: (() -> Void)?
        fileprivate var didRead: ((ResultProof) -> Void)?
        var accountId: Int { origin.accountId }
        let owner: BearyBookmarkProjection.Owner
        let admission: UUID
        let clearEpoch: Int
        let purgeGeneration: Int
        let deletion: UUID?

        fileprivate init(origin: BearyMCPExecutionGate) {
            self.origin = origin
            deletion = origin.deletion
            owner = origin.bookmarkOwner
            admission = origin.admission
            clearEpoch = origin.clearEpoch
            purgeGeneration = origin.purgeGeneration
        }

        // Safe inside the bookmark lock: never call remoteAdmission there.
        func identityIsCurrent() -> Bool {
            accountId > 0 && owner.accountId == accountId
                && origin.owner == .current
                && SessionManager.shared.currentUser?.id == accountId
                && BearyBookmarkStore.currentOwner() == owner
                && BearyCloudKitCheckpointStore.currentClearEpoch == clearEpoch
                && BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purgeGeneration
        }

        func ownerIsCurrent() -> Bool {
            // Called under existing store locks. Never load key files, the
            // cookie jar or the SDK from a writer's revision check.
            identityIsCurrent() && !SessionManager.shared.authUnknown
                && !SessionManager.shared.cloudSessionExpired && SessionManager.shared.identityResolved
                && origin.stillAdmitted
        }

        // Original ledger only. This check never authorizes dispatch or a reply.
        func receiptScopeIsCurrent() -> Bool {
            accountId > 0 && owner.accountId == accountId
                && BearyMCPCommandSync.deletionRevision(accountId: accountId) == deletion
                && origin.storageIsCurrent
        }

        private func admitted() -> Bool {
            identityIsCurrent() && BearyMCPCommandSync.deletionRevision(accountId: accountId) == deletion
                && BearyBookmarkSyncStore.remoteAdmissionIsCurrent(admission)
        }

        var authorization: BearyAPI.MCPRequestAuthorization { origin.authorization(while: admitted) }

        func isCurrent() -> Bool {
            admitted() && origin.canRun()
        }
    }

    static func isFavoriteUpdate(type: String, payload: [String: Any]) -> Bool {
        (type == "update" || type == "update_entry")
            && bool((payload["patch"] as? [String: Any]) ?? payload, ["favorite", "favourite", "bookmarked"]) != nil
    }


    static func isSnapshotCommand(type: String) -> Bool {
        type == "list_snapshots" || type == "restore_snapshot"
    }

    static func reader(type: String, payload: ResultDict, accountId: Int) -> (([Entry]) -> ResultDict)? {
        switch type {
        case "search", "search_diary_entries": return { search(payload: payload, accountId: accountId, rows: $0) }
        case "get", "get_entry": return { get(payload: payload, accountId: accountId, rows: $0) }
        case "list_books": return { listBooks(accountId: accountId, entries: $0) }
        case "list_tags": return { listTags(entries: $0) }
        case "stats": return { stats(accountId: accountId, entries: $0) }
        case "list_comments": return { listComments(payload: payload, accountId: accountId, rows: $0) }
        default: return nil
        }
    }

    static func execute(commandId: String, type: String, payload: [String: Any],
                        accountId: Int, favoriteScope: FavoriteCommandScope) -> ResultDict? {
        guard favoriteScope.accountId == accountId, favoriteScope.isCurrent() else { return nil }
        if let build = reader(type: type, payload: payload, accountId: accountId) {
            guard let proof = ResultProof.capture(accountId: accountId, command: type), let rows = proof.entries() else {
                return notFound
            }
            favoriteScope.didRead?(proof)
            return build(rows)
        }
        switch type {
        case "update", "update_entry":
            return update(payload: payload, accountId: accountId, favoriteScope: favoriteScope)
        case "delete", "delete_entry":
            return delete(payload: payload, accountId: accountId, scope: favoriteScope)
        case "restore", "restore_entry":
            return restore(payload: payload, accountId: accountId, scope: favoriteScope)
        case "add_comment":
            return addComment(commandId: commandId, payload: payload, accountId: accountId, scope: favoriteScope)
        case "delete_comment":
            return deleteComment(payload: payload, accountId: accountId, scope: favoriteScope)
        case "list_snapshots":
            return verifiedSnapshotReply(type: type, payload: payload, previous: nil,
                                         accountId: accountId, scope: favoriteScope).result
        case "restore_snapshot":
            return restoreSnapshot(payload: payload, accountId: accountId, scope: favoriteScope)
        default:
            return failure("unsupported", "unsupported command type")
        }
    }

    // MARK: 通用

    private static func failure(_ error: String, _ message: String) -> ResultDict {
        ["ok": false, "error": error, "message": message]
    }

    private static var notFound: ResultDict { failure("not_found", "entry not found") }

    private static func string(_ payload: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            if let value = BearyMCPCommandSync.stringValue(payload[key]) { return value }
        }
        return nil
    }

    private static func int(_ payload: [String: Any], _ keys: [String]) -> Int? {
        for key in keys {
            if let number = payload[key] as? NSNumber { return number.intValue }
            if let text = payload[key] as? String, let value = Int(text) { return value }
        }
        return nil
    }

    private static func bool(_ payload: [String: Any], _ keys: [String]) -> Bool? {
        for key in keys {
            if let value = payload[key] as? Bool { return value }
            if let number = payload[key] as? NSNumber { return number.boolValue }
            if let text = payload[key] as? String {
                if text == "true" || text == "1" { return true }
                if text == "false" || text == "0" { return false }
            }
        }
        return nil
    }

    private static func stringArray(_ payload: [String: Any], _ keys: [String]) -> [String]? {
        for key in keys {
            if let array = payload[key] as? [String] { return array }
            if let array = payload[key] as? [Any] {
                return array.compactMap { BearyMCPCommandSync.stringValue($0) }
            }
            if let text = payload[key] as? String, !text.isEmpty { return [text] }
        }
        return nil
    }

    /// 可见篇：本地全量滤仅本机／暗格／上锁／示例，按 createdAt
    /// 倒序。回收站篇不在本地日文件里，天然不进。专家48第三批
    /// 隐私 d（Li 2026-12-20 定）：仅本机篇与暗格／上锁同口径，
    typealias ResultProof = BearyEntrySyncStore.MCPResultProof

    private static func visibleEntry(id: String, accountId: Int) -> Entry? {
        ResultProof.capture(accountId: accountId)?.entries()?.first(where: { $0.id == id })
    }

    // Only mutation receipts reach this point. A prior body cannot be
    // authorized by a different, currently visible row with the same ID.
    static func resultEntriesStillVisible(_ result: ResultDict, rows: [Entry], accountId: Int) -> Bool {
        if Set(result.keys) == ["ok", "entry"],
           let entry = result["entry"] as? ResultDict, let id = entry["id"] as? String,
           let row = rows.first(where: { $0.id == id }) {
            let fresh = entryDict(row, accountId: accountId, includeContent: true)
            return matchesReceipt(entry, current: fresh)
        }
        if Set(result.keys) == ["ok", "comment"],
           let comment = result["comment"] as? ResultDict, let id = comment["entry_id"] as? String,
           rows.contains(where: { $0.id == id }), let uuid = comment["id"] as? String,
           let live = BearyProfileAssetsStore.strictMCPComments(entryId: id, accountId: accountId)?
               .first(where: { $0.uuid == uuid }) {
            return matchesReceipt(comment, current: commentDict(live))
        }
        return result["deleted"] as? Bool == true && result["id"] is String
            && Set(result.keys) == ["ok", "id", "deleted"]
    }

    private static func matchesReceipt(_ stored: ResultDict, current: ResultDict) -> Bool {
        var expected = current
        for key in ["content", "location_name", "title"] where stored[key] == nil {
            expected.removeValue(forKey: key)
        }
        return NSDictionary(dictionary: stored).isEqual(to: expected)
    }

    /// Only actual current primary, unique live occurrence and authoritative
    /// exposure proof can authorize a bookmark command or its response.
    private static func favoriteEntry(id: String, accountId: Int,
                                      scope: FavoriteCommandScope) -> (Entry, BearyBookmarkStore.CardPrivacyProof)? {
        guard scope.accountId == accountId, scope.isCurrent(), !id.isEmpty,
              let privacy = BearyBookmarkStore.CardPrivacyProof.current(accountId: accountId),
              let rows = BearyEntrySyncStore.strictReceiptEntries(accountId: accountId, matching: [id]),
              rows.count == 1, let entry = rows.first, entry.id == id,
              BearyMCPEntryVisibility.isVisible(entry, sampleEntryIds: Entry.sampleEntryIds),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                expectedSequence: privacy.trashSequence, expectedPublication: privacy.publication), !trash.contains(id),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId), !blocked.contains(id),
              privacy.isCurrent(), scope.isCurrent() else { return nil }
        return (entry, privacy)
    }

    /// Both new acknowledgements and cached replays use the same readback.
    /// The requested bit is never copied into a successful response.
    static func verifiedFavoriteReply(payload: [String: Any], accountId: Int, scope: FavoriteCommandScope,
                                      includeContent: Bool) -> (result: ResultDict, privacy: BearyBookmarkStore.CardPrivacyProof?) {
        let patch = (payload["patch"] as? [String: Any]) ?? payload
        guard let id = string(payload, ["entry_id", "id"]) ?? string(patch, ["entry_id", "id"]),
              let desired = bool(patch, ["favorite", "favourite", "bookmarked"]) else {
            return (failure("invalid_argument", "entry_id required"), nil)
        }
        guard let (entry, privacy) = favoriteEntry(id: id, accountId: accountId, scope: scope) else { return (notFound, nil) }
        guard let actual = BearyBookmarkSyncStore.confirmedBookmarkState(entryId: id, accountId: accountId,
            admission: scope.admission, mayRead: { scope.ownerIsCurrent() }) else {
            return (failure("write_failed", "local bookmark state unavailable"), nil)
        }
        guard actual == desired else { return (failure("conflict", "bookmark state changed"), nil) }
        let result = entryDict(entry, accountId: accountId, includeContent: includeContent, confirmedFavorite: actual)
        guard privacy.isCurrent(), scope.isCurrent() else { return (notFound, nil) }
        guard BearyBookmarkSyncStore.confirmedBookmarkState(entryId: id, accountId: accountId,
            admission: scope.admission, mayRead: { scope.ownerIsCurrent() }) == actual,
            privacy.isCurrent(), scope.isCurrent() else { return (failure("conflict", "bookmark state changed"), nil) }
        return (["ok": true, "entry": result], privacy)
    }

    private static func version(of entry: Entry) -> Int {
        entry.updatedAt ?? entry.createdAt ?? 0
    }

    /// base_version 冲突判定：payload 带了才比；数字比 version，
    /// 字符串既可比 version 也可比内容指纹。
    private static func hasConflict(payload: [String: Any], entry: Entry) -> Bool {
        guard let raw = payload["base_version"] ?? payload["baseVersion"] else { return false }
        if raw is NSNull { return false }
        if let number = raw as? NSNumber { return number.intValue != version(of: entry) }
        if let text = raw as? String {
            if text == String(version(of: entry)) { return false }
            if text == BearyEntrySyncStore.contentFingerprint(entry) { return false }
            return true
        }
        return true
    }

    private static func dayKey(of entry: Entry) -> String? {
        guard let createdAt = entry.createdAt else { return nil }
        return BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName)
    }

    private static func entryDict(_ entry: Entry, accountId: Int, includeContent: Bool, confirmedFavorite: Bool? = nil,
                                  sourceBooks: BearyDiaryBookStore.State? = nil) -> ResultDict {
        var dict: ResultDict = [
            "id": entry.id ?? "",
            "title": entry.title ?? "",
            "tags": entry.tags ?? [],
            "created_at": entry.createdAt ?? 0,
            "updated_at": entry.updatedAt ?? entry.createdAt ?? 0,
            "version": version(of: entry),
            "base_version": version(of: entry),
            "pinned": entry.isPinned,
            "favorite": confirmedFavorite ?? entry.id.map { BearyBookmarkStore.isBookmarked(entryId: $0, accountId: accountId) } ?? false,
            "image_count": entry.images?.count ?? 0,
        ]
        if let day = dayKey(of: entry) { dict["date"] = day }
        if includeContent { dict["content"] = entry.content ?? "" }
        if let location = entry.locationName, !location.isEmpty {
            dict["location_name"] = location
        }
        if let weather = entry.weather, !weather.isEmpty { dict["weather"] = weather }
        if let temperature = entry.temperatureC { dict["temperature_c"] = temperature }
        if let entryId = entry.id,
           let source = sourceBooks ?? BearyDiaryBookStore.completeExportState(accountId: accountId),
           let bookId = source.assignments[entryId] {
            dict["book_id"] = bookId
            if let book = source.books.first(where: { $0.id == bookId }) {
                dict["book_name"] = book.name
            }
        }
        return dict
    }

    private static func kickSync(accountId: Int) {
        DispatchQueue.main.async {
            guard SessionManager.shared.currentUser?.id == accountId else { return }
            BearyEntrySync.shared.kickForCurrentUser(reason: .save)
        }
    }

    private static func kickProfileAssets(accountId: Int) {
        DispatchQueue.main.async {
            guard SessionManager.shared.currentUser?.id == accountId else { return }
            BearyEntrySync.shared.kickProfileAssetsForCurrentUser()
        }
    }

    // MARK: 查类

    private static func search(payload: [String: Any], accountId: Int, rows: [Entry]) -> ResultDict {
        guard let sourceBooks = BearyDiaryBookStore.completeExportState(accountId: accountId) else { return notFound }
        var entries = rows
        if let query = string(payload, ["query", "keyword", "q"])?.lowercased(),
           !query.isEmpty {
            entries = entries.filter { entry in
                (entry.title ?? "").lowercased().contains(query)
                    || (entry.content ?? "").lowercased().contains(query)
                    || (entry.tags ?? []).contains { $0.lowercased().contains(query) }
                    || (entry.locationName ?? "").lowercased().contains(query)
            }
        }
        if let tag = string(payload, ["tag"])?.lowercased(), !tag.isEmpty {
            entries = entries.filter {
                ($0.tags ?? []).contains { $0.lowercased() == tag }
            }
        }
        if let bookId = string(payload, ["book_id", "bookId"]), !bookId.isEmpty {
            let assignments = sourceBooks.assignments
            entries = entries.filter { assignments[$0.id ?? ""] == bookId }
        } else if let bookName = string(payload, ["book_name", "bookName"]), !bookName.isEmpty {
            let state = sourceBooks
            let bookId = state.books.first(where: { $0.name == bookName })?.id
            entries = entries.filter {
                bookId != nil && state.assignments[$0.id ?? ""] == bookId
            }
        }
        let date = string(payload, ["date"])?.nilIfEmpty
        let from = string(payload, ["from", "start_date", "date_from"])?.nilIfEmpty
        let to = string(payload, ["to", "end_date", "date_to"])?.nilIfEmpty
        if date != nil || from != nil || to != nil {
            entries = entries.filter { entry in
                let day = dayKey(of: entry)
                if let date, day != date { return false }
                if let from, (day ?? "") < from { return false }
                if let to, (day ?? "9999-99-99") > to { return false }
                return true
            }
        }
        if let pinned = bool(payload, ["pinned"]) {
            entries = entries.filter { $0.isPinned == pinned }
        }
        // One display snapshot per read. Filtering and the returned page must agree.
        lazy var bookmarks = BearyBookmarkStore.bookmarks(accountId: accountId)
        if let favorite = bool(payload, ["favorite", "favourite", "bookmarked"]) {
            entries = entries.filter { BearyBookmarkProjection.contains($0.id, in: bookmarks) == favorite }
        }
        let total = entries.count
        let offset = max(0, int(payload, ["offset"]) ?? 0)
        let limit = min(max(int(payload, ["limit"]) ?? 20, 1), 50)
        let page = Array(entries.dropFirst(offset).prefix(limit))
        return [
            "ok": true,
            "total": total,
            "offset": offset,
            "entries": page.map {
                entryDict($0, accountId: accountId, includeContent: true,
                          confirmedFavorite: BearyBookmarkProjection.contains($0.id, in: bookmarks),
                          sourceBooks: sourceBooks)
            },
        ]
    }

    private static func get(payload: [String: Any], accountId: Int, rows: [Entry]) -> ResultDict {
        guard let sourceBooks = BearyDiaryBookStore.completeExportState(accountId: accountId) else { return notFound }
        guard let id = string(payload, ["entry_id", "id"]), !id.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        guard let entry = rows.first(where: { $0.id == id }) else { return notFound }
        return ["ok": true, "entry": entryDict(entry, accountId: accountId, includeContent: true, sourceBooks: sourceBooks)]
    }

    private static func listBooks(accountId: Int, entries: [Entry]) -> ResultDict {
        guard let sourceBooks = BearyDiaryBookStore.completeExportState(accountId: accountId) else { return notFound }
        var counts: [String: Int] = [:]
        for entry in entries {
            if let book = sourceBooks.assignments[entry.id ?? ""] { counts[book, default: 0] += 1 }
        }
        let books = sourceBooks.books.map { book -> ResultDict in
            ["id": book.id, "name": book.name, "entry_count": counts[book.id] ?? 0]
        }
        return ["ok": true, "books": books]
    }

    private static func listTags(entries: [Entry]) -> ResultDict {
        var counts: [String: Int] = [:]
        for entry in entries {
            for tag in entry.tags ?? [] where !tag.isEmpty {
                counts[tag, default: 0] += 1
            }
        }
        let tags = counts
            .map { ["tag": $0.key, "count": $0.value] as ResultDict }
            .sorted {
                let a = $0["count"] as? Int ?? 0
                let b = $1["count"] as? Int ?? 0
                if a != b { return a > b }
                return ($0["tag"] as? String ?? "") < ($1["tag"] as? String ?? "")
            }
        return ["ok": true, "tags": tags]
    }

    private static func stats(accountId: Int, entries: [Entry]) -> ResultDict {
        guard let sourceBooks = BearyDiaryBookStore.completeExportState(accountId: accountId) else { return notFound }
        let bookmarks = entries.isEmpty ? [:] : BearyBookmarkStore.bookmarks(accountId: accountId)
        var days = Set<String>()
        var tags = Set<String>()
        var totalChars = 0, pinnedCount = 0, favoriteCount = 0
        for entry in entries {
            if let day = dayKey(of: entry) { days.insert(day) }
            tags.formUnion(entry.tags ?? [])
            totalChars += BearyText.plainTextWithoutInlineTokens(entry.content ?? "").count
            if entry.isPinned { pinnedCount += 1 }
            if BearyBookmarkProjection.contains(entry.id, in: bookmarks) { favoriteCount += 1 }
        }
        // 连续天数锚点与 dayKey 同源：最新可见篇时区（R3-05-01，
        // 此前锚北京日与各篇时区日桶混算会凭空断/多一天）；无篇回北京。
        let calendar = BearyBeijingDay.calendar(tzName: entries.first?.tzName)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        var cursor = calendar.startOfDay(for: Date())
        if !days.contains(formatter.string(from: cursor)) {
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }
        var streak = 0
        while days.contains(formatter.string(from: cursor)) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        var result: ResultDict = [
            "ok": true,
            // 口径标注：MCP 只计可见篇（上锁/暗格/仅本机/占位不计），
            // 与 App 个人页 countable（含上锁）不同，免 Agent 误读（R3-05-03）。
            "scope": "visible_only_excluding_locked_vault_device_only",
            "total_entries": entries.count,
            "total_chars": totalChars,
            "days_written": days.count,
            "current_streak_days": streak,
            "book_count": sourceBooks.books.count,
            "tag_count": tags.count,
            "pinned_count": pinnedCount,
            "favorite_count": favoriteCount,
        ]
        if let first = days.min() { result["first_date"] = first }
        if let last = days.max() { result["last_date"] = last }
        return result
    }

    // MARK: 写类

    private static func update(payload: [String: Any], accountId: Int, favoriteScope: FavoriteCommandScope) -> ResultDict {
        let patch = (payload["patch"] as? [String: Any]) ?? payload
        guard let id = string(payload, ["entry_id", "id"]) ?? string(patch, ["entry_id", "id"]),
              !id.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        let requestedFavorite = bool(patch, ["favorite", "favourite", "bookmarked"])
        let entry: Entry
        if requestedFavorite != nil {
            guard let (strictEntry, _) = favoriteEntry(id: id, accountId: accountId, scope: favoriteScope) else { return notFound }
            entry = strictEntry
        } else {
            guard let visible = visibleEntry(id: id, accountId: accountId) else { return notFound }
            entry = visible
        }
        if hasConflict(payload: payload, entry: entry) || hasConflict(payload: patch, entry: entry) {
            return failure("conflict", "entry changed since base_version")
        }
        // 日记本目标先校验（不存在不落任何改动）。
        var bookTarget: String??
        if patch["book_id"] is NSNull || patch["bookId"] is NSNull {
            bookTarget = .some(nil)
        } else if let bookId = string(patch, ["book_id", "bookId"]), !bookId.isEmpty {
            guard BearyDiaryBookStore.loadBooks(accountId: accountId)
                .contains(where: { $0.id == bookId }) else {
                return failure("book_not_found", "diary book not found")
            }
            bookTarget = .some(bookId)
        } else if let bookName = string(patch, ["book_name", "bookName"]), !bookName.isEmpty {
            guard let book = BearyDiaryBookStore.loadBooks(accountId: accountId)
                .first(where: { $0.name == bookName }) else {
                return failure("book_not_found", "diary book not found")
            }
            bookTarget = .some(book.id)
        }
        // 置顶名额（免费 3 篇，与批量置顶同口径）。
        if let pinned = bool(patch, ["pinned"]), pinned, !entry.isPinned,
           !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            guard let eligible = ResultProof.capture(accountId: accountId)?.entries() else { return notFound }
            let pinnedCount = eligible.filter { $0.isPinned }.count
            if pinnedCount >= BearyDiaryPin.maxPinnedCount {
                return failure("pin_limit", "pinned limit reached")
            }
        }
        var updated = entry
        if let title = string(patch, ["title"]) { updated.title = title }
        if let content = string(patch, ["content"]) { updated.content = content }
        if let tags = stringArray(patch, ["tags"]) {
            // N108：超长/空白/#only 标签明说 invalid_argument，不静默丢。
            guard tags.allSatisfy({ $0.normalizedTag != nil }) else {
                return failure("invalid_argument", "tags must be 1-20 characters")
            }
            updated.tags = tags.normalizedTags
        }
        if let location = string(patch, ["location_name", "locationName", "location"]) {
            updated.locationName = location.nilIfEmpty
        }
        if let pinned = bool(patch, ["pinned"]) {
            updated.pinned = pinned ? 1 : 0
            updated.pinnedAt = pinned ? Date.nowMs : nil
        }
        var dateMoved = false
        if let date = string(patch, ["date"]), !date.isEmpty,
           let createdAt = entry.createdAt {
            guard let moved = BearyMCPDateMove.movingCreatedAt(createdAt, toDate: date, tzName: entry.tzName, strict: true) else {
                return failure("invalid_argument", "date must be yyyy-MM-dd")
            }
            if moved != createdAt {
                updated.createdAt = moved
                if updated.publishAt != nil { updated.publishAt = moved }
                dateMoved = true
            }
        }
        // A favorite is a side table. A favorite-only update must not
        // overwrite the entire diary just to touch a bookmark. Mixed updates
        // use the same actual serialized writer and a fresh entry proof.
        let hasPrimaryPatch = string(patch, ["title"]) != nil || string(patch, ["content"]) != nil
            || stringArray(patch, ["tags"]) != nil
            || string(patch, ["location_name", "locationName", "location"]) != nil
            || bool(patch, ["pinned"]) != nil || dateMoved
        if let favorite = requestedFavorite {
            return commitFavoriteUpdate(favorite, original: entry, updated: updated,
                hasPrimaryPatch: hasPrimaryPatch, dateMoved: dateMoved, bookTarget: bookTarget,
                payload: payload, accountId: accountId, scope: favoriteScope)
        }
        // 写边界复核（专家 G 组 28 MCP）：非收藏 update 与收藏
        // 路径同口径，磁盘写队列内重读当前行校验可见性＋整行
        // 基线后才落盘，陈旧快照不再覆写 intervening 上锁／
        // 编辑（旧路先读快照、队列外整篇 upsert，竞态可解开
        // 刚上的锁并回显正文）。
        return commitPlainUpdate(original: entry, updated: updated,
            dateMoved: dateMoved, bookTarget: bookTarget,
            accountId: accountId, scope: favoriteScope)
    }

    /// 非收藏 update 的提交：与 commitFavoriteUpdate 同一条
    /// 磁盘写队列、同一套基线证明，只是不碰收藏侧表。改日期
    /// 跨日文件走 upsert 的 removeFromOtherDays（先落新日再摘
    /// 旧日），不再先删旧日再 upsert 回滚。
    private static func commitPlainUpdate(original: Entry, updated: Entry,
        dateMoved: Bool, bookTarget: String??, accountId: Int,
        scope: FavoriteCommandScope) -> ResultDict {
        guard let id = original.id else { return notFound }
        var result = failure("conflict", "entry changed since base_version")
        let accepted = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
            guard scope.origin.stillAdmitted else { result = notFound; return false }
            guard let current = visibleEntry(id: id, accountId: accountId) else {
                result = notFound
                return false
            }
            guard exactEntryBaseline(current, original) else {
                result = failure("conflict", "entry changed since base_version")
                return false
            }
            if let targetBookId = bookTarget, let targetBookId,
               !BearyDiaryBookStore.loadBooks(accountId: accountId)
                   .contains(where: { $0.id == targetBookId }) {
                result = failure("book_not_found", "diary book not found")
                return false
            }
            var updated = updated
            updated.updatedAt = Date.nowMs
            updated.localOrigin = true
            if (current.content ?? "") != (updated.content ?? "") || (current.title ?? "") != (updated.title ?? "") {
                guard BearySnapshotCache.recordLocalSnapshotVerified(accountId: accountId, entryId: id,
                    title: current.title, content: current.content ?? "",
                    editClearTicket: scope.origin.localTicket, authorized: { scope.ownerIsCurrent() },
                    didWrite: scope.didWrite) else {
                    result = failure("write_failed", "local snapshot backup failed")
                    return false
                }
            }
            guard scope.origin.stillAdmitted, let rechecked = visibleEntry(id: id, accountId: accountId),
                  exactEntryBaseline(rechecked, current) else { result = notFound; return false }
            guard BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: updated,
                removeFromOtherDays: dateMoved, primaryVerifiedRows: { _ in scope.didWrite?() }) else {
                result = failure("write_failed", "local write failed")
                return false
            }
            if let targetBookId = bookTarget {
                let previousBook = BearyDiaryBookStore.bookId(forEntryId: id, accountId: accountId)
                if !BearyDiaryBookStore.assign(accountId: accountId, entryId: id, bookId: targetBookId) {
                    _ = BearyDiaryBookStore.assign(accountId: accountId, entryId: id, bookId: previousBook)
                    // 队列内回滚到改前整行（基线已证当前行即
                    // updated，不盖 intervening 改动）。
                    _ = BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: original,
                        removeFromOtherDays: dateMoved)
                    result = failure("write_failed", "local write failed")
                    return false
                }
            }
            let saved = visibleEntry(id: id, accountId: accountId) ?? updated
            result = ["ok": true, "entry": entryDict(saved, accountId: accountId, includeContent: true)]
            return true
        }
        if accepted { kickSync(accountId: accountId) }
        return result
    }

    /// Compare the complete decoded row, not just the sync fingerprint
    /// (which intentionally excludes local privacy/pin/other fields).
    private static func encodedEntry(_ entry: Entry) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(entry)
    }

    private static func exactEntryBaseline(_ lhs: Entry, _ rhs: Entry) -> Bool {
        guard let left = encodedEntry(lhs), let right = encodedEntry(rhs) else { return false }
        return left == right
    }

    private static func exactEntryDigest(_ entry: Entry) -> String? {
        encodedEntry(entry).map { BearyCrypto.sha256Hex($0) }
    }

    /// One existing diary serialization lane for the complete local command.
    /// This is not a cross-store transaction: already verified sub-commits
    /// are reported on failure, never blindly rolled back over newer data.
    private static func commitFavoriteUpdate(_ desired: Bool, original: Entry, updated: Entry,
        hasPrimaryPatch: Bool, dateMoved: Bool, bookTarget: String??, payload: [String: Any],
        accountId: Int, scope: FavoriteCommandScope) -> ResultDict {
        guard let id = original.id else { return notFound }
        if !hasPrimaryPatch, bookTarget == nil {
            // Pure bookmark commands need no diary write sequence or disk
            // publication. The shared bookmark lock and live privacy proof
            // validate the same original row at the actual set boundary.
            return commitFavorite(desired, id: id, payload: payload, accountId: accountId,
                scope: scope, expectedEntry: original)
        }
        var result = failure("conflict", "entry changed since base_version")
        var committedFields: [String] = []
        var uncertainFields: [String] = []
        let accepted = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
            // This proof is *inside* the real disk queue. No stale `updated`
            // captured earlier may overwrite an intervening edit/lock/clear.
            guard let (current, privacy) = favoriteEntry(id: id, accountId: accountId, scope: scope),
                  exactEntryBaseline(current, original), privacy.isCurrent(), scope.isCurrent() else { return false }
            var expected = current
            if hasPrimaryPatch {
                expected = updated
                expected.updatedAt = Date.nowMs
                expected.localOrigin = true
                expected = BearyClockClamp.entry(expected)
                guard privacy.isCurrent(), scope.isCurrent() else { return false }
                if (current.title ?? "") != (expected.title ?? "") || (current.content ?? "") != (expected.content ?? "") {
                    guard BearySnapshotCache.recordLocalSnapshotVerified(accountId: accountId, entryId: id,
                        title: current.title, content: current.content ?? "",
                        editClearTicket: scope.origin.localTicket,
                        authorized: {
                            scope.ownerIsCurrent()
                                && BearyPeoplePublicationFence.shared.current() == privacy.publication
                                && BearyTrashSyncStore.currentWriteSequence() == privacy.trashSequence
                                && BearyTombstoneStore.currentPeopleExposureRevision() == privacy.tombstoneRevision
                        }, didWrite: scope.didWrite) else {
                        result = failure("write_failed", "local snapshot backup failed")
                        return false
                    }
                }
                guard privacy.isCurrent(), scope.isCurrent(),
                      let (rechecked, liveProof) = favoriteEntry(id: id, accountId: accountId, scope: scope),
                      exactEntryBaseline(rechecked, current), liveProof.isCurrent(), scope.isCurrent() else { return false }
                // Existing shared edit writer stages the new day before
                // removing the old date copy; never delete old then rollback.
                uncertainFields = ["entry"]
                guard BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: expected,
                    removeFromOtherDays: dateMoved, primaryVerifiedRows: { _ in scope.didWrite?() }),
                    let (saved, proof) = favoriteEntry(id: id, accountId: accountId, scope: scope),
                    saved.createdAt == expected.createdAt, saved.updatedAt == expected.updatedAt,
                    saved.tzName == expected.tzName, saved.pinned == expected.pinned, saved.pinnedAt == expected.pinnedAt,
                    BearyEntrySyncStore.contentFingerprint(saved) == BearyEntrySyncStore.contentFingerprint(expected),
                    proof.isCurrent(), scope.isCurrent() else {
                    result = failure("write_failed", "local entry write incomplete; bookmark not changed")
                    return false
                }
                committedFields.append("entry")
                uncertainFields = []
                expected = saved
            }
            if let target = bookTarget {
                guard let (beforeBook, proof) = favoriteEntry(id: id, accountId: accountId, scope: scope),
                      exactEntryBaseline(beforeBook, expected), proof.isCurrent(), scope.isCurrent(),
                      let books = BearyDiaryBookStore.completeExportState(accountId: accountId),
                      target == nil || books.books.contains(where: { $0.id == target }),
                      scope.origin.stillAdmitted else {
                    result = failure("conflict", "entry or book changed; bookmark not changed")
                    return false
                }
                uncertainFields = ["book"]
                guard BearyDiaryBookStore.assign(accountId: accountId, entryId: id, bookId: target,
                    didWrite: { scope.didWrite?() }),
                      let saved = BearyDiaryBookStore.completeExportState(accountId: accountId),
                      saved.assignments[id] == target, saved.assignmentUpdatedAt[id] != nil,
                      proof.isCurrent(), scope.isCurrent() else {
                    result = failure("write_failed", "local book write incomplete; bookmark not changed")
                    return false
                }
                committedFields.append("book")
                uncertainFields = []
            }
            // commitFavorite rechecks the exact current row and exposure at
            // the actual bookmark boundary while still on this disk lane.
            uncertainFields = ["bookmark"]
            result = commitFavorite(desired, id: id, payload: payload, accountId: accountId,
                scope: scope, expectedEntry: expected)
            if (result["ok"] as? Bool) == true { uncertainFields = []; return true }
            return false
        }
        if !committedFields.isEmpty || !uncertainFields.isEmpty {
            // Uncertainty can trigger reconciliation, never a write receipt.
            kickSync(accountId: accountId)
        }
        if !accepted, !committedFields.isEmpty || !uncertainFields.isEmpty {
            // Only non-sensitive step names, never diary data. A command
            // terminal failure must not imply all earlier steps rolled back.
            result["partial"] = true
            result["committed_fields"] = committedFields
            result["unconfirmed_fields"] = uncertainFields
        } else if accepted, !committedFields.isEmpty {
            // Internal receipt metadata is retained for the executed ledger
            // and a later failed re-validation at the actual result send.
            // Success wire response is reconstructed from current state.
            result["committed_fields"] = committedFields
        }
        return result
    }

    private static func commitFavorite(_ desired: Bool, id: String, payload: [String: Any], accountId: Int,
                                       scope: FavoriteCommandScope, expectedEntry: Entry) -> ResultDict {
        guard let (current, privacy) = favoriteEntry(id: id, accountId: accountId, scope: scope),
              exactEntryBaseline(current, expectedEntry), privacy.isCurrent(), scope.isCurrent() else { return notFound }
        let mutation = BearyBookmarkSyncStore.setBookmarked(entryId: id, accountId: accountId,
            bookmarked: desired, admission: scope.admission, mayCommit: {
                // Only fast revision/fence getters inside the bookmark lock.
                BearyPeoplePublicationFence.shared.current() == privacy.publication
                    && BearyTrashSyncStore.currentWriteSequence() == privacy.trashSequence
                    && BearyTombstoneStore.currentPeopleExposureRevision() == privacy.tombstoneRevision
                    && scope.ownerIsCurrent()
            })
        switch mutation {
        case .failed:
            return failure("write_failed", "local bookmark write failed")
        case .changed(let actual), .unchanged(let actual):
            if case .changed = mutation { scope.didWrite?() }
            guard actual == desired, privacy.isCurrent(), scope.isCurrent() else {
                return failure("conflict", "bookmark state changed")
            }
        }
        if case .changed = mutation { kickSync(accountId: accountId) }
        return verifiedFavoriteReply(payload: payload, accountId: accountId, scope: scope, includeContent: true).result
    }

    private static func delete(payload: [String: Any], accountId: Int, scope: FavoriteCommandScope) -> ResultDict {
        guard let id = string(payload, ["entry_id", "id"]), !id.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        guard let entry = visibleEntry(id: id, accountId: accountId) else { return notFound }
        if hasConflict(payload: payload, entry: entry) {
            return failure("conflict", "entry changed since base_version")
        }
        // 写边界复核（专家 G 组 28 MCP）：队列内重读当前行，
        // 已上锁／暗格／仅本机降 not_found 不删，基线变了回
        // conflict，不拿陈旧快照删 intervening 状态。
        var outcome = failure("write_failed", "local write failed")
        var propagate = entry.isSyncable
        let ok = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
            guard scope.origin.stillAdmitted else { outcome = notFound; return false }
            guard let current = visibleEntry(id: id, accountId: accountId) else {
                outcome = notFound
                return false
            }
            guard exactEntryBaseline(current, entry) else {
                outcome = failure("conflict", "entry changed since base_version")
                return false
            }
            propagate = current.isSyncable
            let days = BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser)
            guard BearyTombstonePropagation.writeDeleteTombstone(
                accountId: accountId, entry: current, retentionDays: days) else { return false }
            outcome = ["ok": true, "id": id, "deleted": true]
            return true
        }
        guard ok else { return outcome }
        scope.didWrite?()
        BearyTombstonePropagation.noteDeleted(entryId: id, accountId: accountId, propagate: propagate)
        kickSync(accountId: accountId)
        return outcome
    }

    private static func restore(payload: [String: Any], accountId: Int, scope: FavoriteCommandScope) -> ResultDict {
        guard let id = string(payload, ["entry_id", "id"]), !id.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        if let entry = visibleEntry(id: id, accountId: accountId) {
            return ["ok": true, "entry": entryDict(entry, accountId: accountId, includeContent: true)]
        }
        guard let item = BearyTrashSyncStore.loadAll(accountId: accountId)?
            .first(where: { $0.id == id }),
              !item.isDeviceOnly, item.isContentVisible else {
            return notFound
        }
        // 写边界复核（专家 G 组 28 MCP）：队列内重读回收站条
        // 目与活篇——活篇已存在且可见即已恢复（幂等回显），
        // 活篇不可见（上锁／暗格／仅本机）降 not_found 绝不
        // 覆写；回收站条目已变不可见同样 not_found。落盘用
        // 队列内重读的条目，不用入口快照。
        var outcome = failure("write_failed", "local write failed")
        var propagate = item.isSyncable
        var wroteRestore = false
        let ok = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
            guard scope.origin.stillAdmitted else { outcome = notFound; return false }
            guard let primary = BearyEntrySyncStore.strictOrdinaryExportOwners(accountId: accountId,
                isCurrent: { scope.origin.stillAdmitted }) else { outcome = notFound; return false }
            if let live = primary.first(where: { $0.id == id }) {
                guard BearyMCPEntryVisibility.isVisible(live, sampleEntryIds: Entry.sampleEntryIds) else {
                    outcome = notFound
                    return false
                }
                outcome = ["ok": true, "entry": entryDict(live, accountId: accountId, includeContent: true)]
                return true
            }
            guard let currentItem = BearyTrashSyncStore.loadAll(accountId: accountId)?
                    .first(where: { $0.id == id }),
                  !currentItem.isDeviceOnly, currentItem.isContentVisible else {
                outcome = notFound
                return false
            }
            var entry = currentItem.entrySnapshot ?? entryFromTrashItem(currentItem)
            entry.deviceOnly = currentItem.isDeviceOnly ? true : nil
            if currentItem.isLocalOrigin { entry.localOrigin = true }
            entry.updatedAt = Date.nowMs
            propagate = currentItem.isSyncable
            guard BearyTombstonePropagation.writeRestore(
                accountId: accountId, entry: entry, didWrite: { scope.didWrite?() }) else { return false }
            wroteRestore = true
            let saved = visibleEntry(id: id, accountId: accountId) ?? entry
            outcome = ["ok": true, "entry": entryDict(saved, accountId: accountId, includeContent: true)]
            return true
        }
        guard ok else { return outcome }
        if wroteRestore {
            BearyTombstonePropagation.noteRestored(entryId: id, accountId: accountId, propagate: propagate)
            kickSync(accountId: accountId)
        }
        return outcome
    }

    private static func entryFromTrashItem(_ item: TrashItem) -> Entry {
        var entry = Entry()
        entry.id = item.id
        entry.content = item.content
        entry.title = item.title
        entry.images = item.imageKeys
        entry.createdAt = item.createdAt
        entry.publishAt = item.publishAt
        entry.tzName = item.tzName
        entry.visibility = item.visibility
        entry.isPublic = item.published == 1
        return entry
    }


    // MARK: 评论

    private static func commentDict(_ record: BearyCommentSyncRecord) -> ResultDict {
        [
            "id": record.uuid,
            "comment_id": record.uuid,
            "entry_id": record.entryId,
            "content": record.content,
            "created_at": record.createdAt,
            "has_image": record.imageHash != nil,
            "mcp_created": record.uuid.hasPrefix("mcp-"),
        ]
    }

    private static func addComment(commandId: String, payload: [String: Any],
                                   accountId: Int, scope: FavoriteCommandScope) -> ResultDict? {
        guard let entryId = string(payload, ["entry_id", "id"]), !entryId.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        guard visibleEntry(id: entryId, accountId: accountId) != nil else { return notFound }
        guard let content = string(payload, ["content", "text"]),
              !content.trimmed.isEmpty,
              content.count <= BearyProfileAssetsStore.commentMaxContentCount else {
            return failure("invalid_argument", "content required")
        }
        let proposed = BearyCommentSyncRecord(uuid: "mcp-" + commandId, entryId: entryId,
            content: content, imageHash: nil, createdAt: Int64(Date.nowMs), deleted: false)
        // 写边界复核（专家 G 组 28 MCP）：提交授权回调在评论
        // 存储锁内、落盘前重查篇仍可见，入口快照后上锁的篇
        // 不再被评论。
        guard scope.origin.stillAdmitted, let receipt = BearyProfileAssetsStore.commitMCPComment(
            .add, expected: proposed, accountId: accountId, clearTicket: scope.origin.localTicket,
            isAuthorized: { scope.origin.stillAdmitted
                && visibleEntry(id: entryId, accountId: accountId) != nil }) else { return nil }
        switch receipt {
        case .conflict:
            return failure("write_failed", "local write failed")
        case .changed(let record), .unchanged(let record):
            if case .changed = receipt {
                scope.didWrite?()
                kickProfileAssets(accountId: accountId)
            }
            return ["ok": true, "comment": commentDict(record)]
        }
    }

    private static func listComments(payload: [String: Any], accountId: Int, rows: [Entry]) -> ResultDict {
        guard let entryId = string(payload, ["entry_id", "id"]), !entryId.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        guard rows.contains(where: { $0.id == entryId }) else { return notFound }
        guard let comments = BearyProfileAssetsStore.strictMCPComments(entryId: entryId, accountId: accountId) else { return notFound }
        return ["ok": true, "comments": comments.map { commentDict($0) }]
    }

    private static func deleteComment(payload: [String: Any], accountId: Int, scope: FavoriteCommandScope) -> ResultDict? {
        guard let commentId = string(payload, ["comment_id", "id", "uuid"]), !commentId.isEmpty else {
            return failure("invalid_argument", "comment_id required")
        }
        // 只删 MCP 建的：uuid 前缀即凭证，非 MCP 评论一律拒绝。
        guard commentId.hasPrefix("mcp-") else {
            return failure("forbidden", "only MCP-created comments can be deleted")
        }
        guard let current = BearyProfileAssetsStore.completeExportSet(accountId: accountId) else { return nil }
        let matches = current.comments.filter { $0.uuid == commentId }
        guard matches.count == 1, let record = matches.first,
              ["entry_id", "entryId"].allSatisfy({ payload[$0] == nil || string(payload, [$0]) == record.entryId })
        else { return notFound }
        guard visibleEntry(id: record.entryId, accountId: accountId) != nil else { return notFound }
        guard scope.origin.stillAdmitted, let receipt = BearyProfileAssetsStore.commitMCPComment(
            .delete, expected: record, accountId: accountId, clearTicket: scope.origin.localTicket,
            isAuthorized: { scope.origin.stillAdmitted
                && visibleEntry(id: record.entryId, accountId: accountId) != nil }) else { return nil }
        switch receipt {
        case .conflict:
            return notFound
        case .changed, .unchanged:
            if case .changed = receipt {
                scope.didWrite?()
                kickProfileAssets(accountId: accountId)
            }
            return ["ok": true, "id": commentId, "deleted": true]
        }
    }

    // MARK: 快照

    private static func snapshotId(_ snapshot: BearyEntrySnapshot) -> String {
        if let id = snapshot.id { return String(id) }
        return "c-\(snapshot.createdAt ?? 0)"
    }

    private static func snapshotDict(_ snapshot: BearyEntrySnapshot) -> ResultDict {
        [
            "id": snapshotId(snapshot),
            "snapshot_id": snapshotId(snapshot),
            "entry_id": snapshot.entryId ?? "",
            "title": snapshot.title ?? "",
            "content": snapshot.content ?? "",
            "created_at": snapshot.createdAt ?? 0,
            "starred": snapshot.isStarred,
        ]
    }

    /// A list proof travels to the actual result-send boundary. Validate
    /// the same bytes, the same visible retention slice and parent diary.
    struct SnapshotCommandProof {
        let privacy: BearyBookmarkStore.CardPrivacyProof
        let receipt: BearySnapshotCache.MCPReadReceipt?
        let selected: [BearyEntrySnapshot]
        var restoreEntryId: String? = nil
        var restoreDigest: String? = nil

        func isCurrent(scope: FavoriteCommandScope) -> Bool {
            guard privacy.isCurrent(), scope.isCurrent() else { return false }
            if let id = restoreEntryId, let digest = restoreDigest {
                guard let (actual, currentPrivacy) = BearyMCPCommandExecutor.favoriteEntry(
                    id: id, accountId: scope.accountId, scope: scope),
                    BearyMCPCommandExecutor.exactEntryDigest(actual) == digest,
                    currentPrivacy.isCurrent() else { return false }
            }
            if let receipt {
                guard BearySnapshotCache.withCurrentMCPRead(receipt, action: {
                    Array($0.prefix(selected.count)) == selected
                }) == true else { return false }
            }
            return privacy.isCurrent() && scope.isCurrent()
        }
    }

    /// The executed ledger keeps this local-only exact digest, not the
    /// diary body. No historical id/version-only success can certify a row
    /// changed in the same millisecond or a different captured owner.
    private static let restoreReceiptKey = "_local_restore_receipt"

    private static func restoreReceipt(entry: Entry, scope: FavoriteCommandScope) -> ResultDict? {
        guard let digest = exactEntryDigest(entry), let id = entry.id else { return nil }
        return ["entry_id": id, "row_digest": digest, "version": version(of: entry),
                "account": scope.accountId, "auth": scope.owner.authEpoch,
                "session": scope.owner.sessionGeneration,
                "clear": scope.clearEpoch, "purge": scope.purgeGeneration,
                "admission": scope.admission.uuidString]
    }

    private static func matchingRestoreReceipt(_ value: Any?, entry: Entry,
                                               scope: FavoriteCommandScope) -> String? {
        guard let old = value as? ResultDict, let expected = restoreReceipt(entry: entry, scope: scope),
              let oldDigest = old["row_digest"] as? String,
              oldDigest == expected["row_digest"] as? String,
              old["entry_id"] as? String == entry.id,
              old["admission"] as? String == scope.admission.uuidString,
              int(old, ["version"]) == version(of: entry),
              int(old, ["account"]) == scope.accountId,
              int(old, ["auth"]) == scope.owner.authEpoch,
              int(old, ["session"]) == scope.owner.sessionGeneration,
              int(old, ["clear"]) == scope.clearEpoch,
              int(old, ["purge"]) == scope.purgeGeneration else { return nil }
        return oldDigest
    }

    static func snapshotEntryNoLongerVisible(type: String, payload: [String: Any],
                                               accountId: Int, scope: FavoriteCommandScope) -> Bool {
        let keys = type == "list_snapshots" ? ["entry_id", "id"] : ["entry_id"]
        guard let id = string(payload, keys), !id.isEmpty else { return false }
        return favoriteEntry(id: id, accountId: accountId, scope: scope) == nil
    }

    static func verifiedSnapshotReply(type: String, payload: [String: Any], previous: ResultDict?,
                                      accountId: Int, scope: FavoriteCommandScope)
        -> (result: ResultDict, proof: SnapshotCommandProof?) {
        let keys = type == "list_snapshots" ? ["entry_id", "id"] : ["entry_id"]
        guard let id = string(payload, keys), !id.isEmpty else {
            return (failure("invalid_argument", "entry_id required"), nil)
        }
        guard let (entry, privacy) = favoriteEntry(id: id, accountId: accountId, scope: scope) else { return (notFound, nil) }
        if type == "list_snapshots" {
            guard let current = BearySnapshotCache.readForMCP(accountId: accountId, entryId: id) else {
                return (failure("write_failed", "local snapshot state unavailable"), nil)
            }
            // No ambiguous same-ID snapshots, and no foreign or unowned
            // record may reach the MCP DTO.
            let ids = current.snapshots.map { snapshotId($0) }
            guard Set(ids).count == ids.count else { return (failure("conflict", "snapshot state ambiguous"), nil) }
            let limit = min(max(int(payload, ["limit"]) ?? 20, 1), 50)
            let selected = Array(current.snapshots.prefix(limit))
            let proof = SnapshotCommandProof(privacy: privacy, receipt: current.receipt, selected: selected)
            guard proof.isCurrent(scope: scope) else { return (notFound, nil) }
            return (["ok": true, "snapshots": selected.map { snapshotDict($0) }], proof)
        }
        // Only a prior *successful* restore can be re-acknowledged. Never
        // execute it again and never substitute a newer entry as its result.
        guard let stored = previous?["entry"] as? [String: Any], stored["id"] as? String == id,
              let oldVersion = int(stored, ["version"]), oldVersion == version(of: entry),
              let digest = matchingRestoreReceipt(previous?[restoreReceiptKey], entry: entry, scope: scope) else {
            // Includes old ledger formats with only id/version. Fail closed;
            // the cached command does not authorize a second restoration.
            return (failure("conflict", "restore receipt unavailable or entry changed"), nil)
        }
        let proof = SnapshotCommandProof(privacy: privacy, receipt: nil, selected: [],
            restoreEntryId: id, restoreDigest: digest)
        let result = entryDict(entry, accountId: accountId, includeContent: true)
        guard proof.isCurrent(scope: scope) else { return (notFound, nil) }
        return (["ok": true, "entry": result], proof)
    }

    private static func restoreSnapshot(payload: [String: Any], accountId: Int,
                                        scope: FavoriteCommandScope) -> ResultDict {
        guard let entryId = string(payload, ["entry_id"]), !entryId.isEmpty,
              let requested = string(payload, ["snapshot_id", "id"]), !requested.isEmpty else {
            return failure("invalid_argument", "entry_id and snapshot_id required")
        }
        guard let (original, initialPrivacy) = favoriteEntry(id: entryId, accountId: accountId, scope: scope) else { return notFound }
        guard !hasConflict(payload: payload, entry: original) else {
            return failure("conflict", "entry changed since base_version")
        }
        guard let captured = BearySnapshotCache.readForMCP(accountId: accountId, entryId: entryId),
              initialPrivacy.isCurrent(), scope.isCurrent() else { return notFound }
        let matching = captured.snapshots.filter { snapshotId($0) == requested }
        guard matching.count == 1, let selected = matching.first else {
            return failure("not_found", "snapshot not found")
        }
        var result = failure("conflict", "entry changed since base_version")
        var backedUp = false
        var primaryAttempted = false
        let accepted = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
            // Re-check the complete actual primary *inside* its normal serial
            // writer, after the snapshot read and any queued diary changes.
            guard let (current, privacy) = favoriteEntry(id: entryId, accountId: accountId, scope: scope),
                  exactEntryBaseline(current, original), !hasConflict(payload: payload, entry: current),
                  privacy.isCurrent(), scope.isCurrent() else { return false }
            return BearySnapshotCache.withCurrentMCPRead(captured.receipt, action: { rows in
                let currentRows = rows.filter { snapshotId($0) == requested }
                guard currentRows.count == 1, currentRows.first == selected,
                      privacy.isCurrent(), scope.isCurrent() else { return false }
                // Save and independently verify the actual prior version
                // before touching diary bytes, within its existing store queue.
                guard BearySyncConflictSnapshotStore.saveVerifiedConflictSnapshot(accountId: accountId,
                    entryId: entryId, content: current.content ?? "", title: current.title,
                    didWrite: {
                        backedUp = true
                        scope.didWrite?()
                    },
                    mayCommit: {
                        BearyPeoplePublicationFence.shared.current() == privacy.publication
                            && BearyTrashSyncStore.currentWriteSequence() == privacy.trashSequence
                            && BearyTombstoneStore.currentPeopleExposureRevision() == privacy.tombstoneRevision
                            && scope.ownerIsCurrent()
                    }) else {
                    result = failure("write_failed", "local snapshot backup failed")
                    return false
                }
                guard privacy.isCurrent(), scope.isCurrent(),
                      let (beforeWrite, liveProof) = favoriteEntry(id: entryId, accountId: accountId, scope: scope),
                      exactEntryBaseline(beforeWrite, current), liveProof.isCurrent(), scope.isCurrent() else { return false }
                var updated = beforeWrite
                updated.content = selected.content ?? ""
                if let title = selected.title { updated.title = title }
                updated.updatedAt = Date.nowMs
                updated.localOrigin = true
                updated = BearyClockClamp.entry(updated)
                guard scope.origin.stillAdmitted else { return false }
                primaryAttempted = true
                guard BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: updated,
                    primaryVerifiedRows: { _ in scope.didWrite?() }),
                      let (saved, savedProof) = favoriteEntry(id: entryId, accountId: accountId, scope: scope),
                      saved.createdAt == updated.createdAt, saved.updatedAt == updated.updatedAt,
                      saved.tzName == updated.tzName,
                      BearyEntrySyncStore.contentFingerprint(saved) == BearyEntrySyncStore.contentFingerprint(updated),
                      savedProof.isCurrent(), scope.isCurrent() else {
                    result = failure("write_failed", "local snapshot restore incomplete")
                    return false
                }
                let entryResult = entryDict(saved, accountId: accountId, includeContent: true)
                guard let receipt = restoreReceipt(entry: saved, scope: scope),
                      savedProof.isCurrent(), scope.isCurrent() else { return false }
                // Only this internal result enters the executed ledger. The
                // actual result sender reconstructs the authorized wire DTO
                // and never includes the local receipt/digest.
                result = ["ok": true, "entry": entryResult, restoreReceiptKey: receipt]
                return true
            }) == true
        }
        if primaryAttempted { kickSync(accountId: accountId) }
        if !accepted, backedUp || primaryAttempted {
            // Never roll an old row back across a concurrent writer. Only
            // non-sensitive step names describe actual/uncertain progress.
            result["partial"] = true
            result["committed_fields"] = backedUp ? ["conflict_snapshot"] : []
            result["unconfirmed_fields"] = primaryAttempted ? ["entry"] : []
        }
        return result
    }

}

/// 收件箱和 update 与读取日记使用同一时区。收件箱保留宽解析及失败保留原值，
/// update 仍严格校验；缺失或无效的旧时区沿用 BearyBeijingDay 的上海回退。
private enum BearyMCPDateMove {
    static func movingCreatedAt(_ createdAt: Int, toDate date: String, tzName: String?, strict: Bool) -> Int? {
        // 这里只解析年月日，不让目标时区的午夜跳时把输入改成别的日期。
        var parserCalendar = Calendar(identifier: .gregorian)
        parserCalendar.timeZone = TimeZone.gmt
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = parserCalendar
        formatter.timeZone = parserCalendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        guard let parsed = formatter.date(from: date) else { return nil }
        let target = formatter.string(from: parsed)
        guard !strict || target == date else { return nil }
        // 夏令时回拨时同一天可能有两个 01:30。原日不动，保留精确瞬间。
        if BearyBeijingDay.dayKey(ofMs: createdAt, tzName: tzName) == target { return createdAt }

        let calendar = BearyBeijingDay.calendar(tzName: tzName)
        let original = Date(millisecondsSince1970: createdAt)
        let clock = calendar.dateComponents([.hour, .minute, .second], from: original)
        var parts = parserCalendar.dateComponents([.year, .month, .day], from: parsed)
        parts.hour = clock.hour
        parts.minute = clock.minute
        parts.second = clock.second
        // 保留当地钟表时间，不累加从午夜起经过的秒数。跳时允许顺延，
        // 但整天缺失或顺延跨日时绝不把别的日期当作成功。
        guard let moved = calendar.date(from: parts),
              let seconds = Int(exactly: moved.timeIntervalSince1970.rounded()) else { return nil }
        let (whole, overflow) = seconds.multipliedReportingOverflow(by: 1_000)
        guard !overflow else { return nil }
        let millis = (createdAt % 1_000 + 1_000) % 1_000
        let (result, outOfBounds) = whole.addingReportingOverflow(millis)
        guard !outOfBounds, BearyBeijingDay.dayKey(ofMs: result, tzName: tzName) == target else { return nil }
        return result
    }
}
