import Foundation

// ===== 留话同步 v1（专家 r3 第 20 项，2026-12-20）=====
// 「过去的自己」留话进 iCloud + 局域网同步集，换机不丢。此前留话只有
// 休眠的 Beary 服务器路（路线门永不返回 cloud），实际只存本机、界面
// 长期挂「仅保存在本机，等待同步」。
//
// 口径与日记/草稿/日记本腿一致：整集交换、per-id last-write-wins 按
// updatedAt 毫秒、同毫秒墓碑胜。留话行不可变，唯一变更是撤回，撤回行
// 即墓碑（deleted=1、正文不进集）；墓碑另有独立台账（PastSelfStore），
// 200 行裁剪丢掉墓碑行后仍由台账出集，离线旧副本带不回已撤回正文。
// 只留本机（isDeviceOnly）原篇的留话不外发（创建时标记 + 出集时按
// 现行原篇状态复核）；暗格/上锁原篇照常同步，与日记一致。
// 服务器路旧标志 localOnly/revokeSynced 不动：本腿确认只记
// deviceSynced，服务器路若恢复仍按旧标志补推，不漏。deviceSynced 只
// 在对端/iCloud 回集里逐条回显本行时置位，整集成功不粗清。
// 触发与草稿/本腿同口径：登录账号整轮 kick、本地留话/撤回后防抖
// kick；游客不跑（留话入口本身要求登录）。失败静默，下次 kick 重试。
// iCloud 新记录类型 PastSelfMessage 须先部署 CloudKit Production
// schema（只加不改），未部署时 iCloud 腿失败重试、局域网不受影响。

// MARK: - 线路类型

/// 留话同步记录（iCloud PastSelfMessage 记录与 LAN opSyncPastSelf
/// 共用）：payload 为留话 JSON（本地标志已剥，墓碑正文为空）。
struct BearyPastSelfSyncRecord: Codable, Equatable {
    var messageId: String
    var updatedAt: Int64
    var deleted: Int
    var payload: String
}

/// 留话全集交换线形（LAN opSyncPastSelf 用）。
struct BearyPastSelfSyncList: Codable {
    var messages: [BearyPastSelfSyncRecord]
}

// MARK: - 同步引擎

final class BearyPastSelfSync {
    static let shared = BearyPastSelfSync()
    private init() {}

    /// 本地改动后合批防抖（秒），与草稿/本腿同口径。
    static let changeDebounceSeconds: TimeInterval = 3

    private let queue = DispatchQueue(label: "beary.pastSelfSync")
    private var syncingAccountId: Int?
    private var syncedAccountIdThisLaunch: Int?
    private var needsKick = false
    private var needsForceKick = false
    private var pendingChangeWorkItem: DispatchWorkItem?
    private var runCounter = 0
    private var currentRunId = 0

    // MARK: - 纯函数：记录编解码 / 合并（可单测）

    /// 留话的同步毫秒：撤回时刻优先于创建时刻（撤回是唯一变更）。
    static func updatedAtMs(of message: PastSelfMessage) -> Int64 {
        Int64(max(message.createdAtMs, message.revokedAtMs ?? 0))
    }

    /// 留话 -> 同步记录：本地标志（localOnly/revokeSynced/
    /// deviceSynced）不进集；墓碑正文剥空，只留链元数据。
    static func record(for message: PastSelfMessage) -> BearyPastSelfSyncRecord? {
        var stripped = message
        stripped.localOnly = false
        stripped.revokeSynced = false
        stripped.deviceSynced = false
        if stripped.revokedAtMs != nil { stripped.body = "" }
        guard let data = try? JSONEncoder().encode(stripped),
              let payload = String(data: data, encoding: .utf8) else { return nil }
        return BearyPastSelfSyncRecord(
            messageId: message.id,
            updatedAt: updatedAtMs(of: message),
            deleted: message.revokedAtMs != nil ? 1 : 0,
            payload: payload)
    }

