import UIKit

// O-2 拆分：UITextViewDelegate：评论输入框（自 BearyDetailViewController.swift 纯搬移，零行为变化）
// 批注改版：正文选字菜单在此加「批注／删除批注」。

// MARK: - UITextViewDelegate（详情页评论输入框＋正文选字）

extension BearyDetailViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        guard textView === commentInputTextView else { return }
        commentInputVersions.text = UUID()
        persistCommentDraft()
        updateCommentSendButton()
        updateCommentInputHeight()
        // 文字长过 5 行封顶后框内滚动：光标行始终露在框内
        // （裁剪已开，超出部分不画出胶囊，见 buildCommentReplyBar）。
        if textView.contentSize.height > textView.bounds.height {
            DispatchQueue.main.async { [weak textView] in
                guard let textView = textView else { return }
                textView.scrollRangeToVisible(textView.selectedRange)
            }
        }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard textView === commentInputTextView else { return true }
        let current = textView.text ?? ""
        guard let swiftRange = Range(range, in: current) else { return true }
        return current.replacingCharacters(in: swiftRange, with: text).count <= 5000
    }

    /// 正文长按选字：系统菜单（复制／粘贴等）旁加「批注」；
    /// 选中段下批注行时改为「删除批注」。仅作者本人（批注只给自己写）。
    func textView(
        _ textView: UITextView, editMenuForTextIn range: NSRange,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard textView === bodyLabel, isAuthor, range.length > 0 else {
            return UIMenu(children: suggestedActions)
        }
        if let item = annotationLayoutItems.first(where: {
            NSIntersectionRange($0.annotationRange, range).length > 0
        }) {
            let delete = UIAction(
                title: NSLocalizedString("detail.annotation.delete", comment: ""),
                attributes: .destructive
            ) { [weak self] _ in
                self?.confirmDeleteAnnotation(uuid: item.uuid)
            }
            return UIMenu(children: suggestedActions + [delete])
        }
        // 与已插入批注行相交、或选的全是空白／附件时不给批注。
        guard !annotationInsertedRanges.contains(where: {
            NSIntersectionRange($0, range).length > 0
        }) else { return UIMenu(children: suggestedActions) }
        let selected = (textView.text as NSString).substring(with: range)
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmed
        guard !selected.isEmpty else { return UIMenu(children: suggestedActions) }
        let annotate = UIAction(
            title: NSLocalizedString("detail.annotation.action", comment: "")
        ) { [weak self] _ in
            self?.beginAnnotation(finalRange: range)
        }
        return UIMenu(children: suggestedActions + [annotate])
    }
}
