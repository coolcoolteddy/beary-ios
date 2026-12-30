import UIKit

// O-2 拆分：诊断日志专门页（private 放宽）（自 BearySettingsViewController.swift 纯搬移，零行为变化）


// 94 包：诊断日志专门页（设置页通用分区进入；显示 DiagFile 全部保留日志，
// 打开时重读最新；复制全部进剪贴板，清空需二次确认）。
final class BearyDiagnosticsViewController: UIViewController {
    private var logGeneration: UInt64 = 0
    private var clearing = false
    private let textView = UITextView()
    private weak var recordingSwitch: UISwitch?
    // 审计-个人页设置：诊断页复制/清空钮改 BearyHit44Button——视觉（字号/
    // 颜色/间距）不动，仅热区扩到 44pt（旧约 20pt 高）。
    private let copyButton = BearyHit44Button(type: .system)
    private let clearButton = BearyHit44Button(type: .system)
    /// 审计第 2 项：顶栏与正文列共用同一等值宽度约束，宽度由
    /// updateSubpageColumnWidths 按当前屏宽算出（见 columnWidth(forViewWidth:)）。
    private var topBarColumnWidth: NSLayoutConstraint?
    private var contentColumnWidth: NSLayoutConstraint?
    /// 116 子页空白守卫（同 BearySettingsSubpages.swift 守卫说明）。
    private let subpageLayoutGuard = BearySubpageLayoutGuard()
    private var topBarView: UIView?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg

        let closeButton = BearyGlassButton.navCircle(type: .system)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setTitle(nil, for: .normal)
        closeButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()

