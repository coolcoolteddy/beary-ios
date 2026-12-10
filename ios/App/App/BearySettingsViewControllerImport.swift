import UIKit
import UniformTypeIdentifiers

// O-2 拆分口径：设置页「导入日记」行——选文件 → 自动识别 → 预览页 →
// 确认后后台串行导入。只写本地落盘，不走登录、不走服务端；游客读 -1 号桶
// （与 Markdown 导出同口径）。手动对字段与 AI 识别是 PR-B。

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

    /// 选完文件：后台解析；没认出任何日记只 toast、不进预览页；
    /// 认出了进预览页等用户确认（确认前不写盘）。
    private func handleDiaryImportPicked(url: URL) {
        isDiaryImporting = true
        diaryImportButton.isEnabled = false
        setDiaryImportProgress(NSLocalizedString("settings.import.picking", comment: ""))
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = try? Data(contentsOf: url)
            let result = data.flatMap { BearyDiaryImport.parse(data: $0, fileName: url.lastPathComponent) }
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let result = result, !result.entries.isEmpty else {
                    self.resetDiaryImportState()
                    self.showToast(message: NSLocalizedString("settings.import.empty", comment: ""))
                    return
                }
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
                self.presentSettingsPage(preview)
            }
        }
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
