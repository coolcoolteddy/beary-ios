import Foundation

// ===== 日记模板（2026-12-07 Li 定：预置＋自定义一起做）=====
// 预置 5 套写在 xcstrings 里（名＋结构，中文定版待 Li 确认，英文为 agent
// 译法）；自定义模板存本地：账号桶单文件 Application Support/
// beary_diary_templates_<uid>.json，{templates:[...]}；Entry 模型与
// 服务端字段一律不动。
// 同步：本支不同步——设置同步服务端有同款白名单，新键需服务端改动，另开支做。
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

    struct State: Codable, Equatable {
        var templates: [BearyDiaryTemplate] = []
    }

    static func fileURL(accountId: Int) -> URL? {
        guard let base = FileManager.appSupportDirectory else { return nil }
        return base.appendingPathComponent("beary_diary_templates_\(accountId).json")
    }

    static func loadState(accountId: Int) -> State {
        guard let url = fileURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(State.self, from: data) else { return State() }
        return state
    }

    static func loadTemplates(accountId: Int) -> [BearyDiaryTemplate] {
        return loadState(accountId: accountId).templates
    }

    /// 写盘＋回读校验（与 BearyEntrySyncStore.saveDay 同款口径）。
    @discardableResult
    static func saveState(accountId: Int, state: State) -> Bool {
        guard let url = fileURL(accountId: accountId),
              let data = try? JSONEncoder().encode(state) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            return false
        }
        guard let roundTripped = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(State.self, from: roundTripped),
              decoded == state else { return false }
        return true
    }

    /// 存为模板：名字与正文都按 trim 后算，任一为空即拒绝（不落空模板）。
    @discardableResult
    static func saveTemplate(accountId: Int, name: String, body: String) -> BearyDiaryTemplate? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedBody.isEmpty else { return nil }
        var state = loadState(accountId: accountId)
        let now = Date().timeIntervalSince1970
        let template = BearyDiaryTemplate(id: UUID().uuidString, name: trimmedName, body: trimmedBody, createdAt: now, updatedAt: now)
        state.templates.append(template)
        guard saveState(accountId: accountId, state: state) else { return nil }
        return template
    }

    @discardableResult
    static func renameTemplate(accountId: Int, templateId: String, name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var state = loadState(accountId: accountId)
        guard let index = state.templates.firstIndex(where: { $0.id == templateId }) else { return false }
        state.templates[index].name = trimmed
        state.templates[index].updatedAt = Date().timeIntervalSince1970
        return saveState(accountId: accountId, state: state)
    }

    /// 删模板：只删模板本身，不动日记。
    @discardableResult
    static func deleteTemplate(accountId: Int, templateId: String) -> Bool {
        var state = loadState(accountId: accountId)
        guard state.templates.contains(where: { $0.id == templateId }) else { return false }
        state.templates.removeAll(where: { $0.id == templateId })
        return saveState(accountId: accountId, state: state)
    }

    /// 预置 5 套：名与结构走 xcstrings（中文定版待 Li 确认，英文为 agent 译法）。
    static var presets: [BearyDiaryTemplate] {
        return [
            BearyDiaryTemplate(id: "preset-daily", name: NSLocalizedString("template.preset.daily.name", comment: ""), body: NSLocalizedString("template.preset.daily.body", comment: ""), createdAt: 0),
            BearyDiaryTemplate(id: "preset-gratitude", name: NSLocalizedString("template.preset.gratitude.name", comment: ""), body: NSLocalizedString("template.preset.gratitude.body", comment: ""), createdAt: 0),
            BearyDiaryTemplate(id: "preset-reading", name: NSLocalizedString("template.preset.reading.name", comment: ""), body: NSLocalizedString("template.preset.reading.body", comment: ""), createdAt: 0),
            BearyDiaryTemplate(id: "preset-travel", name: NSLocalizedString("template.preset.travel.name", comment: ""), body: NSLocalizedString("template.preset.travel.body", comment: ""), createdAt: 0),
            BearyDiaryTemplate(id: "preset-weekly", name: NSLocalizedString("template.preset.weekly.name", comment: ""), body: NSLocalizedString("template.preset.weekly.body", comment: ""), createdAt: 0),
        ]
    }

    /// 列表副行：取正文前 3 个非空行，用 · 连起来（预置即三个小标题）。
    static func previewSubtitle(for template: BearyDiaryTemplate) -> String {
        let lines = template.body.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return Array(lines.prefix(3)).joined(separator: " · ")
    }
}
