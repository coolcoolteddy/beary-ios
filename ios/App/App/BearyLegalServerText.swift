import UIKit

// O-2 拆分：隐私/用户协议服务器下发文字（自 BearySettingsViewController.swift 纯搬移，零行为变化）


/// 方案一：隐私政策 / 用户协议服务器下发文字（2026-11-01）。
/// 缓存按 doc + 语言分开存（privacy / terms × zh / en，各带 version / effective_at）；
/// 有网每次打开都拉，拉取失败或没网就用不低于包内版本的缓存，否则用包内 BearyLegalTexts 兜底；
/// 登录页协议链接同走本路径（见 BearyWelcomeViewController.openLegalPage）。
/// 2026-12-20（D13/D14）：英文版与中文同版下发，按 App 语言取 zh/en；
/// 回包带 version / effective_at / change_summary / major，版本变化且为重大变更时
/// 存一条待提示，法律页打开后弹一次（新版本号、生效日期、主要改了什么）。
/// 版本单调守卫：版本为 yyyy-MM-dd 日期串，字典序即新旧序。展示与落缓存都以
/// max(缓存版本, 包内 BearyLegalTexts.version) 为下限——旧缓存/服务端回滚的
/// 低版本不盖包内新版，同版本允许更新正文，版本缺失一律按低于包内处理。
enum BearyLegalServerText {
    typealias Doc = BearyLegalNoticeStore.Doc
    private static let noticeStore = BearyLegalNoticeStore(defaults: .standard)

    /// App 语言口径与 BearyLocalizedDate 一致：中文取 zh，其余取 en。
    static var lang: String { BearyLocalizedDate.isChinese ? "zh" : "en" }

    private static func key(_ name: String, for doc: Doc, lang: String) -> String {
        "beary_legal_" + name + "_" + doc.rawValue + "_" + lang
    }
    private static func textKey(for doc: Doc, language: String = lang) -> String { key("text", for: doc, lang: language) }
    private static func updatedKey(for doc: Doc, language: String = lang) -> String { key("updated_at", for: doc, lang: language) }
    private static func versionKey(for doc: Doc, language: String = lang) -> String { key("version", for: doc, lang: language) }
    private static func effectiveKey(for doc: Doc, language: String = lang) -> String { key("effective_at", for: doc, lang: language) }

    static func cachedText(for doc: Doc) -> String? {
        // N101：存量纯空白缓存不覆盖包内兜底。
        UserDefaults.standard.string(forKey: textKey(for: doc)).nonBlank
    }

    private static func cachedVersion(for doc: Doc, language: String = lang) -> String? {
        UserDefaults.standard.string(forKey: versionKey(for: doc, language: language)).nonBlank
    }

    /// 当前展示/落缓存的版本下限：缓存与包内取较高者；缓存无版本（旧缓存）
    /// 按低于包内处理，下限即包内版本。
    private static func versionFloor(for doc: Doc, language: String = lang) -> String {
        max(cachedVersion(for: doc, language: language) ?? "", BearyLegalTexts.version)
    }

    /// 缓存正文是否可展示：有正文且缓存版本不低于包内版本。
    private static func cachedTextIsCurrent(for doc: Doc) -> Bool {
        guard cachedText(for: doc) != nil,
              let version = cachedVersion(for: doc) else { return false }
        return version >= BearyLegalTexts.version
    }

    static func bundledText(for doc: Doc) -> String {
        if lang == "zh" {
            return doc == .privacy ? BearyLegalTexts.privacy : BearyLegalTexts.terms
        }
        return doc == .privacy ? BearyLegalTexts.privacyEN : BearyLegalTexts.termsEN
    }

    static func displayText(for doc: Doc) -> String {
        // 缓存版本低于包内（或无版本）时展示包内，不让旧缓存长期盖新版。
        if cachedTextIsCurrent(for: doc), let cached = cachedText(for: doc) {
            return cached
        }
        return bundledText(for: doc)
    }

