import UIKit

// O-2 拆分：UITextViewDelegate：评论输入框（自 BearyDetailViewController.swift 纯搬移，零行为变化）

// MARK: - UITextViewDelegate（详情页评论输入框）

extension BearyDetailViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        guard textView === commentInputTextView else { return }
        persistCommentDraft()
        updateCommentSendButton()
        updateCommentInputHeight()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard textView === commentInputTextView else { return true }
        let current = textView.text ?? ""
        guard let swiftRange = Range(range, in: current) else { return true }
        return current.replacingCharacters(in: swiftRange, with: text).count <= 5000
    }
}
