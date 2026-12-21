import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// O-2 拆分：编辑器标题（自 BearyComposerViewController.swift 纯搬移，零行为变化）

extension BearyComposerViewController {

    // MARK: - 109 标题重写（从零新写，不复用 #244 前的旧标题实现）
    /// 编辑器标题当前值（去首尾空白；空串 = 无标题，供各发送点按需取用）。
    var headlineText: String {
        BearyText.inlinePlainText(from: headlineField.attributedText).trimmed
    }
    var headlineFont: UIFont {
        BearyDynamicType.cardTitleFont()
    }
    /// 任务2：空标题视觉分量轻一点——占位文案与已填标题同字号、
    /// 但只走常规字重（已填标题 18 bold）；字号档变化时同款跟随。
    var headlinePlaceholderFont: UIFont {
        BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 18, weight: .regular)) // beary-lint: allow
    }
    /// 正文动态字号（标题 headlineFont 同款口径）：正文、占位、输入属性、
    /// 回填属性统一走这里，不再各写固定 16pt。
    var bodyFont: UIFont {
        BearyDynamicType.diaryBodyFont()
    }
    /// 正文当前生效字号：仅表情（≤3 个、无其他文字、无无记号附件）时 2 倍，否则 bodyFont。
    var effectiveBodyFont: UIFont {
        bodyEmojiOnlyEnlarged ? bodyFont.withSize(bodyFont.pointSize * Self.emojiOnlyFontScale) : bodyFont
    }
    var headlineIsDark: Bool { traitCollection.userInterfaceStyle == .dark }
    /// 新建/草稿用：无标题按 nil（省略不传，服务端即 NULL）。
    var headlineForCreate: String? {
        headlineText.nilIfEmpty
    }
    /// 上次用的本：新建默认进上次用的本（Li 2026-12-08 定）；键按账号分，
    /// 本被删后恢复时校验不到即回未分类；编辑模式初值取原篇当前归属。
    func lastUsedBookIdKey(accountId: Int) -> String {
        return "beary.lastUsedBookId.\(accountId)"
    }

    func restoreLastUsedBook() {
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        // 编辑模式：初值是原篇当前归属（菜单打勾对得上），不读上次用的本。
        if isEditMode {
            if let entryId = editingEntry?.id, !entryId.isEmpty {
                selectedBookId = BearyDiaryBookStore.bookId(forEntryId: entryId, accountId: accountId)
            }
            return
        }
        guard let stored = UserDefaults.standard.string(forKey: lastUsedBookIdKey(accountId: accountId)),
              BearyDiaryBookStore.loadBooks(accountId: accountId).contains(where: { $0.id == stored }) else { return }
        selectedBookId = stored
    }

    /// 选本即记一笔：选未分类清掉（下次默认回未分类），新建本建好即记。
    func noteLastUsedBook(_ bookId: String?) {
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        let key = lastUsedBookIdKey(accountId: accountId)
        if let bookId = bookId {
            UserDefaults.standard.set(bookId, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
