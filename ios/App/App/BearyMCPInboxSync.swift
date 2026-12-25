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

final class BearyMCPInboxSync {
    static let shared = BearyMCPInboxSync()

    /// 落本地新篇后广播（时间线据此刷新；退役置位也发同一广播）。
    static let didLandNotification = Notification.Name("bearyMCPInboxDidLand")

    private let queue = DispatchQueue(label: "com.beary.mcpInboxSync")
    private var inFlight = false
    private var pendingKick = false

    private init() {}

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

    private static func hasActiveKey(userId: Int) -> Bool {
        (BearyMCPKeyMetadataCache.load(accountId: userId) ?? [])
            .contains { $0.revokedAt == nil }
    }

    // MARK: - 触发

    func kick(userId: Int) {
        // 专家48第三批5（Li 2026-12-20 定）：无未吊销 key 一律停——
        // 不拉收件箱队列、不启指令轮询、不跑存量扫入，并清掉排队
        // 中的待拉；重新加 key 后下一次 kick 自动恢复（设置页刷新
        // key 列表后会 kick）。key 元数据以本机缓存为准，在其他
        // 设备新建／吊销时进 MCP 设置页刷新缓存后生效。
        guard Self.hasActiveKey(userId: userId) else {
            BearyMCPCommandSync.shared.stopPolling(userId: userId)
            queue.async { [weak self] in self?.pendingKick = false }
            return
        }
        BearyMCPCommandSync.shared.kick(userId: userId)
        queue.async { [weak self] in
            guard let self = self else { return }
            guard !self.inFlight else {
                self.pendingKick = true
                return
            }
            self.inFlight = true
            self.drainInbox(userId: userId, landedAny: false)
        }
    }

    func kickForCurrentUser() {
        guard let userId = SessionManager.shared.currentUser?.id else { return }
        kick(userId: userId)
    }

    func noteLoggedOut() {
        BearyMCPCommandSync.shared.noteLoggedOut()
        queue.async { [weak self] in
            self?.pendingKick = false
        }
    }

    private func finish(userId: Int, landedAny: Bool) {
        if landedAny {
            DispatchQueue.main.async {
                BearyBroadcast.post(name: Self.didLandNotification, object: nil)
            }
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            self.inFlight = false
            guard self.pendingKick else { return }
            self.pendingKick = false
            guard let currentId = SessionManager.shared.currentUser?.id else { return }
            // 排队期间最后一把 key 被吊销：待拉作废，不再拉队列。
            guard Self.hasActiveKey(userId: currentId) else { return }
            self.inFlight = true
            self.drainInbox(userId: currentId, landedAny: false)
        }
    }

    // MARK: - 拉队列落本地 ACK

