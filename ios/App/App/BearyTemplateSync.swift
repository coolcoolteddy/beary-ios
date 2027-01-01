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

/// Local transport result; not a new LAN wire shape. Quarantined or
/// skipped records permit a safe valid subset but never a completed leg.
struct BearyTemplateSyncExchange {
    let records: [BearyTemplateSyncRecord]
    let isComplete: Bool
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

    /// Reject malformed/overflowing timestamps before converting to Int64.
    /// Preserve the existing millisecond truncation for valid historical rows.
    private static func timestampMs(_ seconds: Double) -> Int64? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let scaled = seconds * 1000
        guard scaled.isFinite, scaled < Double(Int64.max) else { return nil }
        return Int64(scaled)
    }

    static func updatedAtMs(of template: BearyDiaryTemplate) -> Int64? {
        guard timestampMs(template.createdAt) != nil, timestampMs(template.updatedAt) != nil else { return nil }
        return timestampMs(max(template.updatedAt, template.createdAt))
    }

    static func record(for template: BearyDiaryTemplate) -> BearyTemplateSyncRecord? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let stamp = updatedAtMs(of: template),
              let data = try? encoder.encode(template),
              let payload = String(data: data, encoding: .utf8) else { return nil }
        let result = BearyTemplateSyncRecord(templateId: template.id, updatedAt: stamp, deleted: 0, payload: payload)
        return Self.template(from: result) == nil ? nil : result
    }

    static func record(forTombstone tombstone: BearyDiaryTemplateStore.Tombstone) -> BearyTemplateSyncRecord? {
        let stripped = BearyDiaryTemplate(id: tombstone.id, name: "", body: "",
            createdAt: tombstone.deletedAt, updatedAt: tombstone.deletedAt)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let stamp = timestampMs(tombstone.deletedAt),
              let data = try? encoder.encode(stripped),
              let payload = String(data: data, encoding: .utf8) else { return nil }
        let result = BearyTemplateSyncRecord(templateId: tombstone.id, updatedAt: stamp, deleted: 1, payload: payload)
        return Self.template(from: result) == nil ? nil : result
    }

    /// The only admission gate for LAN and CloudKit merge candidates.
    /// The envelope's version, identity and deletion marker must agree
    /// with the decoded body. A broken higher version is not a deletion.
    static func template(from record: BearyTemplateSyncRecord) -> BearyDiaryTemplate? {
        guard record.deleted == 0 || record.deleted == 1,
              !record.templateId.isEmpty, !record.templateId.hasPrefix("preset-"),
              let data = record.payload.data(using: .utf8),
              let template = try? JSONDecoder().decode(BearyDiaryTemplate.self, from: data),
              template.id == record.templateId,
              updatedAtMs(of: template) == record.updatedAt else { return nil }
        if record.deleted == 1 {
            // Existing producer writes a stripped, equal-time tombstone.
            guard template.name.isEmpty, template.body.isEmpty,
                  template.createdAt == template.updatedAt else { return nil }
        } else {
            guard !template.name.trimmed.isEmpty, !template.body.trimmed.isEmpty else { return nil }
        }
        return template
    }

    private static func wins(_ candidate: BearyTemplateSyncRecord, over existing: BearyTemplateSyncRecord) -> Bool {
        if candidate.updatedAt != existing.updatedAt { return candidate.updatedAt > existing.updatedAt }
        if candidate.deleted != existing.deleted { return candidate.deleted == 1 }
        return candidate.payload > existing.payload
    }

    static func mergedSet(local: [BearyTemplateSyncRecord],
                          remote: [BearyTemplateSyncRecord]) -> [BearyTemplateSyncRecord] {
        var byId: [String: BearyTemplateSyncRecord] = [:]
        for record in local + remote {
            guard template(from: record) != nil else { continue }
            if let existing = byId[record.templateId], !wins(record, over: existing) { continue }
            byId[record.templateId] = record
        }
        return byId.values.sorted { $0.templateId < $1.templateId }
    }

    /// Actual returned versions must account for every outgoing ID. A
    /// missing or broken remote row is not a successful upload receipt.
    static func hasVerifiedCoverage(sent: [BearyTemplateSyncRecord],
                                    received: [BearyTemplateSyncRecord]) -> Bool {
        let remote = mergedSet(local: [], remote: received)
        let byId = Dictionary(uniqueKeysWithValues: remote.map { ($0.templateId, $0) })
        return sent.allSatisfy { local in
            guard template(from: local) != nil, let confirmed = byId[local.templateId] else { return false }
            return mergedSet(local: [local], remote: [confirmed]).first == confirmed
        }
    }

    /// Preserve all local rows or fail closed. Invalid local metadata must
    /// never vanish because it cannot be encoded into a sync record.
    private static func snapshot(of state: BearyDiaryTemplateStore.State) -> [BearyTemplateSyncRecord]? {
        var records: [BearyTemplateSyncRecord] = []
        var liveIds = Set<String>()
        var deletedIds = Set<String>()
        for template in state.templates {
            guard liveIds.insert(template.id).inserted,
                  let record = Self.record(for: template) else { return nil }
            records.append(record)
        }
        for tombstone in state.tombstones {
            guard deletedIds.insert(tombstone.id).inserted,
                  let record = Self.record(forTombstone: tombstone) else { return nil }
            records.append(record)
        }
        return mergedSet(local: records, remote: [])
    }

    func localSnapshot(accountId: Int) -> [BearyTemplateSyncRecord]? {
        guard let state = BearyDiaryTemplateStore.loadStateStrict(accountId: accountId) else { return nil }
        return Self.snapshot(of: state)
    }

    /// Merge only verified records. Invalid remote records never remove
    /// good local versions. A partial exchange may retain/apply good rows
    /// but cannot claim complete success to a LAN peer or sync status.
    @discardableResult
    func applyExchangeResult(_ records: [BearyTemplateSyncRecord],
                             accountId: Int, isCurrent: () -> Bool) -> Bool {
        let verified = records.filter { Self.template(from: $0) != nil }
        return BearyDiaryTemplateStore.withSyncStateTransaction {
            guard isCurrent(), let current = BearyDiaryTemplateStore.loadStateStrict(accountId: accountId),
                  let local = Self.snapshot(of: current) else { return false }
            let merged = Self.mergedSet(local: local, remote: verified)
            // Retain valid historical deletion evidence even if a newer
            // live version genuinely wins. Normalize the actual primary,
            // not just its already-collapsed outgoing snapshot.
            var tombstones: [String: BearyDiaryTemplateStore.Tombstone] = [:]
            for tombstone in current.tombstones {
                tombstones[tombstone.id] = tombstone
            }
            for record in verified where record.deleted == 1 {
                guard let template = Self.template(from: record) else { return false }
                if tombstones[record.templateId].map({ $0.deletedAt >= template.updatedAt }) != true {
                    tombstones[record.templateId] = .init(id: record.templateId, deletedAt: template.updatedAt)
                }
            }
            var state = BearyDiaryTemplateStore.State()
            state.backupRestoreTombstones = current.backupRestoreTombstones
            for record in merged {
                guard let template = Self.template(from: record) else { return false }
                if record.deleted == 0 { state.templates.append(template) }
            }
            state.tombstones = tombstones.values.sorted { $0.id < $1.id }
            state.templates.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
            var normalizedCurrent = current
            normalizedCurrent.templates.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
            normalizedCurrent.tombstones.sort { $0.id < $1.id }
            guard isCurrent() else { return false }
            if state != normalizedCurrent {
                guard BearyDiaryTemplateStore.applySyncedState(accountId: accountId, state: state),
                      BearyDiaryTemplateStore.loadStateStrict(accountId: accountId) == state else { return false }
            }
            return isCurrent() && verified.count == records.count
        }
    }

    func serveExchange(remote: [BearyTemplateSyncRecord], accountId: Int) -> [BearyTemplateSyncRecord]? {
        let identity = BearyTransportCommitIdentity.captureLANPeer(accountId: accountId)
        let session = SessionManager.shared.currentSessionGeneration
        let clear = BearyCloudKitCheckpointStore.currentClearEpoch
        return queue.sync {
            let current = {
                identity.isCurrentLANPeer() && SessionManager.shared.currentSessionGeneration == session
                    && BearyCloudKitCheckpointStore.currentClearEpoch == clear
            }
            guard applyExchangeResult(remote, accountId: accountId, isCurrent: current),
                  current() else { return nil }
            let result = localSnapshot(accountId: accountId)
            return current() ? result : nil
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
        let session = SessionManager.shared.currentSessionGeneration
        let clear = BearyCloudKitCheckpointStore.currentClearEpoch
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
            self.runTransport(accountId: userId, runId: runId, transport: transport, identity: identity, session: session, clear: clear)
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
                              identity: BearyTransportCommitIdentity?, session: Int, clear: Int) {
        guard let identity else { finishRun(accountId: accountId, runId: runId, synced: false); return }
        let current = {
            identity.isCurrent(transport: transport) && SessionManager.shared.currentSessionGeneration == session
                && BearyCloudKitCheckpointStore.currentClearEpoch == clear
        }
        guard current() else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        guard let local = localSnapshot(accountId: accountId) else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        guard current() else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        transport.syncTemplates(local) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard self.currentRunId == runId, self.syncingAccountId == accountId, current() else {
                    self.finishRun(accountId: accountId, runId: runId, synced: false)
                    return
                }
                switch result {
                case .success(let exchange):
                    let applied = identity.commit(transport: transport) {
                        self.applyExchangeResult(exchange.records, accountId: accountId, isCurrent: current)
                    }
                    let confirmed = exchange.isComplete && Self.hasVerifiedCoverage(sent: local, received: exchange.records)
                    self.finishRun(accountId: accountId, runId: runId, synced: applied && confirmed && current())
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
