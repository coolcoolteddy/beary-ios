import UIKit

// ===== 记账横幅（2026-12-17 Li 定：模板+公式一起做）=====
// 正文含记账区间且有合规收支行时，键盘上方浮条实时显示
// 支出/收入/结余（防抖 250ms，只显示不写回）；点横幅把汇总行
// 写入文末，已有汇总行则原地更新，不重复追加。与删图撤销条、
// # 标签浮条同住 transientBarStack，左右跟工具栏同宽（iPad 600 列跟随）。

extension BearyComposerViewController {

    func buildAccountingBar() {
        accountingBar.backgroundColor = BearyColors.surface2
        accountingBar.layer.cornerRadius = BearyCorners.single
        accountingBar.layer.masksToBounds = true
        accountingBar.translatesAutoresizingMaskIntoConstraints = false
        accountingSummaryLabel.font = BearyDynamicType.secondaryFont()
        accountingSummaryLabel.adjustsFontForContentSizeCategory = true
        accountingSummaryLabel.textColor = BearyColors.ink
        accountingSummaryLabel.numberOfLines = 0
        accountingSummaryLabel.translatesAutoresizingMaskIntoConstraints = false
        accountingWriteLabel.text = NSLocalizedString("composer.accounting.write", comment: "")
        accountingWriteLabel.font = BearyDynamicType.buttonSmallFont()
        accountingWriteLabel.adjustsFontForContentSizeCategory = true
        accountingWriteLabel.textColor = BearyColors.ink
        accountingWriteLabel.translatesAutoresizingMaskIntoConstraints = false
        accountingWriteLabel.setContentHuggingPriority(.required, for: .horizontal)
        accountingBar.addSubview(accountingSummaryLabel)
        accountingBar.addSubview(accountingWriteLabel)
        NSLayoutConstraint.activate([
            accountingBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            accountingSummaryLabel.leadingAnchor.constraint(equalTo: accountingBar.leadingAnchor, constant: BearySpace.cardInset),
            accountingSummaryLabel.topAnchor.constraint(equalTo: accountingBar.topAnchor, constant: BearySpace.compactInset),
            accountingSummaryLabel.bottomAnchor.constraint(equalTo: accountingBar.bottomAnchor, constant: -BearySpace.compactInset),
            accountingWriteLabel.trailingAnchor.constraint(equalTo: accountingBar.trailingAnchor, constant: -BearySpace.cardInset),
            accountingWriteLabel.centerYAnchor.constraint(equalTo: accountingBar.centerYAnchor),
            accountingWriteLabel.leadingAnchor.constraint(greaterThanOrEqualTo: accountingSummaryLabel.trailingAnchor, constant: BearySpace.sm),
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(didTapAccountingBar))
        accountingBar.addGestureRecognizer(tap)
        accountingBar.isAccessibilityElement = true
        accountingBar.accessibilityTraits = .button
        accountingBar.accessibilityHint = NSLocalizedString("composer.accounting.write_hint", comment: "")
        accountingBar.onActivate = { [weak self] in
            guard let self = self, self.accountingCurrentSummary != nil else { return false }
            self.didTapAccountingBar()
            return true
        }
        accountingBar.isHidden = true
        transientBarStack.addArrangedSubview(accountingBar)
    }

    /// 正文变化后防抖刷新（textViewDidChange 调；组词中也算，
    /// committedContent 已剔除未落字拼音）。
    func scheduleAccountingRefresh() {
        accountingRefreshTimer?.invalidate()
        accountingRefreshTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
            self?.refreshAccountingBar()
            self?.refreshSmartCalcBar()
        }
    }

    func refreshAccountingBar() {
        guard isViewLoaded else { return }
        let summary = BearyAccountingParser.summarize(committedContent())
        guard let summary = summary, summary.hasEntries else {
            if !accountingBar.isHidden {
                accountingBar.isHidden = true
                refreshTransientBarContainer()
            }
            accountingCurrentSummary = nil
            return
        }
        accountingCurrentSummary = summary
        let text = String(
            format: NSLocalizedString("composer.accounting.summary", comment: ""),
            BearyAccountingParser.formatCents(summary.expenseCents),
            BearyAccountingParser.formatCents(summary.incomeCents),
            BearyAccountingParser.formatCents(summary.balanceCents)
        )
        accountingSummaryLabel.text = text
        accountingBar.accessibilityLabel = text
        if accountingBar.isHidden {
            accountingBar.isHidden = false
            refreshTransientBarContainer()
        }
    }