    /// 拉一页未消费队列：落本地成功才 ACK；ACK 失败不回滚本地，
    /// 下轮重拉同批（seed 幂等）再 ACK。队列拉空后接存量扫入。
    private func drainInbox(userId: Int, landedAny: Bool) {
        // 在途链中最后一把 key 被吊销：下一页起停拉（已落盘的
        // 篇不回滚，未 ACK 的留在服务端队列等重新加 key）。
        guard Self.hasActiveKey(userId: userId),
              SessionManager.shared.currentUser?.id == userId else {
            finish(userId: userId, landedAny: landedAny)
            return
        }
        BearyAPI.shared.mcpInboxList(limit: 50) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                // 服务端未部署（404）／离线：静默，不置退役标记。
                BearyLog.debug(tag: "BearyMCPInboxSync", "inbox list failed error=%@", error.localizedDescription)
                self.finish(userId: userId, landedAny: landedAny)
            case .success(let entries):
                // 请求在途时最后一把 key 被吊销：不落盘、不 ACK，
                // 整批留服务端队列等重新加 key。
                guard Self.hasActiveKey(userId: userId) else {
                    self.finish(userId: userId, landedAny: landedAny)
                    return
                }
                if entries.isEmpty {
                    self.sweepLegacyIfNeeded(userId: userId, landedAny: landedAny)
                    return
                }
                let landedIds = self.land(entries, userId: userId)
                guard !landedIds.isEmpty else {
                    // 整页落盘失败：不 ACK、不死循环，下轮 kick 重试。
                    self.finish(userId: userId, landedAny: landedAny)
                    return
                }
                // 落盘期间最后一把 key 被吊销：不 ACK，服务端
                // 队列留着等重新加 key（本地已落盘，seed 幂等）。
                guard Self.hasActiveKey(userId: userId) else {
                    self.finish(userId: userId, landedAny: true)
                    return
                }
                BearyAPI.shared.mcpInboxAck(ids: landedIds) { [weak self] ackResult in
                    guard let self = self else { return }
                    switch ackResult {
                    case .failure(let error):
                        BearyLog.debug(tag: "BearyMCPInboxSync", "inbox ack failed error=%@", error.localizedDescription)
                        self.finish(userId: userId, landedAny: true)
                    case .success:
                        // 继续拉下一页，直到队列空。
                        self.drainInbox(userId: userId, landedAny: true)
                    }
                }
            }
        }
    }

    /// 逐篇落本地，返回落盘成功的 id（只有这些才 ACK）。
    /// MCP create 的 date／book_name／location_name 在此认：
    /// date 改 createdAt 到指定日（保留原时刻，北京日界）、
    /// location_name 已在 Entry 里直解随篇落盘、book 按 id／名
    /// 找本机日记本指派（无此本落未分类，不新建本）。
    private func land(_ items: [MCPInboxItem], userId: Int) -> [String] {
        var landedIds: [String] = []
        for item in items {
            var entry = item.entry
            guard let entryId = entry.id, !entryId.isEmpty else { continue }
            // N106/N108/N110/N111：MCP 落篇边界归一（标签/天气/气温/空图 key）。
            entry.tags = entry.tags?.normalizedTags
            if !BearyText.isValidWeatherKey(entry.weather) { entry.weather = nil }
            entry.temperatureC = BearyText.validatedTemperatureC(entry.temperatureC)
            entry.images = entry.images?.filter { $0.nonBlank != nil }
            if let date = item.date, let createdAt = entry.createdAt,
               let moved = BearyMCPDateMove.movingCreatedAt(createdAt, toDate: date, strict: false) {
                entry.createdAt = moved
                if entry.publishAt != nil { entry.publishAt = moved }
            }
            let complete = BearyCommitCompletion.run(primary: {
                BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: userId, entry: entry)
            }, sidecars: [{
                BearyDiaryBookStore.completeInboxAssignment(accountId: userId, entryId: entryId, bookId: item.bookId, bookName: item.bookName)
            }])
            if complete { landedIds.append(entryId) }
        }
        return landedIds
    }

    // MARK: - 存量扫入与退役

    /// 未退役账号：分页读服务器时间线列表逐篇落本地＋ACK，扫完置
    /// 退役标记。任一页失败即停（不置标记），下轮从头重扫（seed 与
    /// ACK 均幂等，已 ACK 的篇服务端已立刻删、不再进队列也不在
    /// 列表里，重扫落盘是空操作）。
    private func sweepLegacyIfNeeded(userId: Int, landedAny: Bool) {
        guard !Self.isServerListRetired(userId: userId) else {
            finish(userId: userId, landedAny: landedAny)
            return
        }
        sweepLegacyPage(userId: userId, before: nil, beforeId: nil, landedAny: landedAny)
    }

    private func sweepLegacyPage(userId: Int, before: Int?, beforeId: String?, landedAny: Bool) {
        guard Self.hasActiveKey(userId: userId),
              SessionManager.shared.currentUser?.id == userId else {
            finish(userId: userId, landedAny: landedAny)
            return
        }
        BearyAPI.shared.fetchEntries(scope: .timeline, limit: 50, before: before, beforeId: beforeId) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                BearyLog.debug(tag: "BearyMCPInboxSync", "legacy sweep failed error=%@", error.localizedDescription)
                self.finish(userId: userId, landedAny: landedAny)
            case .success(let list):
                guard Self.hasActiveKey(userId: userId) else {
                    self.finish(userId: userId, landedAny: landedAny)
                    return
                }
                let entries = list.entries ?? []
                let landedIds = self.land(entries.map { MCPInboxItem(entry: $0) }, userId: userId)
                let isLastPage = entries.count < 50
                let nextBefore = entries.last?.createdAt
                let nextBeforeId = entries.last?.id
                let proceed: () -> Void = { [weak self] in
                    guard let self = self else { return }
                    if isLastPage || nextBefore == nil || nextBeforeId == nil {
                        Self.setServerListRetired(userId: userId)
                        // 扫入退役后无 key 不再轮询指令（有 key 照常）。
                        BearyMCPCommandSync.shared.stopPollingIfNoActiveKey(userId: userId)
                        self.finish(userId: userId, landedAny: true)
                    } else {
                        self.sweepLegacyPage(
                            userId: userId, before: nextBefore, beforeId: nextBeforeId,
                            landedAny: landedAny || !landedIds.isEmpty)
                    }
                }
                guard !landedIds.isEmpty else {
                    // 本页无可落（空页／全失败）：空页即扫完；有篇却
                    // 全落盘失败则停下不置标记，下轮重试。
                    if entries.isEmpty {
                        proceed()
                    } else {
                        self.finish(userId: userId, landedAny: landedAny)
                    }
                    return
                }
                guard Self.hasActiveKey(userId: userId) else {
                    self.finish(userId: userId, landedAny: true)
                    return
                }
                BearyAPI.shared.mcpInboxAck(ids: landedIds) { [weak self] ackResult in
                    guard let self = self else { return }
                    switch ackResult {
                    case .failure(let error):
                        BearyLog.debug(tag: "BearyMCPInboxSync", "legacy ack failed error=%@", error.localizedDescription)
                        self.finish(userId: userId, landedAny: true)
                    case .success:
                        proceed()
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
    private var pendingKick = false
    private var pollWorkItem: DispatchWorkItem?
    private var pollingUserId: Int?

    private init() {}

    // MARK: - 触发与前台轮询

    fileprivate static func hasActiveKey(userId: Int) -> Bool {
        (BearyMCPKeyMetadataCache.load(accountId: userId) ?? [])
            .contains { $0.revokedAt == nil }
    }

    func kick(userId: Int) {
        // 无未吊销 key 不启轮询、不空 claim。
        guard Self.hasActiveKey(userId: userId) else {
            stopPolling(userId: userId)
            return
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            self.pollingUserId = userId
            self.schedulePollLocked(after: 20)
            guard !self.inFlight else {
                self.pendingKick = true
                return
            }
            self.inFlight = true
            self.claimAndExecute(userId: userId)
        }
    }

    func noteLoggedOut() {
        stopPolling(userId: nil)
    }

    /// 停前台轮询：吊销最后一把 key／扫入退役且无 key 时调；
    /// userId 非空时只停该账号的轮询，不误停切号后的新轮询。
    func stopPolling(userId: Int?) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if let userId = userId, self.pollingUserId != userId { return }
            self.pendingKick = false
            self.pollingUserId = nil
            self.pollWorkItem?.cancel()
            self.pollWorkItem = nil
        }
    }

    func stopPollingIfNoActiveKey(userId: Int) {
        if !Self.hasActiveKey(userId: userId) {
            stopPolling(userId: userId)
        }
    }

    /// 前台轮询：AI 调用时服务端等结果最多 25s，App 在前台须
    /// 及时 claim；后台不拉（回前台 kick 补拉，指令 TTL 内有效）。
    private func schedulePollLocked(after seconds: TimeInterval) {
        pollWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, let userId = self.pollingUserId else { return }
            DispatchQueue.main.async {
                let isActive = UIApplication.shared.applicationState == .active
                self.queue.async {
                    guard self.pollingUserId == userId else { return }
                    // 轮询中最后一把 key 被吊销（本机或别端刷新缓存
                    // 后）：停轮询，不再空 claim。
                    guard Self.hasActiveKey(userId: userId) else {
                        self.pollingUserId = nil
                        self.pendingKick = false
                        self.pollWorkItem?.cancel()
                        self.pollWorkItem = nil
                        return
                    }
                    self.schedulePollLocked(after: 20)
                    guard isActive,
                          SessionManager.shared.currentUser?.id == userId,
                          !self.inFlight else { return }
                    self.inFlight = true
                    self.claimAndExecute(userId: userId)
                }
            }
        }
        pollWorkItem = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func finish(userId: Int) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.inFlight = false
            guard self.pendingKick else { return }
            self.pendingKick = false
            guard let currentId = SessionManager.shared.currentUser?.id,
                  self.pollingUserId == currentId else { return }
            self.inFlight = true
            self.claimAndExecute(userId: currentId)
        }
    }

    // MARK: - claim 一批、逐条执行回传

    private func claimAndExecute(userId: Int) {
        // 停轮询／吊销最后一把 key 后，在途批次收尾不再 claim 新批。
        guard pollingUserId == userId, Self.hasActiveKey(userId: userId) else {
            if pollingUserId == userId { stopPolling(userId: userId) }
            finish(userId: userId)
            return
        }
        guard SessionManager.shared.currentUser?.id == userId else {
            finish(userId: userId)
            return
        }
        let favoriteScope = BearyMCPCommandExecutor.FavoriteCommandScope(accountId: userId)
        BearyAPI.shared.mcpCommandsClaim { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                // 服务端未部署（404）／离线：静默，下轮轮询重试。
                BearyLog.debug(tag: "BearyMCPCommandSync", "claim failed error=%@", error.localizedDescription)
                self.finish(userId: userId)
            case .success(let object):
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
                         favoriteScope: BearyMCPCommandExecutor.FavoriteCommandScope) {
        guard index < commands.count else {
            // 一批执行完再 claim 下一批（队列可能还有），空批自然停。
            claimAndExecute(userId: userId)
            return
        }
        // 在途批次中最后一把 key 被吊销：剩余指令停执行、不回传，
        // 服务端租约到期后自然失效。
        guard Self.hasActiveKey(userId: userId),
              SessionManager.shared.currentUser?.id == userId else {
            finish(userId: userId)
            return
        }
        let command = commands[index]
        let isFavorite = BearyMCPCommandExecutor.isFavoriteUpdate(type: command.type, payload: command.payload)
        guard !isFavorite || favoriteScope.isCurrent() else { finish(userId: userId); return }
        if let stored = Self.executedResult(accountId: userId, commandId: command.id) {
            // Rechecking actual primary and bookmark tables is disk work.
            // A claim/result callback may arrive on main.
            queue.async { [weak self] in
                guard let self else { return }
                self.post(command: command, result: stored, userId: userId, favoriteScope: favoriteScope, includeContent: false) { [weak self] in
                    self?.execute(commands, index: index + 1, userId: userId, favoriteScope: favoriteScope)
                }
            }
            return
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            BearyMCPCommandExecutor.execute(commandId: command.id, type: command.type,
                                            payload: command.payload, accountId: userId, favoriteScope: favoriteScope) { result in
                // 执行期间最后一把 key 被吊销：结果不回传出口。
                guard Self.hasActiveKey(userId: userId),
                      !isFavorite || favoriteScope.isCurrent() else {
                    self.finish(userId: userId)
                    return
                }
                // 先记 executed 再回传：回传失败下轮只重发 result。
                Self.recordExecuted(accountId: userId, commandId: command.id, result: result)
                self.post(command: command, result: result, userId: userId, favoriteScope: favoriteScope, includeContent: true) { [weak self] in
                    self?.execute(commands, index: index + 1, userId: userId, favoriteScope: favoriteScope)
                }
            }
        }
    }

    private func post(command: Command, result: [String: Any], userId: Int,
                      favoriteScope: BearyMCPCommandExecutor.FavoriteCommandScope, includeContent: Bool,
                      completion: @escaping () -> Void) {
        var result = result
        let committedBeforePost = result["committed_fields"] as? [String] ?? []
        var favoriteProof: BearyBookmarkStore.CardPrivacyProof?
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
        let ok = (result["ok"] as? Bool) ?? false
        if !ok, !committedBeforePost.isEmpty, result["partial"] == nil {
            result["partial"] = true
            result["committed_fields"] = committedBeforePost
            result["unconfirmed_fields"] = ["bookmark"]
        }
        BearyAPI.shared.mcpCommandResult(id: command.id, status: ok ? "done" : "failed",
                                         result: result) { postResult in
            if case .failure(let error) = postResult {
                BearyLog.debug(tag: "BearyMCPCommandSync", "result post failed error=%@",
                               error.localizedDescription)
            }
            completion()
        }
    }

    // MARK: - executed 防重记录

    private static func executedKey(accountId: Int) -> String {
        "beary.mcp.executed.\(accountId)"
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

    private static func recordExecuted(accountId: Int, commandId: String, result: [String: Any]) {
        let stored = sanitizedForStorage(result) as? [String: Any] ?? [:]
        guard let data = try? JSONSerialization.data(withJSONObject: stored),
              let json = String(data: data, encoding: .utf8) else { return }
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
        UserDefaults.standard.set(store, forKey: executedKey(accountId: accountId))
    }

    static func stringValue(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }
}

// MARK: - 指令执行器（本地数据，同步执行；快照缓存异步回包）

enum BearyMCPCommandExecutor {

    typealias ResultDict = [String: Any]

    /// MCP has no guest authority. Freeze the actual login and physical
    /// clear admission before claiming a command, including same-ID relogin.
    struct FavoriteCommandScope {
        let accountId: Int
        let owner: BearyBookmarkProjection.Owner
        let admission: UUID
        let clearEpoch: Int
        let purgeGeneration: Int

        init(accountId: Int) {
            self.accountId = accountId
            owner = BearyBookmarkStore.currentOwner()
            admission = BearyBookmarkSyncStore.remoteAdmission()
            clearEpoch = BearyCloudKitCheckpointStore.currentClearEpoch
            purgeGeneration = BearyEntrySync.shared.purgeGeneration(forAccountId: accountId)
        }

        // Safe inside the bookmark lock: never call remoteAdmission there.
        func ownerIsCurrent() -> Bool {
            accountId > 0 && owner.accountId == accountId
                && SessionManager.shared.currentUser?.id == accountId
                && !SessionManager.shared.authUnknown
                && BearyBookmarkStore.currentOwner() == owner
                && BearyCloudKitCheckpointStore.currentClearEpoch == clearEpoch
                && BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purgeGeneration
        }

        func isCurrent() -> Bool {
            ownerIsCurrent() && BearyBookmarkSyncStore.remoteAdmissionIsCurrent(admission)
                && BearyMCPCommandSync.hasActiveKey(userId: accountId)
        }
    }

    static func isFavoriteUpdate(type: String, payload: [String: Any]) -> Bool {
        (type == "update" || type == "update_entry")
            && bool((payload["patch"] as? [String: Any]) ?? payload, ["favorite", "favourite", "bookmarked"]) != nil
    }


    static func execute(commandId: String, type: String, payload: [String: Any],
                        accountId: Int, favoriteScope: FavoriteCommandScope? = nil, completion: @escaping (ResultDict) -> Void) {
        switch type {
        case "search", "search_diary_entries":
            completion(search(payload: payload, accountId: accountId))
        case "get", "get_entry":
            completion(get(payload: payload, accountId: accountId))
        case "list_books":
            completion(listBooks(accountId: accountId))
        case "list_tags":
            completion(listTags(accountId: accountId))
        case "stats":
            completion(stats(accountId: accountId))
        case "update", "update_entry":
            completion(update(payload: payload, accountId: accountId, favoriteScope: favoriteScope))
        case "delete", "delete_entry":
            completion(delete(payload: payload, accountId: accountId))
        case "restore", "restore_entry":
            completion(restore(payload: payload, accountId: accountId))
        case "add_comment":
            completion(addComment(commandId: commandId, payload: payload, accountId: accountId))
        case "list_comments":
            completion(listComments(payload: payload, accountId: accountId))
        case "delete_comment":
            completion(deleteComment(payload: payload, accountId: accountId))
        case "list_snapshots":
            listSnapshots(payload: payload, accountId: accountId, completion: completion)
        case "restore_snapshot":
            restoreSnapshot(payload: payload, accountId: accountId, completion: completion)
        default:
            completion(failure("unsupported", "unsupported command type"))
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
    /// MCP 出口一律过滤，查／改／删／评论／快照全走本入口，
    /// 计数类（books／tags／stats）同样不含。
    private static func visibleEntries(accountId: Int) -> [Entry] {
        BearyMCPEntryVisibility.visibleEntries(
            from: BearyDiaryBookStore.localEntries(accountId: accountId),
            sampleEntryIds: Entry.sampleEntryIds)
    }

    private static func visibleEntry(id: String, accountId: Int) -> Entry? {
        visibleEntries(accountId: accountId).first(where: { $0.id == id })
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

    private static func entryDict(_ entry: Entry, accountId: Int, includeContent: Bool, confirmedFavorite: Bool? = nil) -> ResultDict {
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
           let bookId = BearyDiaryBookStore.loadState(accountId: accountId).assignments[entryId] {
            dict["book_id"] = bookId
            if let book = BearyDiaryBookStore.loadBooks(accountId: accountId)
                .first(where: { $0.id == bookId }) {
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

    /// 本地写路径：upsert（与同步收尾同队互斥）＋触发同步。
    private static func localUpsert(_ entry: Entry, accountId: Int) -> Bool {
        BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
            BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry)
        }
    }

    // MARK: 查类

    private static func search(payload: [String: Any], accountId: Int) -> ResultDict {
        var entries = visibleEntries(accountId: accountId)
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
            let assignments = BearyDiaryBookStore.loadState(accountId: accountId).assignments
            entries = entries.filter { assignments[$0.id ?? ""] == bookId }
        } else if let bookName = string(payload, ["book_name", "bookName"]), !bookName.isEmpty {
            let state = BearyDiaryBookStore.loadState(accountId: accountId)
            let bookId = state.books.first(where: { $0.name == bookName })?.id
            entries = entries.filter {
                bookId != nil && state.assignments[$0.id ?? ""] == bookId
            }
        }
        if let date = string(payload, ["date"]), !date.isEmpty {
            entries = entries.filter { dayKey(of: $0) == date }
        }
        if let from = string(payload, ["from", "start_date", "date_from"]), !from.isEmpty {
            entries = entries.filter { (dayKey(of: $0) ?? "") >= from }
        }
        if let to = string(payload, ["to", "end_date", "date_to"]), !to.isEmpty {
            entries = entries.filter { (dayKey(of: $0) ?? "9999-99-99") <= to }
        }
        if let pinned = bool(payload, ["pinned"]) {
            entries = entries.filter { $0.isPinned == pinned }
        }
        if let favorite = bool(payload, ["favorite", "favourite", "bookmarked"]) {
            entries = entries.filter {
                ($0.id.map { BearyBookmarkStore.isBookmarked(entryId: $0, accountId: accountId) } ?? false) == favorite
            }
        }
        let total = entries.count
        let offset = max(0, int(payload, ["offset"]) ?? 0)
        let limit = min(max(int(payload, ["limit"]) ?? 20, 1), 50)
        let page = Array(entries.dropFirst(offset).prefix(limit))
        return [
            "ok": true,
            "total": total,
            "offset": offset,
            "entries": page.map { entryDict($0, accountId: accountId, includeContent: true) },
        ]
    }

    private static func get(payload: [String: Any], accountId: Int) -> ResultDict {
        guard let id = string(payload, ["entry_id", "id"]), !id.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        guard let entry = visibleEntry(id: id, accountId: accountId) else { return notFound }
        return ["ok": true, "entry": entryDict(entry, accountId: accountId, includeContent: true)]
    }

    private static func listBooks(accountId: Int) -> ResultDict {
        let entries = visibleEntries(accountId: accountId)
        let assignments = BearyDiaryBookStore.loadState(accountId: accountId).assignments
        let books = BearyDiaryBookStore.loadBooks(accountId: accountId).map { book -> ResultDict in
            let count = entries.filter { assignments[$0.id ?? ""] == book.id }.count
            return ["id": book.id, "name": book.name, "entry_count": count]
        }
        return ["ok": true, "books": books]
    }

    private static func listTags(accountId: Int) -> ResultDict {
        var counts: [String: Int] = [:]
        for entry in visibleEntries(accountId: accountId) {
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

    private static func stats(accountId: Int) -> ResultDict {
        let entries = visibleEntries(accountId: accountId)
        let days = Set(entries.compactMap { dayKey(of: $0) })
        let totalChars = entries.reduce(0) { $0 + BearyText.plainTextWithoutInlineTokens($1.content ?? "").count }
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
            "book_count": BearyDiaryBookStore.loadBooks(accountId: accountId).count,
            "tag_count": Set(entries.flatMap { $0.tags ?? [] }).count,
            "pinned_count": entries.filter { $0.isPinned }.count,
            "favorite_count": entries.filter {
                $0.id.map { BearyBookmarkStore.isBookmarked(entryId: $0, accountId: accountId) } ?? false
            }.count,
        ]
        if let first = entries.compactMap({ dayKey(of: $0) }).min() { result["first_date"] = first }
        if let last = entries.compactMap({ dayKey(of: $0) }).max() { result["last_date"] = last }
        return result
    }

    // MARK: 写类

    private static func update(payload: [String: Any], accountId: Int, favoriteScope: FavoriteCommandScope?) -> ResultDict {
        let patch = (payload["patch"] as? [String: Any]) ?? payload
        guard let id = string(payload, ["entry_id", "id"]) ?? string(patch, ["entry_id", "id"]),
              !id.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        let requestedFavorite = bool(patch, ["favorite", "favourite", "bookmarked"])
        let entry: Entry
        if requestedFavorite != nil {
            guard let scope = favoriteScope,
                  let (strictEntry, _) = favoriteEntry(id: id, accountId: accountId, scope: scope) else { return notFound }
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
            let pinnedCount = visibleEntries(accountId: accountId).filter { $0.isPinned }.count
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
            guard let moved = BearyMCPDateMove.movingCreatedAt(createdAt, toDate: date, strict: true) else {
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
        if let favorite = requestedFavorite, let scope = favoriteScope {
            return commitFavoriteUpdate(favorite, original: entry, updated: updated,
                hasPrimaryPatch: hasPrimaryPatch, dateMoved: dateMoved, bookTarget: bookTarget,
                payload: payload, accountId: accountId, scope: scope)
        }
        updated.updatedAt = Date.nowMs
        updated.localOrigin = true
        // 改日期跨日文件：先摘旧日副本再 upsert 新日，失败回滚旧版。
        if dateMoved {
            let removed = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
                BearyEntrySyncStore.removeEntry(accountId: accountId, entryId: id)
            }
            guard removed, localUpsert(updated, accountId: accountId) else {
                _ = localUpsert(entry, accountId: accountId)
                return failure("write_failed", "local write failed")
            }
        } else {
            guard localUpsert(updated, accountId: accountId) else {
                return failure("write_failed", "local write failed")
            }
        }
        if let bookTarget = bookTarget {
            let previousBook = BearyDiaryBookStore.bookId(forEntryId: id, accountId: accountId)
            if !BearyDiaryBookStore.assign(accountId: accountId, entryId: id, bookId: bookTarget) {
                _ = BearyDiaryBookStore.assign(accountId: accountId, entryId: id, bookId: previousBook)
                _ = localUpsert(entry, accountId: accountId)
                return failure("write_failed", "local write failed")
            }
        }
        // 改文生成快照（与编辑器同口径）：正文／标题真变了才把
        // 改前版落本地快照真源，同版去重在 recordLocalSnapshot 内。
        if (entry.content ?? "") != (updated.content ?? "")
            || (entry.title ?? "") != (updated.title ?? "") {
            BearySnapshotCache.recordLocalSnapshot(
                accountId: accountId, entryId: id,
                title: entry.title, content: entry.content ?? "")
        }
        kickSync(accountId: accountId)
        let saved = visibleEntry(id: id, accountId: accountId) ?? updated
        return ["ok": true, "entry": entryDict(saved, accountId: accountId, includeContent: true)]
    }

    /// Compare the complete decoded row, not just the sync fingerprint
    /// (which intentionally excludes local privacy/pin/other fields).
    private static func exactEntryBaseline(_ lhs: Entry, _ rhs: Entry) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let left = try? encoder.encode(lhs), let right = try? encoder.encode(rhs) else { return false }
        return left == right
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
                // Existing shared edit writer stages the new day before
                // removing the old date copy; never delete old then rollback.
                uncertainFields = ["entry"]
                guard BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: expected,
                    removeFromOtherDays: dateMoved),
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
                if (original.title ?? "") != (saved.title ?? "") || (original.content ?? "") != (saved.content ?? "") {
                    BearySnapshotCache.recordLocalSnapshot(accountId: accountId, entryId: id,
                        title: original.title, content: original.content ?? "")
                }
            }
            if let target = bookTarget {
                guard let (beforeBook, proof) = favoriteEntry(id: id, accountId: accountId, scope: scope),
                      exactEntryBaseline(beforeBook, expected), proof.isCurrent(), scope.isCurrent(),
                      let books = BearyDiaryBookStore.completeExportState(accountId: accountId),
                      target == nil || books.books.contains(where: { $0.id == target }) else {
                    result = failure("conflict", "entry or book changed; bookmark not changed")
                    return false
                }
                uncertainFields = ["book"]
                guard BearyDiaryBookStore.assign(accountId: accountId, entryId: id, bookId: target),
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
        if !committedFields.isEmpty || !uncertainFields.isEmpty { kickSync(accountId: accountId) }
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
                scope.ownerIsCurrent() && BearyPeoplePublicationFence.shared.current() == privacy.publication
                    && BearyTrashSyncStore.currentWriteSequence() == privacy.trashSequence
                    && BearyTombstoneStore.currentPeopleExposureRevision() == privacy.tombstoneRevision
            })
        switch mutation {
        case .failed:
            return failure("write_failed", "local bookmark write failed")
        case .changed(let actual), .unchanged(let actual):
            guard actual == desired, privacy.isCurrent(), scope.isCurrent() else {
                return failure("conflict", "bookmark state changed")
            }
        }
        if case .changed = mutation { kickSync(accountId: accountId) }
        return verifiedFavoriteReply(payload: payload, accountId: accountId, scope: scope, includeContent: true).result
    }

    private static func delete(payload: [String: Any], accountId: Int) -> ResultDict {
        guard let id = string(payload, ["entry_id", "id"]), !id.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        guard let entry = visibleEntry(id: id, accountId: accountId) else { return notFound }
        if hasConflict(payload: payload, entry: entry) {
            return failure("conflict", "entry changed since base_version")
        }
        let propagate = entry.isSyncable
        let ok = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
            BearyTombstonePropagation.writeDeleteTombstone(
                accountId: accountId, entry: entry,
                retentionDays: BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser))
        }
        guard ok else { return failure("write_failed", "local write failed") }
        BearyTombstonePropagation.noteDeleted(entryId: id, accountId: accountId, propagate: propagate)
        kickSync(accountId: accountId)
        return ["ok": true, "id": id, "deleted": true]
    }

    private static func restore(payload: [String: Any], accountId: Int) -> ResultDict {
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
        var entry = item.entrySnapshot ?? entryFromTrashItem(item)
        entry.deviceOnly = item.isDeviceOnly ? true : nil
        if item.isLocalOrigin { entry.localOrigin = true }
        entry.updatedAt = Date.nowMs
        let propagate = item.isSyncable
        let entryToSave = entry
        let ok = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
            BearyTombstonePropagation.writeRestore(accountId: accountId, entry: entryToSave)
        }
        guard ok else { return failure("write_failed", "local write failed") }
        BearyTombstonePropagation.noteRestored(entryId: id, accountId: accountId, propagate: propagate)
        kickSync(accountId: accountId)
        let saved = visibleEntry(id: id, accountId: accountId) ?? entry
        return ["ok": true, "entry": entryDict(saved, accountId: accountId, includeContent: true)]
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
                                   accountId: Int) -> ResultDict {
        guard let entryId = string(payload, ["entry_id", "id"]), !entryId.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        guard visibleEntry(id: entryId, accountId: accountId) != nil else { return notFound }
        guard let content = string(payload, ["content", "text"]),
              !content.trimmed.isEmpty,
              content.count <= BearyProfileAssetsStore.commentMaxContentCount else {
            return failure("invalid_argument", "content required")
        }
        let uuid = "mcp-" + commandId
        guard let record = BearyProfileAssetsStore.addComment(
            entryId: entryId, content: content, imageHash: nil,
            accountId: accountId, uuid: uuid), !record.deleted else {
            return failure("write_failed", "local write failed")
        }
        kickProfileAssets(accountId: accountId)
        return ["ok": true, "comment": commentDict(record)]
    }

    private static func listComments(payload: [String: Any], accountId: Int) -> ResultDict {
        guard let entryId = string(payload, ["entry_id", "id"]), !entryId.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        guard visibleEntry(id: entryId, accountId: accountId) != nil else { return notFound }
        let comments = BearyProfileAssetsStore.liveComments(entryId: entryId, accountId: accountId)
        return ["ok": true, "comments": comments.map { commentDict($0) }]
    }

    private static func deleteComment(payload: [String: Any], accountId: Int) -> ResultDict {
        guard let commentId = string(payload, ["comment_id", "id", "uuid"]), !commentId.isEmpty else {
            return failure("invalid_argument", "comment_id required")
        }
        // 只删 MCP 建的：uuid 前缀即凭证，非 MCP 评论一律拒绝。
        guard commentId.hasPrefix("mcp-") else {
            return failure("forbidden", "only MCP-created comments can be deleted")
        }
        guard let record = BearyProfileAssetsStore.set(accountId: accountId).comments
            .first(where: { $0.uuid == commentId && !$0.deleted }) else { return notFound }
        guard visibleEntry(id: record.entryId, accountId: accountId) != nil else { return notFound }
        BearyProfileAssetsStore.removeComment(uuid: commentId, entryId: record.entryId, accountId: accountId)
        kickProfileAssets(accountId: accountId)
        return ["ok": true, "id": commentId, "deleted": true]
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

    /// 本地快照列表（与快照列表 UI 同口径）：只读快照缓存真源，
    /// 冲突快照在同步页单独看、不混进本列表；待清空只藏服务端
    /// 正 id（清空后新生成的负 id 本地快照保留），30 天保留同 UI。
    private static func loadSnapshots(entryId: String, accountId: Int,
                                      completion: @escaping ([BearyEntrySnapshot]) -> Void) {
        BearySnapshotCache.load(accountId: accountId, entryId: entryId) { record in
            var snapshots = BearySnapshotCache.pruned(
                record?.snapshots ?? [], nowMs: Date.nowMs)
            if record?.pendingClear == true {
                snapshots = snapshots.filter { ($0.id ?? 0) < 0 }
            }
            snapshots.sort { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            completion(snapshots)
        }
    }

    private static func listSnapshots(payload: [String: Any], accountId: Int,
                                      completion: @escaping (ResultDict) -> Void) {
        guard let entryId = string(payload, ["entry_id", "id"]), !entryId.isEmpty else {
            completion(failure("invalid_argument", "entry_id required"))
            return
        }
        guard visibleEntry(id: entryId, accountId: accountId) != nil else {
            completion(notFound)
            return
        }
        let limit = min(max(int(payload, ["limit"]) ?? 20, 1), 50)
        loadSnapshots(entryId: entryId, accountId: accountId) { snapshots in
            completion([
                "ok": true,
                "snapshots": snapshots.prefix(limit).map { snapshotDict($0) },
            ])
        }
    }

    private static func restoreSnapshot(payload: [String: Any], accountId: Int,
                                        completion: @escaping (ResultDict) -> Void) {
        guard let entryId = string(payload, ["entry_id"]), !entryId.isEmpty,
              let snapshotId = string(payload, ["snapshot_id", "id"]), !snapshotId.isEmpty else {
            completion(failure("invalid_argument", "entry_id and snapshot_id required"))
            return
        }
        guard let entry = visibleEntry(id: entryId, accountId: accountId) else {
            completion(notFound)
            return
        }
        if hasConflict(payload: payload, entry: entry) {
            completion(failure("conflict", "entry changed since base_version"))
            return
        }
        loadSnapshots(entryId: entryId, accountId: accountId) { snapshots in
            DispatchQueue.global(qos: .userInitiated).async {
            guard let snapshot = snapshots.first(where: { Self.snapshotId($0) == snapshotId }) else {
                completion(failure("not_found", "snapshot not found"))
                return
            }
            // 恢复前先存当前版为冲突快照（与服务端恢复自动存版同口径），
            // 存不下不恢复，当前版不真丢。
            guard BearySyncConflictSnapshotStore.saveConflictSnapshot(
                accountId: accountId, entryId: entryId,
                content: entry.content ?? "", title: entry.title) else {
                completion(failure("write_failed", "local write failed"))
                return
            }
            var updated = entry
            updated.content = snapshot.content ?? ""
            if let title = snapshot.title { updated.title = title }
            updated.updatedAt = Date.nowMs
            updated.localOrigin = true
            guard localUpsert(updated, accountId: accountId) else {
                completion(failure("write_failed", "local write failed"))
                return
            }
            kickSync(accountId: accountId)
            let saved = visibleEntry(id: entryId, accountId: accountId) ?? updated
            completion(["ok": true, "entry": entryDict(saved, accountId: accountId, includeContent: true)])
            }
        }
    }
}

/// MCP date 字段挪日唯一入口：收件箱落篇与指令执行器改篇此前
/// 各写一份 movingCreatedAt，只差日期串校验严宽——收件箱宽
/// （解析不出回 nil、调用方保留原 createdAt，滚日日期照挪）、
/// 执行器严（回读不一致回 nil、调用方报 invalid_argument）。
/// strict 参数保两路原语义，不擅自统一。北京日界走
/// BearyBeijingDay.calendar(tzName: nil)（Asia/Shanghai）。
private enum BearyMCPDateMove {
    static func movingCreatedAt(_ createdAt: Int, toDate date: String, strict: Bool) -> Int? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        guard let dayStart = formatter.date(from: date),
              !strict || formatter.string(from: dayStart) == date else { return nil }
        let calendar = BearyBeijingDay.calendar(tzName: nil)
        let original = Date(millisecondsSince1970: createdAt)
        let offset = original.timeIntervalSince(calendar.startOfDay(for: original))
        return Int(dayStart.addingTimeInterval(offset).timeIntervalSince1970 * 1000)
    }
}
