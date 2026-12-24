import Foundation

// ===== 自定义模板同步 v1（摆设审计第 9 条，2026-12-21）=====
// 自定义模板进 iCloud + 局域网同步集，换机不丢、删除传播。
// 此前模板只进备份包，手机建的模板 iPad 永远没有。
//
// 口径与草稿腿一致：整集交换、per-id last-write-wins 按
// updatedAt 毫秒、同毫秒墓碑胜。删除墓碑存模板 State 内
// （BearyDiaryTemplateStore.Tombstone），永不清理——清了长期
// 离线设备会复活已删模板。预置模板不进集（xcstrings 本地有）。
// 模板单桶存储（accountId 只作腿组合态/选路口径，落盘恒单桶），
// 游客 LAN 与登录 iCloud 都跑本腿。失败静默，下次 kick 重试。
// iCloud 新记录类型 DiaryTemplate 须先部署 CloudKit Production
// schema（只加不改），未部署时 iCloud 腿失败重试、局域网不受影响。

// MARK: - 线路类型

/// 模板同步记录（iCloud DiaryTemplate 记录与 LAN
/// opSyncTemplates 共用）：payload 为模板 JSON（墓碑正文剥空）。
struct BearyTemplateSyncRecord: Codable, Equatable {
    var templateId: String
    var updatedAt: Int64
    var deleted: Int
    var payload: String
}

/// 模板全集交换线形（LAN opSyncTemplates 用）。
struct BearyTemplateSyncList: Codable {
    var templates: [BearyTemplateSyncRecord]
}

// MARK: - 同步引擎

final class BearyTemplateSync {
    static let shared = BearyTemplateSync()
    private init() {}

    /// 本地改动后合批防抖（秒），与草稿腿同口径。
    static let changeDebounceSeconds: TimeInterval = 3

    private let queue = DispatchQueue(label: "beary.templateSync")
    private var syncingAccountId: Int?
    private var syncedAccountIdThisLaunch: Int?
    private var needsKick = false
    private var needsForceKick = false
    private var pendingChangeWorkItem: DispatchWorkItem?
    private var runCounter = 0
    private var currentRunId = 0

    // MARK: - 纯函数：记录编解码 / 合并（可单测）

    /// 模板同步毫秒：updatedAt（秒）优先，旧模板回落 createdAt。
    static func updatedAtMs(of template: BearyDiaryTemplate) -> Int64 {
        Int64(max(template.updatedAt, template.createdAt) * 1000)
    }

    static func record(for template: BearyDiaryTemplate) -> BearyTemplateSyncRecord? {
        guard !template.id.hasPrefix("preset-"),
              let data = try? JSONEncoder().encode(template),
              let payload = String(data: data, encoding: .utf8) else { return nil }
        return BearyTemplateSyncRecord(
            templateId: template.id,
            updatedAt: updatedAtMs(of: template),
            deleted: 0,
            payload: payload)
    }

    static func record(
        forTombstone tombstone: BearyDiaryTemplateStore.Tombstone
    ) -> BearyTemplateSyncRecord? {
        // 墓碑 payload 只留 id/时刻，正文不进集。
        let stripped = BearyDiaryTemplate(
            id: tombstone.id, name: "", body: "",
            createdAt: tombstone.deletedAt, updatedAt: tombstone.deletedAt)
        guard let data = try? JSONEncoder().encode(stripped),
              let payload = String(data: data, encoding: .utf8) else { return nil }
        return BearyTemplateSyncRecord(
            templateId: tombstone.id,
            updatedAt: Int64(tombstone.deletedAt * 1000),
            deleted: 1,
            payload: payload)
    }

    /// 同步记录 -> 模板：id 对不上、payload 解不出、预置 id
    /// 回 nil（坏条目由调用方隔离/跳过，不整集陪葬）。
    static func template(from record: BearyTemplateSyncRecord) -> BearyDiaryTemplate? {
        guard let data = record.payload.data(using: .utf8),
              let template = try? JSONDecoder().decode(
                BearyDiaryTemplate.self, from: data),
              template.id == record.templateId,
              !template.id.hasPrefix("preset-") else { return nil }
        return template
    }

