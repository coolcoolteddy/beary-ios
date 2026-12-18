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
        UserDefaults.standard.removeObject(forKey: sweepFailureDefaultsKey(userId: userId))
    }

    // MARK: - 无 key 扫入失败退避

    /// 无未吊销 key 的未退役账号扫入失败后 6 小时内不再重试：
    /// 这类账号没在用 MCP，扫入只是收编善后，登录／回前台每次
    /// kick 都从头分页重扫纯属空打服务器。有 key 的账号不退避
    /// （MCP 在用，下轮 kick 照常重试）；新建 key 后 kick 即
    /// 绕过退避。收编口径不变：不置退役标记、扫完才退役。
    private static let sweepFailureBackoff: TimeInterval = 6 * 60 * 60

    private static func sweepFailureDefaultsKey(userId: Int) -> String {
        "beary_mcp_sweep_failure_at_\(userId)"
    }

    private static func hasActiveKey(userId: Int) -> Bool {
        (BearyMCPKeyMetadataCache.load(accountId: userId) ?? [])
            .contains { $0.revokedAt == nil }
    }

    /// 当前是否落在无 key 扫入退避内（有 key／已退役恒否）。
    private static func sweepBackoffActive(userId: Int) -> Bool {
        guard !hasActiveKey(userId: userId),
              !isServerListRetired(userId: userId) else { return false }
        let failedAt = UserDefaults.standard.double(forKey: sweepFailureDefaultsKey(userId: userId))
        guard failedAt > 0 else { return false }
        return Date().timeIntervalSince1970 - failedAt < sweepFailureBackoff
    }

    /// 扫入链任一步失败时记退避（仅无 key 未退役账号）。
    private static func noteSweepFailure(userId: Int) {
        guard !hasActiveKey(userId: userId),
              !isServerListRetired(userId: userId) else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970,
                                  forKey: sweepFailureDefaultsKey(userId: userId))
    }

    // MARK: - 触发

    func kick(userId: Int) {
        // 仅启用 MCP（本地有未吊销 key 元数据）才拉收件箱/指令；
        // 未退役账号保留一次存量扫入（退役后非 MCP 用户不再拉）。
        // 在其他设备新建 key 时，进 MCP 设置页刷新缓存后会再 kick。
        let hasActiveKey = (BearyMCPKeyMetadataCache.load(accountId: userId) ?? [])
            .contains { $0.revokedAt == nil }
        // 无未吊销 key 不启指令轮询（存量扫入照常跑完退役）；
        // 已退役且无 key 时顺手停掉可能残留的轮询，不空 claim。
        if hasActiveKey {
            BearyMCPCommandSync.shared.kick(userId: userId)
        } else {
            BearyMCPCommandSync.shared.stopPolling(userId: userId)
        }
        guard hasActiveKey || !Self.isServerListRetired(userId: userId) else { return }
        // 无 key 未退役且刚扫入失败：退避期内不启扫入（指令轮询
        // 上面已停）；有 key 不受退避限制。
        guard !Self.sweepBackoffActive(userId: userId) else { return }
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
                NotificationCenter.default.post(name: Self.didLandNotification, object: nil)
            }
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            self.inFlight = false
            guard self.pendingKick else { return }
            self.pendingKick = false
            guard let currentId = SessionManager.shared.currentUser?.id else { return }
            // 本轮失败刚记了退避时，排队的 kick 不得绕过退避立刻重扫。
            guard !Self.sweepBackoffActive(userId: currentId) else { return }
            self.inFlight = true
            self.drainInbox(userId: currentId, landedAny: false)
        }
    }

    // MARK: - 拉队列落本地 ACK

    /// 拉一页未消费队列：落本地成功才 ACK；ACK 失败不回滚本地，
    /// 下轮重拉同批（seed 幂等）再 ACK。队列拉空后接存量扫入。
    private func drainInbox(userId: Int, landedAny: Bool) {
        guard SessionManager.shared.currentUser?.id == userId else {
            finish(userId: userId, landedAny: landedAny)
            return
        }
        BearyAPI.shared.mcpInboxList(limit: 50) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                // 服务端未部署（404）／离线：静默，不置退役标记。
                BearyLog.debug(tag: "BearyMCPInboxSync", "inbox list failed error=%@", error.localizedDescription)
                Self.noteSweepFailure(userId: userId)
                self.finish(userId: userId, landedAny: landedAny)
            case .success(let entries):
                if entries.isEmpty {
                    self.sweepLegacyIfNeeded(userId: userId, landedAny: landedAny)
                    return
                }
                let landedIds = self.land(entries, userId: userId)
                guard !landedIds.isEmpty else {
                    // 整页落盘失败：不 ACK、不死循环，下轮 kick 重试
                    // （无 key 账号走失败退避）。
                    Self.noteSweepFailure(userId: userId)
                    self.finish(userId: userId, landedAny: landedAny)
                    return
                }
                BearyAPI.shared.mcpInboxAck(ids: landedIds) { [weak self] ackResult in
                    guard let self = self else { return }
                    switch ackResult {
                    case .failure(let error):
                        BearyLog.debug(tag: "BearyMCPInboxSync", "inbox ack failed error=%@", error.localizedDescription)
                        Self.noteSweepFailure(userId: userId)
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
            if let date = item.date, let createdAt = entry.createdAt,
               let moved = Self.movingCreatedAt(createdAt, toDate: date) {
                entry.createdAt = moved
                if entry.publishAt != nil { entry.publishAt = moved }
            }
            guard BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: userId, entry: entry) else {
                continue
            }
            landedIds.append(entryId)
            if item.bookId != nil || item.bookName != nil {
                let books = BearyDiaryBookStore.loadBooks(accountId: userId)
                let book = books.first(where: { $0.id == item.bookId })
                    ?? books.first(where: { $0.name == item.bookName })
                if let book = book {
                    _ = BearyDiaryBookStore.assign(accountId: userId, entryId: entryId, bookId: book.id)
                }
            }
        }
        return landedIds
    }

    /// 把毫秒时刻挪到指定日期（yyyy-MM-dd）同一时刻（Asia/Shanghai）。
    /// 日期串不合法回 nil，调用方保留原 createdAt。
    private static func movingCreatedAt(_ createdAt: Int, toDate date: String) -> Int? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        guard let dayStart = formatter.date(from: date) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let original = Date(timeIntervalSince1970: TimeInterval(createdAt) / 1000)
        let originalStart = calendar.startOfDay(for: original)
        let offset = original.timeIntervalSince(originalStart)
        return Int(dayStart.addingTimeInterval(offset).timeIntervalSince1970 * 1000)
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
        guard SessionManager.shared.currentUser?.id == userId else {
            finish(userId: userId, landedAny: landedAny)
            return
        }
        BearyAPI.shared.fetchEntries(scope: .timeline, limit: 50, before: before, beforeId: beforeId) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                BearyLog.debug(tag: "BearyMCPInboxSync", "legacy sweep failed error=%@", error.localizedDescription)
                Self.noteSweepFailure(userId: userId)
                self.finish(userId: userId, landedAny: landedAny)
            case .success(let list):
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
                        Self.noteSweepFailure(userId: userId)
                        self.finish(userId: userId, landedAny: landedAny)
                    }
                    return
                }
                BearyAPI.shared.mcpInboxAck(ids: landedIds) { [weak self] ackResult in
                    guard let self = self else { return }
                    switch ackResult {
                    case .failure(let error):
                        BearyLog.debug(tag: "BearyMCPInboxSync", "legacy ack failed error=%@", error.localizedDescription)
                        Self.noteSweepFailure(userId: userId)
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
// 隐私口径（定版）：暗格（archived）与上锁（faceLocked）篇对
// MCP 一律 not_found，与不存在不可区分；search／list／stats
// 过滤暗格／上锁／回收站（restore 除外，它查回收站，但暗格／
// 上锁的回收站条目同样 not_found）。删评论只删 MCP 建的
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

    private static func hasActiveKey(userId: Int) -> Bool {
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
                self.execute(commands, index: 0, userId: userId)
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

    private func execute(_ commands: [Command], index: Int, userId: Int) {
        guard index < commands.count else {
            // 一批执行完再 claim 下一批（队列可能还有），空批自然停。
            claimAndExecute(userId: userId)
            return
        }
        guard SessionManager.shared.currentUser?.id == userId else {
            finish(userId: userId)
            return
        }
        let command = commands[index]
        if let stored = Self.executedResult(accountId: userId, commandId: command.id) {
            post(command: command, result: stored, userId: userId) { [weak self] in
                self?.execute(commands, index: index + 1, userId: userId)
            }
            return
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            BearyMCPCommandExecutor.execute(commandId: command.id, type: command.type,
                                            payload: command.payload, accountId: userId) { result in
                // 先记 executed 再回传：回传失败下轮只重发 result。
                Self.recordExecuted(accountId: userId, commandId: command.id, result: result)
                self.post(command: command, result: result, userId: userId) { [weak self] in
                    self?.execute(commands, index: index + 1, userId: userId)
                }
            }
        }
    }

    private func post(command: Command, result: [String: Any], userId: Int,
                      completion: @escaping () -> Void) {
        let ok = (result["ok"] as? Bool) ?? false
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

    static func execute(commandId: String, type: String, payload: [String: Any],
                        accountId: Int, completion: @escaping (ResultDict) -> Void) {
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
            completion(update(payload: payload, accountId: accountId))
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

    /// 可见篇：本地全量滤暗格／上锁／示例，按 createdAt 倒序。
    /// 回收站篇不在本地日文件里，天然不进。
    private static func visibleEntries(accountId: Int) -> [Entry] {
        BearyDiaryBookStore.localEntries(accountId: accountId)
            .filter { !$0.isArchived && !$0.isFaceLocked }
            .filter { !BearyEntrySyncStore.sampleEntryIds.contains($0.id ?? "") }
            .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
    }

    private static func visibleEntry(id: String, accountId: Int) -> Entry? {
        visibleEntries(accountId: accountId).first(where: { $0.id == id })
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

    private static func entryDict(_ entry: Entry, accountId: Int, includeContent: Bool) -> ResultDict {
        var dict: ResultDict = [
            "id": entry.id ?? "",
            "title": entry.title ?? "",
            "tags": entry.tags ?? [],
            "created_at": entry.createdAt ?? 0,
            "updated_at": entry.updatedAt ?? entry.createdAt ?? 0,
            "version": version(of: entry),
            "base_version": version(of: entry),
            "pinned": entry.isPinned,
            "favorite": entry.id.map { BearyBookmarkStore.isBookmarked(entryId: $0, accountId: accountId) } ?? false,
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
        // 连续天数：从今天（北京日）往回数，今天没写从昨天起算。
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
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

    private static func update(payload: [String: Any], accountId: Int) -> ResultDict {
        let patch = (payload["patch"] as? [String: Any]) ?? payload
        guard let id = string(payload, ["entry_id", "id"]) ?? string(patch, ["entry_id", "id"]),
              !id.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        guard let entry = visibleEntry(id: id, accountId: accountId) else { return notFound }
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
            var seen = Set<String>()
            updated.tags = tags
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        }
        if let location = string(patch, ["location_name", "locationName", "location"]) {
            updated.locationName = location.isEmpty ? nil : location
        }
        if let pinned = bool(patch, ["pinned"]) {
            updated.pinned = pinned ? 1 : 0
            updated.pinnedAt = pinned ? Date.nowMs : nil
        }
        var dateMoved = false
        if let date = string(patch, ["date"]), !date.isEmpty,
           let createdAt = entry.createdAt {
            guard let moved = movingCreatedAt(createdAt, toDate: date) else {
                return failure("invalid_argument", "date must be yyyy-MM-dd")
            }
            if moved != createdAt {
                updated.createdAt = moved
                if updated.publishAt != nil { updated.publishAt = moved }
                dateMoved = true
            }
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
        var favoriteOverride: Bool?
        if let favorite = bool(patch, ["favorite", "favourite", "bookmarked"]),
           BearyBookmarkStore.isBookmarked(entryId: id, accountId: accountId) != favorite {
            favoriteOverride = favorite
            DispatchQueue.main.async {
                if BearyBookmarkStore.isBookmarked(entryId: id, accountId: accountId) != favorite {
                    _ = BearyBookmarkStore.toggle(entryId: id, accountId: accountId)
                }
            }
        }
        kickSync(accountId: accountId)
        let saved = visibleEntry(id: id, accountId: accountId) ?? updated
        var savedDict = entryDict(saved, accountId: accountId, includeContent: true)
        if let favoriteOverride = favoriteOverride { savedDict["favorite"] = favoriteOverride }
        return ["ok": true, "entry": savedDict]
    }

    private static func delete(payload: [String: Any], accountId: Int) -> ResultDict {
        guard let id = string(payload, ["entry_id", "id"]), !id.isEmpty else {
            return failure("invalid_argument", "entry_id required")
        }
        guard let entry = visibleEntry(id: id, accountId: accountId) else { return notFound }
        if hasConflict(payload: payload, entry: entry) {
            return failure("conflict", "entry changed since base_version")
        }
        let propagate = !entry.isDeviceOnly && !entry.isLocalOrigin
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
              !item.isVaulted, !item.isFaceLocked else {
            return notFound
        }
        var entry = item.entrySnapshot ?? entryFromTrashItem(item)
        entry.deviceOnly = item.isDeviceOnly ? true : nil
        if item.isLocalOrigin { entry.localOrigin = true }
        entry.updatedAt = Date.nowMs
        let propagate = !item.isDeviceOnly && !item.isLocalOrigin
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

    private static func movingCreatedAt(_ createdAt: Int, toDate date: String) -> Int? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        guard let dayStart = formatter.date(from: date),
              formatter.string(from: dayStart) == date else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let original = Date(timeIntervalSince1970: TimeInterval(createdAt) / 1000)
        let offset = original.timeIntervalSince(calendar.startOfDay(for: original))
        return Int(dayStart.addingTimeInterval(offset).timeIntervalSince1970 * 1000)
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
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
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
                record?.snapshots ?? [], nowMs: Int(Date().timeIntervalSince1970 * 1000))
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
