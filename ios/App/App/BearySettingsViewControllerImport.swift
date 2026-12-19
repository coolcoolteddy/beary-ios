import UIKit
import UniformTypeIdentifiers

// O-2 拆分口径：设置页「导入日记」行——选文件 → 自动识别 → 预览页 →
// 确认后后台串行导入。只写本地落盘，不走登录、不走服务端；游客读 -1 号桶
// （与 Markdown 导出同口径）。认不出时先试 AI 识别，失败或置信度低时
// 回落手动对字段页（PR-B）；AI 只做映射建议，导入只在用户确认之后开始。
// 纯文本（.md，如一叶日记）走脱敏切篇：本地脱敏后调 segment 模式，
// 按回的行号去本地原文建篇（本文件 analyzeThenSegment），切篇不可用时
// 同样回落手动对字段页——手动页的角色对应的是行种类，日期行即分界。

extension BearySettingsViewController {

    /// 导入行点按：系统文件选择器。认自动识别的 .zip／.md／.lld（榴莲
    /// 日记导出包）／.json／.csv／.db／.sqlite（榴莲库单文件），以及只能
    /// 走脱敏 AI／手动对字段兜底的 .txt／.html／.xml／.enex／.jsonl。
    /// 不放开 UTType.data：未知二进制选进来也认不出，还可能全量读入撑爆内存。
    /// 导入在途时不接新的点按。
    /// 导入先选来源一步（Day One／Markdown／榴莲／其他文件），
    /// 选完再开文件选择器；识别仍走同一自动识别链，来源只帮
    /// 用户对上自己手里的导出文件，不改解析口径。
    @objc func importDiaryButtonTapped() {
        guard !isDiaryImporting else { return }
        let sources = [
            "settings.import.source_dayone",
            "settings.import.source_markdown",
            "settings.import.source_durian",
            "settings.import.source_other",
        ]
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.import.source_title", comment: ""), message: nil, actions: sources.map { key in
            BearyConfirmSheet.Action(title: NSLocalizedString(key, comment: ""), style: .default, handler: { [weak self] in
                self?.presentDiaryImportPicker()
            })
        })
    }

    private func presentDiaryImportPicker() {
        guard !isDiaryImporting else { return }
        let markdownType = UTType(filenameExtension: "md") ?? UTType.plainText
        func dynamicType(_ ext: String, conformingTo parent: UTType) -> UTType {
            UTType(tag: ext, tagClass: .filenameExtension, conformingTo: parent) ?? parent
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [
            UTType.zip, markdownType, dynamicType("lld", conformingTo: .zip),
            UTType.json, UTType.commaSeparatedText, UTType.plainText, UTType.html,
            UTType.xml, dynamicType("enex", conformingTo: .xml),
            dynamicType("jsonl", conformingTo: .plainText),
            dynamicType("db", conformingTo: .data),
            dynamicType("sqlite", conformingTo: .data),
            // 旧版 Markdown 导出无扩展名、保存后落成 .bin 的包：
            // 放行 .bin 进选择器，解析按 PK 魔数认 zip（parse 先查
            // 魔数不看扩展名），非 zip 的 .bin 认不出照常 toast。
            dynamicType("bin", conformingTo: .data),
        ], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: BearyMotion.animated(true))
    }

    /// 导入行副文案：识别中／导入进度；nil = 清空（无静态副文案）。
    private func setDiaryImportProgress(_ text: String?) {
        DispatchQueue.main.async { [weak self] in
            self?.importExportDetailLabel.text = text ?? ""
            self?.diaryImportButton.accessibilityValue = text
        }
    }

    /// 在途切号守卫：选文件时钉住的账号与当前账号不一致即取消，
    /// 不把整批写进已切走的旧桶（游客 -1 登录后同样取消、重新导入）。
    private func diaryImportAccountStillCurrent(_ accountId: Int) -> Bool {
        if (SessionManager.shared.currentUser?.id ?? -1) == accountId { return true }
        resetDiaryImportState()
        showToast(message: NSLocalizedString("settings.import.cancelled_account_switched", comment: ""))
        return false
    }

    private func resetDiaryImportState() {
        isDiaryImporting = false
        diaryImportButton.isEnabled = true
        setDiaryImportProgress(nil)
    }

    /// 选完文件：后台解析；认出了进预览页等用户确认（确认前不写盘）；
    /// 没认出、但结构可辨（CSV 列／JSON 键／纯文本行）时先试 AI 识别，
    /// 失败回落手动；连结构都没有只 toast、不进预览页。
    /// 纯文本走脱敏切篇（analyzeThenSegment），CSV/JSON 走字段映射（analyzeThenMap）。
    private func handleDiaryImportPicked(url: URL) {
        isDiaryImporting = true
        diaryImportButton.isEnabled = false
        setDiaryImportProgress(NSLocalizedString("settings.import.picking", comment: ""))
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // ZIP 流式解压到临时文件，不整包读进内存；认不出走兜底
            // 探测时才读文件，且限大小（超限不读、直接 toast）。
            let result = BearyDiaryImport.parse(url: url, fileName: url.lastPathComponent)
            var structure: BearyDiaryImport.UnrecognizedStructure?
            if result == nil || (result?.entries.isEmpty == true && result?.budgetExceeded != true) {
                result?.cleanupTempFiles()
                let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
                if size <= BearyDiaryImport.maxTextFileBytes,
                   let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) {
                    structure = BearyDiaryImport.inspectUnrecognized(data: data, fileName: url.lastPathComponent)
                }
            }
            DispatchQueue.main.async {
                guard let self = self else {
                    result?.cleanupTempFiles()
                    return
                }
                guard self.diaryImportAccountStillCurrent(accountId) else {
                    result?.cleanupTempFiles()
                    return
                }
                if let result = result, !result.entries.isEmpty {
                    if result.budgetExceeded {
                        // 部分内容因全局预算超限未解出：先明说再进预览，
                        // 不让用户以为整包都认全了。
                        guard self.presentedViewController == nil else {
                            result.cleanupTempFiles()
                            self.resetDiaryImportState()
                            return
                        }
                        BearyConfirmSheet.show(
                            from: self,
                            title: NSLocalizedString("settings.import.budget_exceeded_title", comment: ""),
                            message: NSLocalizedString("settings.import.budget_exceeded_partial", comment: ""),
                            actions: [
                                BearyConfirmSheet.Action(title: NSLocalizedString("settings.import.budget_exceeded_continue", comment: ""), style: .default, handler: { [weak self] in
                                    self?.presentImportPreview(result: result, accountId: accountId)
                                }),
                                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel, handler: { [weak self] in
                                    result.cleanupTempFiles()
                                    self?.resetDiaryImportState()
                                }),
                            ],
                            onDismissWithoutAction: { [weak self] in
                                result.cleanupTempFiles()
                                self?.resetDiaryImportState()
                            }
                        )
                        return
                    }
                    self.presentImportPreview(result: result, accountId: accountId)
                    return
                }
                if let result = result, result.budgetExceeded {
                    result.cleanupTempFiles()
                    self.resetDiaryImportState()
                    self.showToast(message: NSLocalizedString("settings.import.budget_exceeded", comment: ""))
                    return
                }
                // 认出榴莲库却一篇都没有：说清是库里没可导的篇，
                // 不再落到笼统的「没有认出日记」让人以为格式不支持。
                if let result = result, result.kind == .durian {
                    result.cleanupTempFiles()
                    self.resetDiaryImportState()
                    self.showToast(message: NSLocalizedString("settings.import.durian_empty", comment: ""))
                    return
                }
                guard let structure = structure else {
                    self.resetDiaryImportState()
                    let lower = url.lastPathComponent.lowercased()
                    let isArchive = lower.hasSuffix(".zip") || lower.hasSuffix(".lld")
                        || lower.hasSuffix(".db") || lower.hasSuffix(".sqlite")
                        || lower.hasSuffix(".bin")
                    self.showToast(message: NSLocalizedString(
                        isArchive ? "settings.import.unrecognized_file" : "settings.import.empty",
                        comment: ""))
                    return
                }
                // AI 识别门（纯本地定版＋续查 17）：默认手动对字段；
                // 未登录不发请求。云端分析为可选：每次导入都独立明示
                // 脱敏非 100%，用户点确认才发，取消走手动映射，
                // 不因曾经同意过而默认自动发送。
                if accountId == SessionManager.localAccountId || SessionManager.shared.cloudSessionExpired {
                    self.presentManualMapping(structure: structure, suggestion: nil, noteKey: nil, accountId: accountId)
                } else {
                    BearyConfirmSheet.show(
                        from: self,
                        title: NSLocalizedString("settings.import.ai_consent_title", comment: ""),
                        message: NSLocalizedString("settings.import.ai_consent_message", comment: ""),
                        actions: [
                            BearyConfirmSheet.Action(title: NSLocalizedString("settings.import.ai_consent_confirm", comment: ""), style: .default, handler: { [weak self] in
                                guard let self = self else { return }
                                BearyDiaryImportAnalyze.recordConsent(accountId: accountId)
                                if structure.textLines != nil {
                                    self.analyzeThenSegment(structure: structure, accountId: accountId)
                                } else {
                                    self.analyzeThenMap(structure: structure, accountId: accountId)
                                }
                            }),
                            BearyConfirmSheet.Action(title: NSLocalizedString("settings.import.ai_consent_manual", comment: ""), style: .cancel, handler: { [weak self] in
                                self?.presentManualMapping(structure: structure, suggestion: nil, noteKey: nil, accountId: accountId)
                            }),
                        ],
                        onDismissWithoutAction: { [weak self] in
                            self?.presentManualMapping(structure: structure, suggestion: nil, noteKey: nil, accountId: accountId)
                        }
                    )
                }
            }
        }
    }

    private func presentImportPreview(result: BearyDiaryImport.ParseResult, accountId: Int) {
        // 预告要读本机全量日记算重复，走后台算完再弹预览，首帧数字即准；
        // 顺序传 result.entries 原序，与 runImport 实际导入顺序一致。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let forecast = BearyDiaryImport.previewForecast(entries: result.entries, accountId: accountId)
            DispatchQueue.main.async {
                guard let self = self else {
                    result.cleanupTempFiles()
                    return
                }
                let preview = BearyDiaryImportPreviewViewController(entries: result.entries, forecast: forecast)
                preview.modalPresentationStyle = .fullScreen
                preview.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
                preview.onConfirm = { [weak self, weak preview] in
                    preview?.dismiss(animated: BearyMotion.animated(true))
                    self?.runDiaryImport(result: result, accountId: accountId)
                }
                preview.onCancel = { [weak self] in
                    result.cleanupTempFiles()
                    self?.resetDiaryImportState()
                }
                self.presentSettingsPage(preview)
            }
        }
    }

    /// 自动识别认不出、但结构可辨：先试 AI 拿映射建议；置信度低或映射
    /// 缺日期／正文时不采信建议，纯手动；AI 不可用／限流／断网时带一句
    /// 提示回落手动。未登录（401）等其余失败静默回落手动。
    private func analyzeThenMap(structure: BearyDiaryImport.UnrecognizedStructure, accountId: Int) {
        setDiaryImportProgress(NSLocalizedString("settings.import.ai_analyzing", comment: ""))
        BearyDiaryImportAnalyze.analyze(
            fileKind: structure.fileKind,
            structure: structure.aiStructure,
            samples: structure.aiSamples
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard self.diaryImportAccountStillCurrent(accountId) else { return }
                switch result {
                case .success(let mapping)
                    where mapping.isUsable && mapping.confidence >= BearyDiaryImportAnalyze.lowConfidenceThreshold:
                    self.presentManualMapping(
                        structure: structure, suggestion: mapping.fieldMapping,
                        noteKey: "settings.import.ai_suggestion", accountId: accountId)
                case .success:
                    self.presentManualMapping(
                        structure: structure, suggestion: nil,
                        noteKey: nil, accountId: accountId)
                case .failure(let failure):
                    let noteKey: String? = {
                        switch failure {
                        case .unavailable, .modelError, .network:
                            return "settings.import.ai_unavailable"
                        case .rateLimited:
                            return "settings.import.ai_rate_limited"
                        default:
                            return nil
                        }
                    }()
                    self.presentManualMapping(
                        structure: structure, suggestion: nil,
                        noteKey: noteKey, accountId: accountId)
                }
            }
        }
    }

    /// 纯文本（.md）认不出时：本地脱敏后调 segment 模式切篇；切篇可用
    /// 且置信度够时，按回的行号去本地原文建篇，建出篇来进预览页等用户
    /// 确认（预览里看到的是本地原文，不是 AI 回的内容）；切篇一篇都建
    /// 不出来、低置信度、或 AI 不可用／限流／断网时，回落手动对字段页
    /// （roles 可预填 segment 的映射建议，日期行即分界）。绝不编造日期。
    private func analyzeThenSegment(structure: BearyDiaryImport.UnrecognizedStructure, accountId: Int) {
        guard let textLines = structure.textLines else {
            presentManualMapping(structure: structure, suggestion: nil, noteKey: nil, accountId: accountId)
            return
        }
        setDiaryImportProgress(NSLocalizedString("settings.import.ai_analyzing", comment: ""))
        let desensitized = BearyDiaryImportDesensitize.desensitize(lines: textLines)
        BearyDiaryImportAnalyze.segment(
            fileKind: structure.fileKind,
            structure: desensitized.structure,
            samples: desensitized.samples
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard self.diaryImportAccountStillCurrent(accountId) else { return }
                switch result {
                case .success(let segment)
                    where segment.isUsable && segment.mapping.confidence >= BearyDiaryImportAnalyze.lowConfidenceThreshold:
                    let built = BearyDiaryImport.buildEntriesFromSegments(
                        lines: textLines, segments: segment.entries,
                        mapping: segment.mapping, visibleLineCount: desensitized.sentLines.count)
                    if built.entries.isEmpty {
                        self.presentManualMapping(
                            structure: structure, suggestion: segment.mapping.fieldMapping,
                            noteKey: "settings.import.ai_suggestion", accountId: accountId)
                    } else {
                        let result = BearyDiaryImport.ParseResult(
                            kind: .generic, entries: built.entries,
                            skippedEntries: built.skipped, skippedMedia: 0)
                        self.presentImportPreview(result: result, accountId: accountId)
                    }
                case .success(let segment):
                    let suggestion = segment.mapping.confidence >= BearyDiaryImportAnalyze.lowConfidenceThreshold
                        ? segment.mapping.fieldMapping : nil
                    self.presentManualMapping(
                        structure: structure, suggestion: suggestion,
                        noteKey: suggestion == nil ? nil : "settings.import.ai_suggestion",
                        accountId: accountId)
                case .failure(let failure):
                    let noteKey: String? = {
                        switch failure {
                        case .unavailable, .modelError, .network:
                            return "settings.import.ai_unavailable"
                        case .rateLimited:
                            return "settings.import.ai_rate_limited"
                        default:
                            return nil
                        }
                    }()
                    self.presentManualMapping(
                        structure: structure, suggestion: nil,
                        noteKey: noteKey, accountId: accountId)
                }
            }
        }
    }

    private func presentManualMapping(
        structure: BearyDiaryImport.UnrecognizedStructure,
        suggestion: BearyDiaryImport.FieldMapping?,
        noteKey: String?,
        accountId: Int
    ) {
        setDiaryImportProgress(nil)
        let manual = BearyDiaryImportManualMappingViewController(
            structure: structure, suggestion: suggestion, noteKey: noteKey)
        manual.modalPresentationStyle = .fullScreen
        manual.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        manual.onConfirm = { [weak self, weak manual] mapping in
            // 等 dismiss 动画完成再弹预览：动画期间 presentedViewController
            // 仍是手动页，presentSettingsPage 的 guard 会把预览吞掉且
            // 导入行锁死（D11-1）。
            manual?.dismiss(animated: BearyMotion.animated(true)) {
                self?.confirmManualMapping(structure: structure, mapping: mapping, accountId: accountId)
            }
        }
        manual.onCancel = { [weak self] in
            self?.resetDiaryImportState()
        }
        presentSettingsPage(manual)
    }

    /// 手动页确认映射后：按映射建待导入篇，0 篇仍 toast；有篇进现有预览页，
    /// 再由用户点「导入」才开始导。
    private func confirmManualMapping(
        structure: BearyDiaryImport.UnrecognizedStructure,
        mapping: BearyDiaryImport.FieldMapping,
        accountId: Int
    ) {
        guard diaryImportAccountStillCurrent(accountId) else { return }
        let built = BearyDiaryImport.buildEntries(from: structure, mapping: mapping)
        guard !built.entries.isEmpty else {
            resetDiaryImportState()
            showToast(message: NSLocalizedString("settings.import.empty", comment: ""))
            return
        }
        let result = BearyDiaryImport.ParseResult(
            kind: .generic, entries: built.entries,
            skippedEntries: built.skipped, skippedMedia: 0)
        presentImportPreview(result: result, accountId: accountId)
    }

    /// 预览页确认后：后台串行导，行副文案显示进度；完成 toast 说清完整度
    /// （导入／跳过含解析跳过／失败／未导照片），部分失败不吞失败篇数。
    /// 整批失败（0 篇导入且无跳过）才报失败重试。
    private func runDiaryImport(result: BearyDiaryImport.ParseResult, accountId: Int) {
        guard diaryImportAccountStillCurrent(accountId) else {
            result.cleanupTempFiles()
            return
        }
        BearyDiaryImport.runImport(entries: result.entries, collections: result.collections, accountId: accountId, shouldContinue: {
            (SessionManager.shared.currentUser?.id ?? -1) == accountId
        }, progress: { [weak self] done, total in
            self?.setDiaryImportProgress(String(format: NSLocalizedString("settings.import.importing", comment: ""), done, total))
        }, completion: { [weak self] outcome in
            result.cleanupTempFiles()
            guard let self = self else { return }
            self.resetDiaryImportState()
            if outcome.cancelledAccountSwitched {
                self.showToast(message: NSLocalizedString("settings.import.cancelled_account_switched", comment: ""))
                return
            }
            let skipped = outcome.skipped + result.skippedEntries
            if outcome.failed > 0, outcome.imported == 0, skipped == 0 {
                self.showToast(message: NSLocalizedString("settings.import.failed_retry", comment: ""))
                return
            }
            var parts: [String] = []
            if outcome.imported > 0 || skipped == 0 {
                parts.append(String(format: NSLocalizedString("settings.import.imported", comment: ""), outcome.imported, skipped))
            } else {
                parts.append(String(format: NSLocalizedString("settings.import.skipped", comment: ""), skipped))
            }
            if outcome.failed > 0 {
                parts.append(String(format: NSLocalizedString("settings.import.failed_count", comment: ""), outcome.failed))
            }
            if outcome.photosSkipped > 0 {
                parts.append(NSString.localizedStringWithFormat(NSLocalizedString("settings.import.no_photos", comment: "") as NSString, outcome.photosSkipped) as String)
            }
            self.showToast(message: parts.joined(separator: "，"))
        })
    }
}

extension BearySettingsViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        handleDiaryImportPicked(url: url)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        // 取消即不导入，导入态本就没进，不复位。
    }
}