    /// 两集 per-id 合并：updatedAt 大者胜；同毫秒墓碑胜；仍同
    /// 按 payload 字典序定胜负（确定性，不随入参顺序抖动）。
    static func mergedSet(local: [BearyTemplateSyncRecord],
                          remote: [BearyTemplateSyncRecord]) -> [BearyTemplateSyncRecord] {
        var byId: [String: BearyTemplateSyncRecord] = [:]
        for record in local + remote {
            guard let existing = byId[record.templateId] else {
                byId[record.templateId] = record
                continue
            }
            if record.updatedAt != existing.updatedAt {
                if record.updatedAt > existing.updatedAt {
                    byId[record.templateId] = record
                }
            } else if record.deleted != existing.deleted {
                if record.deleted != 0 { byId[record.templateId] = record }
            } else if record.payload > existing.payload {
                byId[record.templateId] = record
            }
        }
        return byId.values.sorted { $0.templateId < $1.templateId }
    }

    // MARK: - 本地全集 / 落盘

    /// 本地全集快照：全部自定义模板 + 删除墓碑。存储损坏回
    /// nil，调用方整腿失败，不拿空集覆盖对端。
    func localSnapshot(accountId: Int) -> [BearyTemplateSyncRecord]? {
        guard let state = BearyDiaryTemplateStore.loadStateStrict(
            accountId: accountId) else { return nil }
        var records: [BearyTemplateSyncRecord] = []
        var seen = Set<String>()
        for template in state.templates {
            guard let record = Self.record(for: template) else { continue }
            records.append(record)
            seen.insert(template.id)
        }
        for tombstone in state.tombstones where !seen.contains(tombstone.id) {
            guard let record = Self.record(forTombstone: tombstone)
            else { continue }
            records.append(record)
        }
        return records.sorted { $0.templateId < $1.templateId }
    }

    /// 交换回集落盘：与本地集 per-id 合并后整表写（活模板 +
    /// 墓碑）；本地存储损坏回 false 不覆盖。回集里没有的本地
    /// 条目保留（集不是全量删除承诺，删除只认墓碑）。
    @discardableResult
    func applyExchangeResult(_ records: [BearyTemplateSyncRecord],
                             accountId: Int) -> Bool {
        guard let local = localSnapshot(accountId: accountId) else {
            return false
        }
        let merged = Self.mergedSet(local: local, remote: records)
        var state = BearyDiaryTemplateStore.State()
        for record in merged {
            guard let template = Self.template(from: record) else {
                continue
            }
            if record.deleted != 0 {
                state.tombstones.append(.init(
                    id: record.templateId,
                    deletedAt: Double(record.updatedAt) / 1000))
            } else {
                state.templates.append(template)
            }
        }
        state.templates.sort {
            ($0.createdAt, $0.id) < ($1.createdAt, $1.id)
        }
        return BearyDiaryTemplateStore.applySyncedState(
            accountId: accountId, state: state)
    }

    /// LAN peer 模板交换：同队列串行合并落盘，回落盘后的
    /// 本地全集。
    func serveExchange(remote: [BearyTemplateSyncRecord],
                       accountId: Int) -> [BearyTemplateSyncRecord]? {
        queue.sync {
            guard applyExchangeResult(remote, accountId: accountId) else {
                return nil
            }
            return localSnapshot(accountId: accountId)
        }
    }

    // MARK: - 触发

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
            queue.async { [weak self] in
                guard let self = self, self.syncingAccountId != userId else { return }
                BearyEntrySync.shared.reportLegCleared(.templates, accountId: userId)
            }
            return
        }
        let identity = road.transport.map { BearyTransportCommitIdentity(accountId: userId, transport: $0) }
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
            BearyEntrySync.shared.reportLegStarted(.templates, accountId: userId, runId: runId, roadKind: road.kind)
            self.runTransport(accountId: userId, runId: runId, transport: transport, identity: identity)
        }
    }

    /// 本地模板有改动（新增/改名/删除）：防抖后跑一轮。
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
            self.queue.asyncAfter(deadline: .now() + BearyTemplateSync.changeDebounceSeconds, execute: item)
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

    private func runTransport(accountId: Int, runId: Int, transport: BearySyncTransport,
                              identity: BearyTransportCommitIdentity?) {
        guard let identity, identity.isCurrent(transport: transport) else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        guard let local = localSnapshot(accountId: accountId) else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        guard identity.isCurrent(transport: transport) else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        transport.syncTemplates(local) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                switch result {
                case .success(let merged):
                    let applied = identity.commit(transport: transport) {
                        self.applyExchangeResult(merged, accountId: accountId)
                    }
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
                BearyEntrySync.shared.reportLegFinished(.templates, accountId: accountId, runId: finishedRunId, succeeded: synced)
            })
            return
        }
        BearyEntrySync.shared.reportLegFinished(.templates, accountId: accountId, runId: runId, succeeded: synced)
    }
}