        let titleLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.pageTitleFont(), color: BearyColors.ink, alignment: .center, lineBreakMode: .byTruncatingTail)
        titleLabel.text = NSLocalizedString("settings.diagnostics.title", comment: "")

        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(closeButton)
        topBar.addSubview(titleLabel)
        NSLayoutConstraint.activate([
            closeButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 0),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            // 标题不压返回钮：左侧让出返回钮＋8，右侧对称留白，长标题居中截断。
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: closeButton.trailingAnchor, constant: BearySpace.sm),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: topBar.trailingAnchor, constant: -(44 + BearySpace.sm)),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            closeButton.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: 0),
            closeButton.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: 0),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: BearySpace.tightGap),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: -BearySpace.tightGap),
        ] + BearySubpageTopBarHeight.constraints(for: topBar, titleLabel: titleLabel))

        copyButton.translatesAutoresizingMaskIntoConstraints = false
        copyButton.setTitle(NSLocalizedString("common.copy_all", comment: ""), for: .normal)
        copyButton.setTitleColor(BearyColors.ink, for: .normal)
        // 第十轮审计文案 g：未读到日志前先隐藏，reloadLog 按有无日志决定显隐；
        // 按钮标题恒为「复制全部」，不把说明文字塞进操作按钮。
        BearyMotion.setHidden(true, on: copyButton)
        copyButton.titleLabel?.font = BearyDynamicType.smallActionFont()
        copyButton.titleLabel?.adjustsFontForContentSizeCategory = true
        copyButton.addTarget(self, action: #selector(copyTapped), for: .touchUpInside)
        copyButton.bearyAddPressFeedback()
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.setTitle(NSLocalizedString("snapshot_list.clear_action", comment: ""), for: .normal)
        clearButton.setTitleColor(BearyColors.destructiveText, for: .normal)
        clearButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        clearButton.titleLabel?.adjustsFontForContentSizeCategory = true
        clearButton.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        clearButton.bearyAddPressFeedback()
        let actionRow = UIStackView(arrangedSubviews: [copyButton, clearButton])
        actionRow.translatesAutoresizingMaskIntoConstraints = false
        actionRow.axis = .horizontal
        actionRow.spacing = BearySpace.xxl
        actionRow.alignment = .center

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = BearyDynamicType.diagnosticsFont()
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = BearyColors.ink
        textView.backgroundColor = .clear
        // 清默认 5pt padding，左右内边距 20 与上方操作行左缘对齐。
        textView.textContainer.lineFragmentPadding = 0
        let textInset: CGFloat = 20
        textView.textContainerInset = UIEdgeInsets(top: BearySpace.md, left: textInset, bottom: BearySpace.md, right: textInset)

        // 记录开关确认的是已提交的记录状态，不提前显示尚未落定的值。
        let recording = BearyDiagnosticRecordingGate.shared.settingState
        let record = BearySettingsUI.makeSwitchRow(
            title: NSLocalizedString("settings.diagnostics.record_title", comment: ""),
            detail: NSLocalizedString("settings.diagnostics.record_detail", comment: ""),
            isOn: recording.enabled, isEnabled: !recording.changing,
            target: self, action: #selector(recordSwitchChanged(_:)))
        let recordRow = record.row
        recordingSwitch = record.toggle
        NotificationCenter.default.addObserver(self, selector: #selector(refreshRecordingSwitch),
            name: BearyDiagnosticRecordingGate.settingDidChange, object: BearyDiagnosticRecordingGate.shared)
        refreshRecordingSwitch()
        recordRow.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(topBar)
        view.addSubview(actionRow)
        view.addSubview(recordRow)
        view.addSubview(textView)
        topBarView = topBar
        // 审计第 2 项：顶栏与正文列同宽居中，宽度由 updateSubpageColumnWidths
        // 经 columnWidth(forViewWidth:) 统一算出，不再用全宽（priority 750）
        // ＋ ≤600（必需）两约束协商——后者在 601…820pt 区间会把两列都提前
        // 卡在 600pt；操作行跟顶栏左缘 +20 不变。
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            actionRow.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 8),
            actionRow.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 20),
            recordRow.topAnchor.constraint(equalTo: actionRow.bottomAnchor, constant: 8),
            recordRow.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 20),
            recordRow.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -20),
            textView.topAnchor.constraint(equalTo: recordRow.bottomAnchor, constant: 8),
            textView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
        topBarColumnWidth = topBar.widthAnchor.constraint(equalToConstant: 0)
        topBarColumnWidth?.isActive = true
        contentColumnWidth = textView.widthAnchor.constraint(equalToConstant: 0)
        contentColumnWidth?.isActive = true
        updateSubpageColumnWidths()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshRecordingSwitch()
        subpageLayoutGuard.resetForAppearance()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateSubpageColumnWidths()
        subpageLayoutGuard.applyIfNeeded(page: "诊断日志", view: view, topView: topBarView, contentViews: [textView], presentation: "fullScreen+fadeRise")
    }

    /// 列宽唯一计算入口：BearySettingsSubpages.updateSubpageColumnWidths
    /// 同款 ≥821 门禁——仅 iPad 且宽 ≥821 锁 600 居中，其余全宽减 32（规范 §3 内容列）。
    /// 本页顶栏与正文列原即同宽居中，故共用此值；600 上限不再以独立约束形式存在。
    private func columnWidth(forViewWidth w: CGFloat) -> CGFloat {
        BearyDesktop.isWide(w) ? BearyDesktop.columnWidth : max(w - 32, 0)
    }

    /// 列宽只由 view.bounds 定；顶栏与正文列在同一入口算出同一目标值、
    /// 写入各自等值约束；bounds 为 0 时跳过不钉死；值不变时不写，避免布局环。
    /// viewDidLayoutSubviews 每轮调用，故分屏 / 旋转改宽时两列同步跟进。
    private func updateSubpageColumnWidths() {
        let w = view.bounds.width
        guard w > 0 else { return }
        let target = columnWidth(forViewWidth: w)
        if topBarColumnWidth?.constant != target {
            topBarColumnWidth?.constant = target
        }
        if contentColumnWidth?.constant != target {
            contentColumnWidth?.constant = target
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 117 终态偏离兜底：动画结束后的最终帧再校一次。
        subpageLayoutGuard.applyAfterAppearance(page: "诊断日志", view: view, topView: topBarView, contentViews: [textView], presentation: "fullScreen+fadeRise")
        reloadLog()
    }

    private func reloadLog() {
        guard !clearing else { return }
        let generation = logGeneration
        DiagFile.linesAsync { [weak self] lines in
            guard let self, self.logGeneration == generation,
                  self.viewIfLoaded?.window != nil else { return }
            if lines.isEmpty {
                self.textView.text = NSLocalizedString("settings.diagnostics.empty", comment: "")
                self.textView.textColor = BearyColors.gray
                // 第十轮审计文案 g：无日志时隐藏「复制全部」钮（规范 §12），
                // 空态说明只由正文区「暂无诊断日志」承担，不把说明文字塞进操作按钮。
                BearyMotion.setHidden(true, on: self.copyButton)
            } else {
                self.textView.text = lines.joined(separator: "\n")
                self.textView.textColor = BearyColors.ink
                BearyMotion.setHidden(false, on: self.copyButton)
            }
        }
    }

    @objc private func refreshRecordingSwitch() {
        let state = BearyDiagnosticRecordingGate.shared.settingState
        recordingSwitch?.setOn(state.enabled, animated: false)
        recordingSwitch?.isEnabled = !state.changing
    }

    @objc private func recordSwitchChanged(_ sender: UISwitch) {
        let gate = BearyDiagnosticRecordingGate.shared
        let requested = sender.isOn
        sender.setOn(gate.committedEnabled, animated: false)
        sender.isEnabled = false
        let accepted = gate.setEnabled(requested) { [weak self] actual in
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshRecordingSwitch()
                if actual != requested, self.viewIfLoaded?.window != nil {
                    BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
                }
            }
        }
        if !accepted { refreshRecordingSwitch() }
    }

    @objc private func closeTapped() {
        dismiss(animated: BearyMotion.animated(true))
    }

    @objc private func copyTapped() {
        guard !clearing else { return }
        let generation = logGeneration
        DiagFile.linesAsync { [weak self] lines in
            guard let self, self.logGeneration == generation,
                  self.viewIfLoaded?.window != nil else { return }
            // 第十轮审计文案 g：无日志时按钮已隐藏，此处仅防异步竞态——
            // 不写剪贴板（不清空用户原有剪贴内容），也不改按钮标题。
            guard !lines.isEmpty else {
                return
            }
            BearyClipboard.copyLocalOnly(lines.joined(separator: "\n"))
            BearyCopyFlash.flashCopied(on: self.copyButton, originalTitle: NSLocalizedString("common.copy_all", comment: ""), announce: NSLocalizedString("settings.diagnostics_log_copied", comment: ""))
        }
    }

    private func beginClear(ifCurrent generation: UInt64) {
        guard !clearing, generation == logGeneration,
              viewIfLoaded?.window != nil, !isBeingDismissed else { return }
        clearing = true
        logGeneration &+= 1
        let ticket = logGeneration
        clearButton.isEnabled = false
        copyButton.isEnabled = false
        DiagFile.clearAsync { [weak self] result in
            guard let self, self.logGeneration == ticket else { return }
            self.clearing = false
            self.clearButton.isEnabled = true
            self.copyButton.isEnabled = true
            switch result {
            case .success:
                self.textView.text = nil
                self.copyButton.isHidden = true
            case .failure:
                if self.viewIfLoaded?.window != nil, !self.isBeingDismissed {
                    BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
                }
            }
            if self.viewIfLoaded?.window != nil, !self.isBeingDismissed {
                self.reloadLog()
            }
        }
    }

    @objc private func clearTapped() {
        guard !clearing else { return }
        let generation = logGeneration
        // 第四轮审计 12：居中 Alert 改底部弹窗（文案与清空流程不变）。
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.diagnostics.clear_confirm_title", comment: ""), message: NSLocalizedString("settings.diagnostics.clear_confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("snapshot.clear", comment: ""), style: .destructive, handler: { [weak self] in
                self?.beginClear(ifCurrent: generation)
            }),
        ])
    }
}