    /// 法律页版本行与 displayText 同源：展示缓存显缓存版本/生效日期，
    /// 展示包内显包内版本（生效日期同版本日，与回包缺 effective_at 时的
    /// 回落口径一致），不出现新正文配旧版本行。
    static func cachedUpdatedAt(for doc: Doc) -> String? {
        let defaults = UserDefaults.standard
        if cachedTextIsCurrent(for: doc), let version = cachedVersion(for: doc) {
            let effective = defaults.string(forKey: effectiveKey(for: doc)).nonBlank ?? version
            return String(format: NSLocalizedString("settings.legal_version_format", comment: ""), version, effective)
        }
        let bundled = BearyLegalTexts.version
        return String(format: NSLocalizedString("settings.legal_version_format", comment: ""), bundled, bundled)
    }

    /// 一次展示只取当前文档，不因缓存读取或打开别的法律全文而消费。
    static func pendingChangeNotice(for doc: Doc, language: String) -> BearyLegalNoticeStore.Snapshot? {
        noticeStore.pending(doc: doc, preferredLanguage: language)
    }

    static func acknowledgeDisplayedChangeNotice(_ notice: BearyLegalNoticeStore.Snapshot,
                                                 evidence: BearyLegalNoticeStore.DisplayEvidence) {
        noticeStore.acknowledgeDisplayed(notice, evidence: evidence)
    }

    static func refresh(doc: Doc, completion: @escaping (String?) -> Void) {
        // 走 BearyAPI 统一出口（专用会话、Origin 头、日志、GET 网络错重试 1 次）；
        // 缓存与兜底语义不变：成功才写 UserDefaults，失败 completion(nil)，
        // 调用方继续显示缓存或包内文本。completion 仍在主线程回调（调用方直接改 UI）。
        // 请求时捕获语言：回包按捕获语言落缓存，期间切语言不串写、不刷当前页。
        let requestLang = lang
        BearyAPI.shared.fetchLegalText(doc: doc.rawValue, lang: requestLang) { result in
            switch result {
            case .success(let resp):
                // 版本下限（缓存与包内较高者）在回包落地时现算：请求在途期间
                // 另一路刷新已把缓存推高时，低版本回包仍盖不掉高版本缓存。
                // 它同时是重大变更提示的比对基线（用户当前看到的就是这一版）。
                let floorVersion = versionFloor(for: doc, language: requestLang)
                // 单调守卫：回包版本缺失或低于下限（服务端回滚/误发旧版）
                // 不落缓存、不换当前页正文；同版本允许更新正文。
                guard resp.ok, resp.doc == doc.rawValue, resp.lang == nil || resp.lang == requestLang,
                      let text = resp.text.nonBlank,
                      let version = resp.version.nonBlank, version >= floorVersion else {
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
                defaults.set(version, forKey: versionKey(for: doc, language: requestLang))
                if let effective = resp.effectiveAt.nonBlank {
                    defaults.set(effective, forKey: effectiveKey(for: doc, language: requestLang))
                } else {
                    defaults.removeObject(forKey: effectiveKey(for: doc, language: requestLang))
                }
                // 重大变更且版本高于当前展示版：存待提示，法律页弹一次。
                // 同版本更新正文、或回包正是包内版时不弹，版本行已写明版本。
                if floorVersion != version, resp.major == true {
                    let effective = resp.effectiveAt.nonBlank ?? version
                    let summary = resp.changeSummary.nonBlank ?? ""
                    let notice = String(
                        format: NSLocalizedString("settings.legal_change_notice_format", comment: ""),
                        version, effective, summary)
                    noticeStore.record(doc: doc, language: requestLang, version: version, message: notice)
                }
                DispatchQueue.main.async { completion(lang == requestLang ? text : nil) }
            case .failure:
                DispatchQueue.main.async { completion(nil) }
            }
        }
    }
}
