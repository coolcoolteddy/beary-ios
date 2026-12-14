import Foundation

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
    }

    // MARK: - 触发

    func kick(userId: Int) {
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
                self.finish(userId: userId, landedAny: landedAny)
            case .success(let entries):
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
    private func land(_ entries: [Entry], userId: Int) -> [String] {
        var landedIds: [String] = []
        for entry in entries {
            guard let entryId = entry.id, !entryId.isEmpty else { continue }
            if BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: userId, entry: entry) {
                landedIds.append(entryId)
            }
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
        guard SessionManager.shared.currentUser?.id == userId else {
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
                let entries = list.entries ?? []
                let landedIds = self.land(entries, userId: userId)
                let isLastPage = entries.count < 50
                let nextBefore = entries.last?.createdAt
                let nextBeforeId = entries.last?.id
                let proceed: () -> Void = { [weak self] in
                    guard let self = self else { return }
                    if isLastPage || nextBefore == nil || nextBeforeId == nil {
                        Self.setServerListRetired(userId: userId)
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