    /// 点横幅写入汇总行：已有汇总行原地更新（防重复追加），
    /// 没有则追加文末；走 insertText 触发 textViewDidChange
    /// （计数/草稿/发布态同路），光标尽量回原位。
    @objc func didTapAccountingBar() {
        guard let summary = accountingCurrentSummary else { return }
        let line = BearyAccountingParser.summaryLinePrefix + " " + String(
            format: NSLocalizedString("composer.accounting.summary", comment: ""),
            BearyAccountingParser.formatCents(summary.expenseCents),
            BearyAccountingParser.formatCents(summary.incomeCents),
            BearyAccountingParser.formatCents(summary.balanceCents)
        )
        let body = textView.text ?? ""
        let savedSelection = textView.selectedRange
        if let range = existingSummaryLineRange(in: body) {
            textView.selectedRange = range
            textView.insertText(line)
        } else {
            textView.selectedRange = NSRange(location: (body as NSString).length, length: 0)
            textView.insertText(body.isEmpty || body.hasSuffix("\n") ? line : "\n" + line)
        }
        let length = (textView.text as NSString? ?? "").length
        textView.selectedRange = NSRange(location: min(savedSelection.location, length), length: 0)
        BearyHaptics.press()
    }

    private func existingSummaryLineRange(in body: String) -> NSRange? {
        let ns = body as NSString
        var searchStart = 0
        while searchStart < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: searchStart, length: 0))
            let line = ns.substring(with: lineRange)
            if line.hasPrefix(BearyAccountingParser.summaryLinePrefix) {
                var contentRange = lineRange
                if line.hasSuffix("\n") {
                    contentRange.length -= 1
                }
                return contentRange
            }
            searchStart = lineRange.location + lineRange.length
        }
        return nil
    }
}

extension BearyComposerViewController {
    func buildSmartCalcBar() {
        smartCalcBar.backgroundColor = BearyColors.surface2
        smartCalcBar.layer.cornerRadius = BearyCorners.single
        smartCalcBar.layer.masksToBounds = true
        smartCalcBar.translatesAutoresizingMaskIntoConstraints = false
        smartCalcLabel.font = BearyDynamicType.secondaryFont()
        smartCalcLabel.adjustsFontForContentSizeCategory = true
        smartCalcLabel.textColor = BearyColors.ink
        smartCalcLabel.numberOfLines = 0
        smartCalcLabel.translatesAutoresizingMaskIntoConstraints = false
        smartCalcBar.addSubview(smartCalcLabel)
        NSLayoutConstraint.activate([
            smartCalcBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            smartCalcLabel.leadingAnchor.constraint(equalTo: smartCalcBar.leadingAnchor, constant: BearySpace.cardInset),
            smartCalcLabel.trailingAnchor.constraint(equalTo: smartCalcBar.trailingAnchor, constant: -BearySpace.cardInset),
            smartCalcLabel.topAnchor.constraint(equalTo: smartCalcBar.topAnchor, constant: BearySpace.compactInset),
            smartCalcLabel.bottomAnchor.constraint(equalTo: smartCalcBar.bottomAnchor, constant: -BearySpace.compactInset),
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(didTapSmartCalcBar))
        smartCalcBar.addGestureRecognizer(tap)
        smartCalcBar.isAccessibilityElement = true
        smartCalcBar.accessibilityTraits = .button
        smartCalcBar.onActivate = { [weak self] in
            guard let self = self, !self.smartCalcItems.isEmpty else { return false }
            self.didTapSmartCalcBar()
            return true
        }
        smartCalcBar.isHidden = true
        transientBarStack.addArrangedSubview(smartCalcBar)
    }

    func refreshSmartCalcBar() {
        guard isViewLoaded else { return }
        guard BearyEditorPrefs.smartCalc else {
            clearSmartCalcBar()
            return
        }
        smartCalcItems = BearySmartCalc.summarize(committedContent())
        guard !smartCalcItems.isEmpty else {
            clearSmartCalcBar()
            return
        }
        let summary = smartCalcItems.map { $0.summary }.joined(separator: " · ")
        smartCalcLabel.text = smartCalcExpanded
            ? summary + "\n" + smartCalcItems.flatMap { $0.details }.joined(separator: "\n")
            : summary
        smartCalcBar.accessibilityLabel = smartCalcLabel.text
        if smartCalcBar.isHidden {
            smartCalcBar.isHidden = false
            refreshTransientBarContainer()
        }
    }

    private func clearSmartCalcBar() {
        smartCalcItems = []
        smartCalcExpanded = false
        smartCalcLabel.text = nil
        smartCalcBar.accessibilityLabel = nil
        if !smartCalcBar.isHidden {
            smartCalcBar.isHidden = true
            refreshTransientBarContainer()
        }
    }

    @objc func didTapSmartCalcBar() {
        smartCalcExpanded.toggle()
        refreshSmartCalcBar()
        BearyHaptics.press()
    }
}