    /// 同步记录 -> 留话：id 对不上、payload 解不出回 nil（坏条目
    /// 由调用方隔离/跳过，不整集陪葬）。deleted 与 revoked_at
    /// 不一致时以墓碑为准补齐，不让已撤回行复活。
    static func message(from record: BearyPastSelfSyncRecord) -> PastSelfMessage? {
        guard let data = record.payload.data(using: .utf8),
              var message = try? JSONDecoder().decode(PastSelfMessage.self, from: data),
              message.id == record.messageId else { return nil }
        if record.deleted != 0, message.revokedAtMs == nil {
            message.revokedAtMs = Int(record.updatedAt)
        }
        return message
    }

    /// 两集 per-id 合并：updatedAt 大者胜；同毫秒墓碑胜；仍同
    /// 按 payload 字典序定胜负（确定性，不随入参顺序抖动）。
    static func mergedSet(local: [BearyPastSelfSyncRecord],
                          remote: [BearyPastSelfSyncRecord]) -> [BearyPastSelfSyncRecord] {
        var byId: [String: BearyPastSelfSyncRecord] = [:]
        for record in local + remote {
            guard let existing = byId[record.messageId] else {
                byId[record.messageId] = record
                continue
            }
            if record.updatedAt != existing.updatedAt {
                if record.updatedAt > existing.updatedAt { byId[record.messageId] = record }
            } else if record.deleted != existing.deleted {
                if record.deleted != 0 { byId[record.messageId] = record }
            } else if record.payload > existing.payload {
                byId[record.messageId] = record
            }
        }
        return byId.values.sorted { $0.messageId < $1.messageId }
    }

    // MARK: - 本地全集 / 落盘

    /// 本地全集快照：全部留话行 + 墓碑台账（行已被裁剪的墓碑
    /// 仍出集）；只留本机原篇的留话不外发。存储损坏回 nil，
    /// 调用方整腿失败，不拿空集覆盖对端。
    func localSnapshot(accountId: Int) -> [BearyPastSelfSyncRecord]? {
        let store = PastSelfStore(userId: accountId)
        guard !store.isStoreCorrupt else { return nil }
        let deviceOnlyIds = Set(BearyDiaryBookStore.localEntries(accountId: accountId)
            .filter { $0.isDeviceOnly }.compactMap { $0.id })
        func exportable(_ message: PastSelfMessage) -> Bool {
            message.originDeviceOnly != true && !deviceOnlyIds.contains(message.originEntryId)
        }
        var records: [BearyPastSelfSyncRecord] = []
        var seen = Set<String>()
        for message in store.loadAll() where exportable(message) {
            guard let record = Self.record(for: message) else { continue }
            records.append(record)
            seen.insert(message.id)
        }
        for tombstone in store.tombstoneMessages()
        where exportable(tombstone) && !seen.contains(tombstone.id) {
            guard let record = Self.record(for: tombstone) else { continue }
            records.append(record)
        }
        return records.sorted { $0.messageId < $1.messageId }
    }

    /// 交换回集落盘：逐条解码后并入本地（缺失行不删，集不是
    /// 全量删除承诺）；回集里回显的行记 deviceSynced。整集
    /// 解不出或本地存储损坏回 false。
    @discardableResult
    func applyExchangeResult(_ records: [BearyPastSelfSyncRecord], accountId: Int) -> Bool {
        let messages = records.compactMap { Self.message(from: $0) }
        guard records.isEmpty || !messages.isEmpty else { return false }
        return PastSelfStore(userId: accountId).applySyncedMessages(messages)
    }

    /// LAN peer 留话交换：同队列串行合并落盘，回落盘后的本地
    /// 全集（调用方凭回显逐条确认，不凭整集成功粗清）。
    func serveExchange(remote: [BearyPastSelfSyncRecord],
                       accountId: Int) -> [BearyPastSelfSyncRecord]? {
        queue.sync {
            guard applyExchangeResult(remote, accountId: accountId) else { return nil }
            return localSnapshot(accountId: accountId)
        }
    }

    // MARK: - 触发

