import Foundation

// ===== 日记模板（2026-12-07 Li 定：预置＋自定义一起做）=====
// 预置 5 套写在 xcstrings 里（名＋结构，中文定版待 Li 确认，英文为 agent
// 译法）；自定义模板存本地：账号桶单文件 Application Support/
// beary_diary_templates_<uid>.json，{templates:[...]}；Entry 模型与
// 服务端字段一律不动。
// 同步：自定义模板走 iCloud+LAN 同步腿（摆设审计第 9 条，
// BearyTemplateSync 整集交换 per-id LWW）；删除记墓碑随集传播，
// 墓碑不清理（清了长期离线设备会复活已删模板）。
// 测试 target 只编本文件：本文件只认字符串与调用方传入的 accountId，不碰
// SessionManager／BearyAPI（两者都不在测试 target 里）。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

struct BearyDiaryTemplate: Codable, Equatable {
    var id: String
    var name: String
    var body: String
    var createdAt: Double
    var updatedAt: Double = 0
}

enum BearyDiaryTemplateStore {
    // Serialize template-local read/modify/write transactions against sync.
    // This lock does not claim authority over external whole-app clear/backup writers.
    private static let stateLock = NSRecursiveLock()
    static func withSyncStateTransaction<T>(_ action: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return action()
    }


    /// 删除墓碑（同步传播用）：id + 删除时刻（秒）。
    struct Tombstone: Codable, Equatable {
        var id: String
        var deletedAt: Double
    }

    struct State: Codable, Equatable {
        var templates: [BearyDiaryTemplate] = []
        /// 老文件缺键按空解码（合成 Codable 认默认值）。
        var tombstones: [Tombstone] = []
        // Imported backup receipts only: not part of the sync snapshot.
        var backupRestoreTombstones: [Tombstone]? = nil
    }

    static func fileURL(accountId: Int) -> URL? {
        legacyFileURL(accountId: -1)
    }

    static func legacyFileURL(accountId: Int) -> URL? {
        guard let base = BearyPaths.appSupport else { return nil }
        return base.appendingPathComponent("beary_diary_templates_\(accountId).json")
    }

    /// 展示读：严格读的基础上，损坏且无 last-good 可恢复时回
    /// 空状态展示（原文件已隔离保留、已提示）；写路径一律走
    /// loadStateStrict，损坏中止写入，不拿空集整表覆盖。
    static func loadState(accountId: Int) -> State {
        loadStateStrict(accountId: accountId) ?? State()
    }

    static func loadTemplates(accountId: Int) -> [BearyDiaryTemplate] {
        return loadState(accountId: accountId).templates
    }

