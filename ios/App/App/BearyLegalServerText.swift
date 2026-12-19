import UIKit

// O-2 拆分：隐私/用户协议服务器下发文字（自 BearySettingsViewController.swift 纯搬移，零行为变化）


/// 方案一：隐私政策 / 用户协议服务器下发文字（2026-11-01）。
/// 缓存按 doc 分开存（privacy / terms 各一键 + 各一个 updated_at 键）；
/// 有网每次打开都拉，拉取失败或没网就用缓存，再没有缓存才用包内 BearyLegalTexts 兜底；
/// 登录页协议链接同走本路径（见 BearyWelcomeViewController.openLegalPage）。
enum BearyLegalServerText {
    enum Doc: String {
        case privacy
        case terms
    }

    private static func textKey(for doc: Doc) -> String { "beary_legal_text_" + doc.rawValue }
    private static func updatedKey(for doc: Doc) -> String { "beary_legal_updated_at_" + doc.rawValue }

    static func cachedText(for doc: Doc) -> String? {
        UserDefaults.standard.string(forKey: textKey(for: doc))
    }

    static func bundledText(for doc: Doc) -> String {
        doc == .privacy ? BearyLegalTexts.privacy : BearyLegalTexts.terms
    }

    static func displayText(for doc: Doc) -> String {
        cachedText(for: doc) ?? bundledText(for: doc)
    }

    /// 已存的服务器更新日期（refresh 成功时随正文一起存；未拉到过则为 nil，法律页不展示该行）。
    static func cachedUpdatedAt(for doc: Doc) -> String? {
        UserDefaults.standard.string(forKey: updatedKey(for: doc))
    }

    static func refresh(doc: Doc, completion: @escaping (String?) -> Void) {
        // 走 BearyAPI 统一出口（专用会话、Origin 头、日志、GET 网络错重试 1 次）；
        // 缓存与兜底语义不变：成功才写 UserDefaults，失败 completion(nil)，
        // 调用方继续显示缓存或包内文本。completion 仍在主线程回调（调用方直接改 UI）。
        BearyAPI.shared.fetchLegalText(doc: doc.rawValue) { result in
            switch result {
            case .success(let resp):
                guard resp.ok, resp.doc == doc.rawValue, let text = resp.text, !text.isEmpty else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                UserDefaults.standard.set(text, forKey: textKey(for: doc))
                if let updated = resp.updatedAt {
                    UserDefaults.standard.set(updated, forKey: updatedKey(for: doc))
                } else {
                    // 正文已覆盖而服务器未给日期：清旧日期键，防新正文配旧日期。
                    UserDefaults.standard.removeObject(forKey: updatedKey(for: doc))
                }
                DispatchQueue.main.async { completion(text) }
            case .failure:
                DispatchQueue.main.async { completion(nil) }
            }
        }
    }
}