    /// force 为手动立即同步（绕过本启动已同步去重与仅 WiFi 门）；
    /// road 为整轮入口已定死的路，传入时不再选第二次。
    func kickIfNeeded(userId: Int, force: Bool = false,
                      road resolvedRoad: (kind: BearySyncTransportKind, transport: BearySyncTransport?)? = nil,
                      bypassLaunchDedupe: Bool = false,
                      onWifiBlocked: (() -> Void)? = nil) {
        if !force, BearySyncPreferences.autoSyncBlockedByWifiOnly() {
            onWifiBlocked?()
            return
        }
        let road = resolvedRoad ?? BearyEntrySync.shared.resolveRoad(accountId: userId)
        guard let transport = road.transport else {
            // 本地路/休眠服务器路不跑本腿：清组合态旧失败登记，
            // 不把没跑的轮次留成失败（服务器留话补推走旧路）。
            queue.async { [weak self] in
                guard let self = self, self.syncingAccountId != userId else { return }
                BearyEntrySync.shared.reportLegCleared(.pastSelf, accountId: userId)
            }
            return
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.syncingAccountId == userId {
                self.needsKick = true
                if force { self.needsForceKick = true }
                return
            }
            if self.syncedAccountIdThisLaunch == userId && !self.needsKick && !force && !bypassLaunchDedupe {
                return
            }
            self.syncingAccountId = userId
            self.syncedAccountIdThisLaunch = nil
            self.needsKick = false
            self.needsForceKick = false
            self.runCounter += 1
            self.currentRunId = self.runCounter
            let runId = self.currentRunId
            BearyEntrySync.shared.reportLegStarted(.pastSelf, accountId: userId, runId: runId, roadKind: road.kind)
            self.runTransport(accountId: userId, runId: runId, transport: transport)
        }
    }

    /// 本地留话有改动（新增/撤回）：防抖后跑一轮。
    func noteLocalChange(accountId: Int?) {
        guard let accountId = accountId else { return }
        queue.async { [weak self] in
            guard let self = self else { return }
            self.needsKick = true
            self.pendingChangeWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.kickIfNeeded(userId: accountId)
            }
            self.pendingChangeWorkItem = item
            self.queue.asyncAfter(deadline: .now() + BearyPastSelfSync.changeDebounceSeconds, execute: item)
        }
    }

    func noteLoggedOut() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.syncingAccountId = nil
            self.syncedAccountIdThisLaunch = nil
            self.needsKick = false
            self.pendingChangeWorkItem?.cancel()
            self.pendingChangeWorkItem = nil
        }
    }

    /// 看门狗放弃卡死的一轮（组合态侧调用）：清在途标志，
    /// 下一次 kick 能重新开跑；迟到回包照常落盘对账。
    func abandonStuckRun(runId: Int) {
        queue.async { [weak self] in
            guard let self = self, self.currentRunId == runId else { return }
            let stuckAccountId = self.syncingAccountId
            self.syncingAccountId = nil
            self.currentRunId = 0
            if self.needsKick, let stuckAccountId = stuckAccountId {
                self.needsKick = false
                let pendingForce = self.needsForceKick
                self.needsForceKick = false
                self.kickIfNeeded(userId: stuckAccountId, force: pendingForce)
            }
        }
    }

    // MARK: - 一轮同步（整集交换）

    private func runTransport(accountId: Int, runId: Int, transport: BearySyncTransport) {
        guard let local = localSnapshot(accountId: accountId) else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        transport.syncPastSelf(local) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                switch result {
                case .success(let merged):
                    let applied = self.applyExchangeResult(merged, accountId: accountId)
                    self.finishRun(accountId: accountId, runId: runId, synced: applied)
                case .failure:
                    self.finishRun(accountId: accountId, runId: runId, synced: false)
                }
            }
        }
    }

    private func finishRun(accountId: Int, runId: Int, synced: Bool) {
        guard currentRunId == runId, syncingAccountId == accountId else { return }
        syncingAccountId = nil
        if synced {
            syncedAccountIdThisLaunch = accountId
        }
        if needsKick {
            let finishedRunId = runId
            let pendingForce = needsForceKick
            needsForceKick = false
            needsKick = false
            kickIfNeeded(userId: accountId, force: pendingForce, bypassLaunchDedupe: true, onWifiBlocked: {
                BearyEntrySync.shared.reportLegFinished(.pastSelf, accountId: accountId, runId: finishedRunId, succeeded: synced)
            })
            return
        }
        BearyEntrySync.shared.reportLegFinished(.pastSelf, accountId: accountId, runId: runId, succeeded: synced)
    }
}