    /// 写盘＋回读校验（与 BearyEntrySyncStore.saveDay 同款口径）。
    /// 写前守卫：现有文件在却解不出时先隔离并中止本次写入，
    /// 不整表覆盖坏文件；写成功后存一份 last-good 供自愈。
    @discardableResult
    static func saveState(accountId: Int, state: State, shouldContinue: () -> Bool) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        // D23：高版本文件只读不写（先于损坏守卫判，免得把高版本当损坏隔离）。
        guard shouldContinue(), let url = fileURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeObject(state, encoder: JSONEncoder()) else { return false }
        guard BearyAuxStoreGuard.mayOverwriteFile(at: url, validate: {
            (try? JSONDecoder().decode(State.self, from: $0)) != nil
        }) else { return false }
        do {
            try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            guard shouldContinue() else { return false }
            try data.writeAtomically(to: url)
        } catch {
            return false
        }
        guard shouldContinue(), let roundTripped = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(State.self, from: roundTripped),
              decoded == state else { return false }
        guard shouldContinue() else { return false }
        BearyAuxStoreGuard.saveLastGood(data, for: url)
        return true
    }

    @discardableResult
    static func saveState(accountId: Int, state: State) -> Bool {
        saveState(accountId: accountId, state: state, shouldContinue: { true })
    }

    /// 存为模板：名字与正文都按 trim 后算，任一为空即拒绝（不落空模板）。
    @discardableResult
    static func saveTemplate(accountId: Int, name: String, body: String) -> BearyDiaryTemplate? {
        stateLock.lock()
        defer { stateLock.unlock() }
        let trimmedName = name.trimmed
        let trimmedBody = body.trimmed
        guard !trimmedName.isEmpty, !trimmedBody.isEmpty else { return nil }
        guard var state = loadStateStrict(accountId: accountId) else { return nil }
        let now = Date().timeIntervalSince1970
        let template = BearyDiaryTemplate(id: UUID().uuidString, name: trimmedName, body: trimmedBody, createdAt: now, updatedAt: now)
        state.templates.append(template)
        guard saveState(accountId: accountId, state: state) else { return nil }
        return template
    }

    @discardableResult
    static func renameTemplate(accountId: Int, templateId: String, name: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        let trimmed = name.trimmed
        guard !trimmed.isEmpty else { return false }
        guard var state = loadStateStrict(accountId: accountId) else { return false }
        guard let index = state.templates.firstIndex(where: { $0.id == templateId }) else { return false }
        state.templates[index].name = trimmed
        state.templates[index].updatedAt = Date().timeIntervalSince1970
        return saveState(accountId: accountId, state: state)
    }

    /// 删模板：只删模板本身，不动日记；记墓碑随同步腿传播
    /// 删除（同 id 旧墓碑刷新时刻，不重复记）。
    @discardableResult
    static func deleteTemplate(accountId: Int, templateId: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard var state = loadStateStrict(accountId: accountId) else { return false }
        guard state.templates.contains(where: { $0.id == templateId }) else { return false }
        state.templates.removeAll(where: { $0.id == templateId })
        let now = Date().timeIntervalSince1970
        if let index = state.tombstones.firstIndex(where: { $0.id == templateId }) {
            state.tombstones[index].deletedAt = max(
                state.tombstones[index].deletedAt, now)
        } else {
            state.tombstones.append(Tombstone(id: templateId, deletedAt: now))
        }
        return saveState(accountId: accountId, state: state)
    }

    /// 同步回集落盘（BearyTemplateSync 调用）：合并后全集
    /// 整表写（活模板 + 墓碑），写盘守卫同 saveState。
    @discardableResult
    static func applySyncedState(accountId: Int, state: State) -> Bool {
        saveState(accountId: accountId, state: state)
    }

    /// 严格读状态：文件不存在回空状态；文件在却解不出来时先
    /// 隔离原文件、再用 last-good 自愈恢复（恢复成功回恢复的
    /// 状态），无 last-good 可恢复回 nil——调用方据此中止
    /// 本次写入/并入，不把坏文件当空覆盖（与日记本同口径）。
    static func completeExportState(accountId: Int) -> State? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let url = fileURL(accountId: accountId) else { return nil }
        return BearyAuxStoreGuard.completeExportFile(State.self, at: url, empty: State())
    }

    static func loadStateStrict(accountId: Int) -> State? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let url = fileURL(accountId: accountId) else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else { return State() }
        if let data = try? Data(contentsOf: url),
           let state = try? JSONDecoder().decode(State.self, from: data) {
            return state
        }
        // D23：高版本文件解不出是版本问题不是损坏：不隔离、不自愈覆盖，
        // 原文件保留，写路径由 saveState 守卫拒绝（只读）。
        if let data = try? Data(contentsOf: url),
           BearyStoreSchema.isNewerThanSupported(data) { return nil }
        BearyAuxStoreGuard.quarantineFile(at: url)
        guard BearyAuxStoreGuard.restoreLastGood(for: url, validate: {
            (try? JSONDecoder().decode(State.self, from: $0)) != nil
        }), let data = try? Data(contentsOf: url),
           let healed = try? JSONDecoder().decode(State.self, from: data) else { return nil }
        return healed
    }

    /// 游客自定义模板并入账号桶：并集，同 id 内容相同去重；
    /// 不同内容 updatedAt（回落 createdAt）新者为主、同戳目标
    /// 为主，输家换新 id 追加为冲突副本。预置 id 不并（预置
    /// 本不落盘，游客文件里出现只可能是脏数据）。写盘回读校验
    /// 成功才删游客源文件；任一侧损坏保留源、下次登录重试。
    /// 单桶迁移：存量账号模板并入单桶，源不删（留存由迁移引擎管）。
    @discardableResult
    static func mergeLegacyTemplates(from sourceAccountId: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if sourceAccountId == -1 { return true }
        guard let sourceURL = legacyFileURL(accountId: sourceAccountId) else { return false }
        guard FileManager.default.fileExists(atPath: sourceURL.path) else { return true }
        guard let data = try? Data(contentsOf: sourceURL),
              let source = try? JSONDecoder().decode(State.self, from: data),
              var target = loadStateStrict(accountId: -1) else { return false }
        // 墓碑并入 + 已删模板不复活（删除时刻不早于模板
        // 更新时刻的入参整条跳过）。
        let tombstoneCountBefore = target.tombstones.count
        for tombstone in source.tombstones
        where !target.tombstones.contains(where: { $0.id == tombstone.id }) {
            target.tombstones.append(tombstone)
        }
        let incoming = source.templates.filter { template in
            !template.id.hasPrefix("preset-")
                && !target.tombstones.contains(where: {
                    $0.id == template.id
                        && $0.deletedAt >= max(template.updatedAt, template.createdAt)
                })
        }
        if incoming.isEmpty {
            // 只有墓碑并入也要落盘，否则删除不传播。
            return target.tombstones.count == tombstoneCountBefore
                || saveState(accountId: -1, state: target)
        }
        for template in incoming {
            guard let index = target.templates.firstIndex(where: { $0.id == template.id }) else {
                target.templates.append(template)
                continue
            }
            let existing = target.templates[index]
            if existing.name == template.name && existing.body == template.body { continue }
            let existingStamp = max(existing.updatedAt, existing.createdAt)
            let incomingStamp = max(template.updatedAt, template.createdAt)
            var loser = incomingStamp > existingStamp ? existing : template
            if incomingStamp > existingStamp { target.templates[index] = template }
            // 重试幂等：附属失败整桶重试时，输家副本已在目标里
            // （同名同正文、id 已换新）就不再造一份，免得累积。
            if target.templates.contains(where: {
                $0.id != template.id && $0.name == loser.name && $0.body == loser.body
            }) { continue }
            loser.id = UUID().uuidString
            target.templates.append(loser)
        }
        return saveState(accountId: -1, state: target)
    }

    @discardableResult
    static func mergeGuestTemplates(into accountId: Int, guestAccountId: Int = -1) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if accountId == guestAccountId { return true }
        guard accountId != guestAccountId,
              let guest = loadStateStrict(accountId: guestAccountId),
              var target = loadStateStrict(accountId: accountId) else { return false }
        // 墓碑并入 + 已删模板不复活（删除时刻不早于模板
        // 更新时刻的入参整条跳过）。
        let tombstoneCountBefore = target.tombstones.count
        for tombstone in guest.tombstones
        where !target.tombstones.contains(where: { $0.id == tombstone.id }) {
            target.tombstones.append(tombstone)
        }
        let incoming = guest.templates.filter { template in
            !template.id.hasPrefix("preset-")
                && !target.tombstones.contains(where: {
                    $0.id == template.id
                        && $0.deletedAt >= max(template.updatedAt, template.createdAt)
                })
        }
        if incoming.isEmpty {
            return target.tombstones.count == tombstoneCountBefore
                || saveState(accountId: accountId, state: target)
        }
        for template in incoming {
            guard let index = target.templates.firstIndex(where: { $0.id == template.id }) else {
                target.templates.append(template)
                continue
            }
            let existing = target.templates[index]
            if existing.name == template.name && existing.body == template.body {
                continue
            }
            let existingStamp = max(existing.updatedAt, existing.createdAt)
            let incomingStamp = max(template.updatedAt, template.createdAt)
            var loser = incomingStamp > existingStamp ? existing : template
            if incomingStamp > existingStamp {
                target.templates[index] = template
            }
            loser.id = UUID().uuidString
            target.templates.append(loser)
        }
        guard saveState(accountId: accountId, state: target) else { return false }
        // 单桶后 guest 即活桶，不清源。
        return true
    }

    /// 预置 6 套：名与结构走 xcstrings（中文定版待 Li 确认，英文为 agent 译法）。
    static var presets: [BearyDiaryTemplate] {
        return [
            BearyDiaryTemplate(id: "preset-daily", name: NSLocalizedString("template.preset.daily.name", comment: ""), body: NSLocalizedString("template.preset.daily.body", comment: ""), createdAt: 0),
            BearyDiaryTemplate(id: "preset-gratitude", name: NSLocalizedString("template.preset.gratitude.name", comment: ""), body: NSLocalizedString("template.preset.gratitude.body", comment: ""), createdAt: 0),
            BearyDiaryTemplate(id: "preset-reading", name: NSLocalizedString("template.preset.reading.name", comment: ""), body: NSLocalizedString("template.preset.reading.body", comment: ""), createdAt: 0),
            BearyDiaryTemplate(id: "preset-travel", name: NSLocalizedString("template.preset.travel.name", comment: ""), body: NSLocalizedString("template.preset.travel.body", comment: ""), createdAt: 0),
            BearyDiaryTemplate(id: "preset-weekly", name: NSLocalizedString("template.preset.weekly.name", comment: ""), body: NSLocalizedString("template.preset.weekly.body", comment: ""), createdAt: 0),
            BearyDiaryTemplate(id: "preset-accounting", name: NSLocalizedString("template.preset.accounting.name", comment: ""), body: NSLocalizedString("template.preset.accounting.body", comment: ""), createdAt: 0),
        ]
    }

    /// 列表副行：取正文前 3 个非空行，用 · 连起来（预置即三个小标题）。
    static func previewSubtitle(for template: BearyDiaryTemplate) -> String {
        let lines = template.body.components(separatedBy: .newlines).map { $0.trimmedWhitespace }.filter { !$0.isEmpty }
        return Array(lines.prefix(3)).joined(separator: " · ")
    }
}
