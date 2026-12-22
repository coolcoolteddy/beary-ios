import UIKit

// 延迟批注卡（那年今日下方）：到期提示一行，点按进旧篇详情长按选字
// 加段下批注（原篇／原快照不改，批注换色分层）；无到期篇显空态一句。
// 关掉只关当前档（7／30 分开记），不推送。减动效走 BearyMotion 统一口径。

extension BearyProfileViewController {

    func buildDelayedAnnotationRow() {
        let iconView = UIImageView(
            image: BearyIconImages.image(named: "icon_edit", pointSize: 20))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = BearyColors.deepOrangeText
        iconView.isAccessibilityElement = false
        let textStack = UIStackView(arrangedSubviews: [
            delayedMetaLabel, delayedBodyLabel,
        ])
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.translatesAutoresizingMaskIntoConstraints = false
        let row = UIStackView(arrangedSubviews: [
            iconView, textStack, delayedDismissButton,
        ])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.md
        row.translatesAutoresizingMaskIntoConstraints = false
        delayedCard.contentStack.addArrangedSubview(row)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            delayedDismissButton.widthAnchor.constraint(equalToConstant: 44),
            delayedDismissButton.heightAnchor.constraint(equalToConstant: 44),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        let tap = UITapGestureRecognizer(
            target: self, action: #selector(delayedAnnotationTapped))
        textStack.addGestureRecognizer(tap)
        textStack.isUserInteractionEnabled = true
        textStack.isAccessibilityElement = true
        textStack.accessibilityTraits = .button
        delayedTextStack = textStack
        delayedDismissButton.setImage(
            BearyIconImages.image(named: "icon_close", pointSize: 16),
            for: .normal)
        delayedDismissButton.tintColor = BearyColors.gray
        delayedDismissButton.accessibilityLabel = NSLocalizedString(
            "profile.delayed_annotation.dismiss", comment: "")
        delayedDismissButton.addTarget(
            self, action: #selector(delayedAnnotationDismissTapped),
            for: .touchUpInside)
        delayedDismissButton.bearyAddPressFeedback()
    }

    func renderDelayedAnnotation(visible: [Entry]) {
        guard isOwnProfile, BearyDelayedAnnotation.isEnabled,
              !visible.isEmpty else {
            delayedCandidateEntry = nil
            BearyMotion.setHidden(true, on: delayedCard)
            return
        }
        var annotated: [String: [Int64]] = [:]
        let set = BearyProfileAssetsStore.set(
            accountId: BearyCommentLocal.accountId)
        for record in set.comments where !record.deleted && record.anchor != nil {
            annotated[record.entryId, default: []].append(record.createdAt)
        }
        let candidate = BearyDelayedAnnotation.candidate(
            entries: visible, now: Date(),
            annotatedAtMsByEntryId: annotated,
            dismissed: BearyDelayedAnnotation.dismissedKeys(
                accountId: BearyCommentLocal.accountId))
        BearyMotion.setHidden(false, on: delayedCard)
        guard let candidate,
              let entry = visible.first(where: { $0.id == candidate.entryId })
        else {
            delayedCandidateEntry = nil
            delayedCandidateMilestone = nil
            delayedMetaLabel.text = nil
            delayedMetaLabel.isHidden = true
            delayedBodyLabel.text = NSLocalizedString(
                "profile.delayed_annotation.empty", comment: "")
            delayedBodyLabel.textColor = BearyColors.gray
            delayedDismissButton.isHidden = true
            delayedTextStack?.accessibilityTraits = .staticText
            delayedTextStack?.accessibilityLabel = delayedBodyLabel.text
            return
        }
        delayedCandidateEntry = entry
        delayedCandidateMilestone = candidate.milestoneDays
        delayedMetaLabel.isHidden = false
        delayedMetaLabel.text = String(
            format: NSLocalizedString(
                "profile.delayed_annotation.meta_format", comment: ""),
            candidate.ageDays)
        delayedMetaLabel.textColor = BearyColors.deepOrangeText
        let title = (entry.title ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = (entry.content ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        delayedBodyLabel.text = String((title.isEmpty ? excerpt : title).prefix(80))
        delayedBodyLabel.textColor = BearyColors.ink
        delayedDismissButton.isHidden = false
        delayedTextStack?.accessibilityTraits = .button
        delayedTextStack?.accessibilityLabel = String(
            format: NSLocalizedString(
                "profile.delayed_annotation.accessibility_format", comment: ""),
            candidate.ageDays, delayedBodyLabel.text ?? "")
        delayedTextStack?.accessibilityHint = NSLocalizedString(
            "profile.delayed_annotation.accessibility_hint", comment: "")
    }

    @objc func delayedAnnotationTapped() {
        guard let entry = delayedCandidateEntry else { return }
        onOpenEntry?(entry)
    }

    @objc func delayedAnnotationDismissTapped() {
        guard let entry = delayedCandidateEntry,
              let entryId = entry.id,
              let milestone = delayedCandidateMilestone else { return }
        BearyDelayedAnnotation.dismiss(
            entryId: entryId, milestoneDays: milestone,
            accountId: BearyCommentLocal.accountId)
        renderDelayedAnnotation(visible: modulesCorpus)
        refreshModulesLayoutPreservingInputFocus()
    }
}
