import UIKit

// O-2 拆分：隐私/用户协议服务器下发文字（自 BearySettingsViewController.swift 纯搬移，零行为变化）


/// 方案一：隐私政策 / 用户协议服务器下发文字（2026-11-01）。
/// 缓存按 doc + 语言分开存（privacy / terms × zh / en，各带 version / effective_at）；
/// 有网每次打开都拉，拉取失败或没网就用缓存，再没有缓存才用包内 BearyLegalTexts 兜底；
/// 登录页协议链接同走本路径（见 BearyWelcomeViewController.openLegalPage）。
/// 2026-12-20（D13/D14）：英文版与中文同版下发，按 App 语言取 zh/en；
/// 回包带 version / effective_at / change_summary / major，版本变化且为重大变更时
/// 存一条待提示，法律页打开后弹一次（新版本号、生效日期、主要改了什么）。
enum BearyLegalServerText {
    enum Doc: String {
        case privacy
        case terms
    }

    /// App 语言口径与 BearyLocalizedDate 一致：中文取 zh，其余取 en。
    static var lang: String { BearyLocalizedDate.isChinese ? "zh" : "en" }

    private static func key(_ name: String, for doc: Doc, lang: String) -> String {
        "beary_legal_" + name + "_" + doc.rawValue + "_" + lang
    }
    private static func textKey(for doc: Doc, language: String = lang) -> String { key("text", for: doc, lang: language) }
    private static func updatedKey(for doc: Doc, language: String = lang) -> String { key("updated_at", for: doc, lang: language) }
    private static func versionKey(for doc: Doc, language: String = lang) -> String { key("version", for: doc, lang: language) }
    private static func effectiveKey(for doc: Doc, language: String = lang) -> String { key("effective_at", for: doc, lang: language) }
    private static func noticeKey(for doc: Doc, language: String = lang) -> String { key("change_notice", for: doc, lang: language) }

    static func cachedText(for doc: Doc) -> String? {
        // N101：存量纯空白缓存不覆盖包内兜底。
        UserDefaults.standard.string(forKey: textKey(for: doc)).nonBlank
    }

    static func bundledText(for doc: Doc) -> String {
        if lang == "zh" {
            return doc == .privacy ? BearyLegalTexts.privacy : BearyLegalTexts.terms
        }
        return doc == .privacy ? BearyLegalTexts.privacyEN : BearyLegalTexts.termsEN
    }

    static func displayText(for doc: Doc) -> String {
        cachedText(for: doc) ?? bundledText(for: doc)
    }

    /// 法律页版本行：有版本号显「版本 X · 生效日期 Y」，只有更新日期时显更新日期；
    /// 都没有（未拉到过）返回 nil，该行不展示。
    static func cachedUpdatedAt(for doc: Doc) -> String? {
        let defaults = UserDefaults.standard
        if let version = defaults.string(forKey: versionKey(for: doc)).nonBlank {
            let effective = defaults.string(forKey: effectiveKey(for: doc)).nonBlank ?? version
            return String(format: NSLocalizedString("settings.legal_version_format", comment: ""), version, effective)
        }
        if let updated = defaults.string(forKey: updatedKey(for: doc)).nonBlank {
            return String(format: NSLocalizedString("settings.legal_updated_date", comment: ""), updated)
        }
        return nil
    }

    /// 取走待提示的重大变更说明（取后即清，只弹一次）；无则 nil。
    /// 两种语言的键一并清（R2-C P1-19）：notice 按拉取时语言分桶
    /// 存，期间切语言后旧语言键无人消费会永久残留；优先返回当前
    /// 语言那条，只有旧语言那条时也返回它（重大变更仍须提示一次）。
    static func consumeChangeNotice(for doc: Doc) -> String? {
        let defaults = UserDefaults.standard
        var notice: String?
        for language in [lang, lang == "zh" ? "en" : "zh"] {
            let key = noticeKey(for: doc, language: language)
            if notice == nil {
                notice = defaults.string(forKey: key)
            }
            defaults.removeObject(forKey: key)
        }
        return notice
    }

    /// 任一文档的待提示（法律页不区分 doc 时用）。
    static func consumeAnyChangeNotice() -> String? {
        consumeChangeNotice(for: .privacy) ?? consumeChangeNotice(for: .terms)
    }

    static func refresh(doc: Doc, completion: @escaping (String?) -> Void) {
        // 走 BearyAPI 统一出口（专用会话、Origin 头、日志、GET 网络错重试 1 次）；
        // 缓存与兜底语义不变：成功才写 UserDefaults，失败 completion(nil)，
        // 调用方继续显示缓存或包内文本。completion 仍在主线程回调（调用方直接改 UI）。
        // 请求时捕获语言：回包按捕获语言落缓存，期间切语言不串写、不刷当前页。
        let requestLang = lang
        // 升级基线：新键无版本时用旧缓存的更新日期（同为 yyyy-MM-dd）比对。
        let oldVersion = UserDefaults.standard.string(forKey: versionKey(for: doc, language: requestLang))
            ?? UserDefaults.standard.string(forKey: "beary_legal_updated_at_" + doc.rawValue)
        BearyAPI.shared.fetchLegalText(doc: doc.rawValue, lang: requestLang) { result in
            switch result {
            case .success(let resp):
                guard resp.ok, resp.doc == doc.rawValue, resp.lang == nil || resp.lang == requestLang, let text = resp.text.nonBlank else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                let defaults = UserDefaults.standard
                defaults.set(text, forKey: textKey(for: doc, language: requestLang))
                if let updated = resp.updatedAt.nonBlank {
                    defaults.set(updated, forKey: updatedKey(for: doc, language: requestLang))
                } else {
                    // 正文已覆盖而服务器未给日期：清旧日期键，防新正文配旧日期。
                    defaults.removeObject(forKey: updatedKey(for: doc, language: requestLang))
                }
                if let version = resp.version.nonBlank {
                    defaults.set(version, forKey: versionKey(for: doc, language: requestLang))
                    if let effective = resp.effectiveAt.nonBlank {
                        defaults.set(effective, forKey: effectiveKey(for: doc, language: requestLang))
                    } else {
                        defaults.removeObject(forKey: effectiveKey(for: doc, language: requestLang))
                    }
                    // 重大变更且本机见过旧版：存待提示，法律页弹一次。
                    // 首次拉到（无旧版）不弹，版本行已写明版本与生效日期。
                    if let oldVersion = oldVersion, oldVersion != version, resp.major == true {
                        let effective = resp.effectiveAt.nonBlank ?? version
                        let summary = resp.changeSummary.nonBlank ?? ""
                        let notice = String(
                            format: NSLocalizedString("settings.legal_change_notice_format", comment: ""),
                            version, effective, summary)
                        defaults.set(notice, forKey: noticeKey(for: doc, language: requestLang))
                    }
                }
                DispatchQueue.main.async { completion(lang == requestLang ? text : nil) }
            case .failure:
                DispatchQueue.main.async { completion(nil) }
            }
        }
    }
}
