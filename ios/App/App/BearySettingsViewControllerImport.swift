import UIKit
import UniformTypeIdentifiers

// O-2 拆分口径：设置页「导入日记」行——选文件 → 自动识别 → 预览页 →
// 确认后后台串行导入。只写本地落盘，不走登录、不走服务端；游客读 -1 号桶
// （与 Markdown 导出同口径）。认不出时先试 AI 识别，失败或置信度低时
// 回落手动对字段页（PR-B）；AI 只做映射建议，导入只在用户确认之后开始。

extension BearySettingsViewController {

    /// 导入行点按：系统文件选择器，只认 .zip／.md／.lld（榴莲日记导出包）。
    /// 导入在途时不接新的点按。
    @objc func importDiaryButtonTapped() {
        guard !isDiaryImporting else { return }
        let markdownType = UTType(filenameExtension: "md") ?? UTType.plainText
        let durianType = UTType(tag: "lld", tagClass: .filenameExtension, conformingTo: .zip) ?? UTType.zip
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.zip, markdownType, durianType], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    /// 导入行副文案：识别中／导入进度；nil = 清空（无静态副文案）。
    private func setDiaryImportProgress(_ text: String?) {
        DispatchQueue.main.async { [weak self] in
            self?.diaryImportDetailLabel.text = text ?? ""
        }
    }

    private func resetDiaryImportState() {
        isDiaryImporting = false
        diaryImportButton.isEnabled = true
        setDiaryImportProgress(nil)
    }

    /// 选完文件：后台解析；认出了进预览页等用户确认（确认前不写盘）；
    /// 没认出、但结构可辨（CSV 列／JSON 键）时先试 AI 识别，失败回落手动；
    /// 连结构都没有只 toast、不进预览页。
    private func handleDiaryImportPicked(url: URL) {
        isDiaryImporting = true
        diaryImportButton.isEnabled = false
        setDiaryImportProgress(NSLocalizedString("settings.import.picking", comment: ""))
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = try? Data(contentsOf: url)
            let result = data.flatMap { BearyDiaryImport.parse(data: $0, fileName: url.lastPathComponent) }
            let structure = (result == nil || result?.entries.isEmpty == true)
                ? data.flatMap { BearyDiaryImport.inspectUnrecognized(data: $0, fileName: url.lastPathComponent) }
                : nil
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let result = result, !result.entries.isEmpty {
                    self.presentImportPreview(result: result, accountId: accountId)
                    return
                }
                guard let structure = structure else {
                    self.resetDiaryImportState()
                    self.showToast(message: NSLocalizedString("settings.import.empty", comment: ""))
                    return
                }
                self.analyzeThenMap(structure: structure, accountId: accountId)
            }
        }
    }

    private func presentImportPreview(result: BearyDiaryImport.ParseResult, accountId: Int) {
        let preview = BearyDiaryImportPreviewViewController(entries: result.entries)
        preview.modalPresentationStyle = .fullScreen
        preview.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        preview.onConfirm = { [weak self, weak preview] in
            preview?.dismiss(animated: true)
            self?.runDiaryImport(result: result, accountId: accountId)
        }
        preview.onCancel = { [weak self] in
            self?.resetDiaryImportState()
        }
        presentSettingsPage(preview)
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
            manual?.dismiss(animated: true)
            self?.confirmManualMapping(structure: structure, mapping: mapping, accountId: accountId)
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

    /// 预览页确认后：后台串行导，行副文案显示进度；完成按导入／跳过／
    /// 未导照片三段 toast。整批失败（0 篇导入且无跳过）才报失败重试。
    private func runDiaryImport(result: BearyDiaryImport.ParseResult, accountId: Int) {
        BearyDiaryImport.runImport(entries: result.entries, accountId: accountId, progress: { [weak self] done, total in
            self?.setDiaryImportProgress(String(format: NSLocalizedString("settings.import.importing", comment: ""), done, total))
        }, completion: { [weak self] outcome in
            guard let self = self else { return }
            self.resetDiaryImportState()
            if outcome.failed > 0, outcome.imported == 0, outcome.skipped == 0 {
                self.showToast(message: NSLocalizedString("settings.import.failed_retry", comment: ""))
                return
            }
            var parts: [String] = []
            if outcome.imported > 0 || outcome.skipped == 0 {
                parts.append(String(format: NSLocalizedString("settings.import.imported", comment: ""), outcome.imported, outcome.skipped))
            } else {
                parts.append(String(format: NSLocalizedString("settings.import.skipped", comment: ""), outcome.skipped))
            }
            if outcome.photosSkipped > 0 {
                parts.append(String(format: NSLocalizedString("settings.import.no_photos", comment: ""), outcome.photosSkipped))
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
