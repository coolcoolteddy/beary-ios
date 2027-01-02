import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// O-2 拆分：编辑器正文与表情（自 BearyComposerViewController.swift 纯搬移，零行为变化）

/// 图片条无障碍元素：与槽内删除钮并列暴露（容器本身作元素会把删除钮
/// 吞掉）；激活与点按手势走同一入口（失败重试／进裁剪，见 activateImageItem）。
private final class BearyComposerImageAccessibilityElement: UIAccessibilityElement {
    var onActivate: (() -> Void)?
    var reorderBinding = UUID()
    override func accessibilityActivate() -> Bool {
        guard let onActivate = onActivate else { return false }
        onActivate()
        return true
    }
}

/// 正文空态占位 label：只有省略号可点（2026-12-22 Li 定）——点整句
/// 很容易误填不想用的开头，改成点橙色省略号才填入，点句子其他地方
/// 穿透到正文 textView 只聚焦、直接打字。命中区按省略号字形矩形算，
/// 左右各扩 2pt、单行上下各扩 12pt（单行高扩到约 44pt；横向不硬扩 44，
/// 免得盖住前面的字又变误填，读屏另有整句填入的自定义动作兜底）。
/// 编辑态 isUserInteractionEnabled=false，本判定不生效。
final class BearyComposerPlaceholderLabel: UILabel {
    var promptAction: UIAccessibilityCustomAction?

    func syncPromptAction(in editor: UITextView) {
        guard let promptAction else { return }
        let actions = editor.accessibilityCustomActions ?? []
        let installed = actions.contains { $0 === promptAction }
        guard installed != editor.text.isEmpty else { return }
        if editor.text.isEmpty {
            editor.accessibilityCustomActions = actions + [promptAction]
        } else {
            let others = actions.filter { $0 !== promptAction }
            editor.accessibilityCustomActions = others.isEmpty ? nil : others
        }
    }

    /// VoiceOver 双击激活走同一填入入口（手势识别器不响应无障碍激活）。
    var onActivate: (() -> Bool)?
    /// 省略号在 attributedText 里的 UTF-16 区间（setupBodyPlaceholder
    /// 构建橙色 run 时同批记录，不事后搜字）；空 = 无可点省略号，
    /// 整块穿透。区间或文案/字号/尺寸一变，命中矩形缓存即失效重算。
    var ellipsisRanges: [NSRange] = [] {
        didSet { cachedEllipsisHitRects = nil }
    }
    override var attributedText: NSAttributedString? {
        didSet { cachedEllipsisHitRects = nil }
    }
    override var font: UIFont! {
        didSet { cachedEllipsisHitRects = nil }
    }
    private var cachedEllipsisHitRects: [CGRect]?
    private var cachedBoundsSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != cachedBoundsSize { cachedEllipsisHitRects = nil }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !ellipsisRanges.isEmpty else { return false }
        return ellipsisHitRects().contains { $0.contains(point) }
    }

    /// 省略号命中矩形（label 坐标系）：与绘制同源——同一份
    /// attributedText、同一 textRect 原点与宽，逐 glyph 取矩形、
    /// 同行相邻合并后再扩边；双省略号被折行切开时是两个小矩形，
    /// 不求并集免得横跨整行又变整句可点。结果缓存，point(inside:)
    /// 高频调用只查表；布局未稳（宽 0）时不缓存、返回空。
    private func ellipsisHitRects() -> [CGRect] {
        if let cached = cachedEllipsisHitRects, cachedBoundsSize == bounds.size {
            return cached
        }
        guard bounds.width > 0, let attributed = attributedText, attributed.length > 0 else {
            return []
        }
        let textRect = textRect(forBounds: bounds, limitedToNumberOfLines: numberOfLines)
        guard textRect.width > 0 else { return [] }
        let storage = NSTextStorage(attributedString: attributed)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: textRect.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = numberOfLines
        container.lineBreakMode = lineBreakMode
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(for: container)
        var glyphRects: [CGRect] = []
        for range in ellipsisRanges {
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            for glyphIndex in glyphRange.location..<(glyphRange.location + glyphRange.length) {
                var rect = layoutManager.boundingRect(
                    forGlyphRange: NSRange(location: glyphIndex, length: 1), in: container)
                rect.origin.x += textRect.origin.x
                rect.origin.y += textRect.origin.y
                glyphRects.append(rect)
            }
        }
        // 同行（y 接近）且横向相邻的字形矩形先合并，扩边只扩外圈。
        var merged: [CGRect] = []
        for rect in glyphRects.sorted(by: { ($0.minY, $0.minX) < ($1.minY, $1.minX) }) {
            if let last = merged.last,
               abs(last.minY - rect.minY) < 1,
               rect.minX - last.maxX < 2 {
                merged[merged.count - 1] = last.union(rect)
            } else {
                merged.append(rect)
            }
        }
        // 多行时上下不扩：字形矩形已是整行高，再扩会盖住相邻行同列
        // 的字、点那行也误填；单行才扩 12pt 凑约 44pt 高。
        var lineCount = 0
        layoutManager.enumerateLineFragments(
            forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) { _, _, _, _, _ in
            lineCount += 1
        }
        let verticalExpansion: CGFloat = lineCount > 1 ? 0 : 12
        let hitRects = merged.map { $0.insetBy(dx: -2, dy: -verticalExpansion) }
        cachedEllipsisHitRects = hitRects
        cachedBoundsSize = bounds.size
        return hitRects
    }

    override func accessibilityActivate() -> Bool {
        onActivate?() ?? false
    }
}

extension BearyComposerViewController: NSTextStorageDelegate {
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard textStorage === textView.textStorage, editedMask.contains(.editedCharacters) else { return }
        // 组词、粘贴、占位填入与程序化回填均记作输入；未挂天气不再开始，已挂天气按原时钟结束。
        // 换稿时系统也会清空旧正文，不能把这次清空记作新稿输入。
        if textStorage.length > 0 { stopWeatherForInput() }
        indentationEdits.recordCharacters(in: editedRange)
        textView.fusion.edited(range: editedRange, delta: delta)
    }
}

extension BearyComposerViewController {

    // MARK: - 正文与字数



    /// 回车落点：标题回车跳正文、不插换行；正文里标签浮条开着时
    /// 回车选第一条（不插换行）；其余正文回车照常换行。
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        if textView === self.textView {
            let fusion = self.textView.fusion
            fusion.cancel()
            if text.isEmpty, textView.selectedRange.length == 0,
               range.length > 0, NSMaxRange(range) == textView.selectedRange.location,
               let group = fusion.deletion(at: NSMaxRange(range)), range.location > group.location,
               textView.undoManager?.isUndoing != true, textView.undoManager?.isRedoing != true {
                textView.selectedRange = group
                textView.deleteBackward()
                return false
            }
        }
        if text == "\n" {
            if textView === headlineField {
                self.textView.becomeFirstResponder()
                return false
            }
            if textView === self.textView, handleMentionReturnKey() || handleTagHashReturnKey() {
                return false
            }
        }
        return true
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        if textView === self.textView, !writingToolsSessionActive {
            self.textView.fusion.selectionChanged()
            if tagCreationRow != nil, textView.markedTextRange != nil || currentTagHashQuery()?.range != tagHashQueryRange {
                hideTagHashBar()
            }
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        if DiaryStamp.enabled, textView === self.textView, textView.markedTextRange == nil { stampBoard.schedule() }
        stopWeatherForInput()
        if textView === self.textView {
            self.textView.fusion.changed(font: effectiveBodyFont, composing: writingToolsSessionActive)
        }
        if deferredRealtimeStart == realtimePresentation { startRealtimeEditorIfEligible() }
        // 审计二轮 08：组词落字后补执行被跳过的主题换色（两处 marked 都空才补；
        // refresh 内已清标记，程序化重建不触发本回调，不会重入）。
        if inlineMoodRefreshPending, textView.markedTextRange == nil, headlineField.markedTextRange == nil,
           !writingToolsSessionActive {
            refreshInlineMoodImages()
        }
        if textView === headlineField {
            headlineDidChange()
            if pendingRealtime != nil { flushRealtimeOperations() }
            return
        }
        // GIF 覆盖层先刷新：打字移位／删记号时附件位置与覆盖视图同步，
        // 放 S10 高度早退前面（高度不变早退的那一拍也要跟位置）。
        refreshEditorGIFOverlays()
        // 首行缩进例外段逐段校正（组词中不动，防光标跳）。
        if BearyEditorPrefs.firstLineIndent {
            if textView.markedTextRange != nil {
                // The composition can replace several ranges before it
                // commits. Preserve it untouched and correct once at commit.
                indentationEdits.requireFullPass()
            } else {
                let font = effectiveBodyFont
                let range = indentationEdits.consume(fontSize: font.pointSize)
                BearyEditorPrefs.applyFirstLineIndent(textView.textStorage, font: font, editedRange: range)
            }
        } else {
            indentationEdits.reset()
        }
        // 审计第 26 项：正文变化递增编辑版本（标题分支已由 headlineDidChange 递增）。
        editorEditVersion += 1
        // Capture the current edit revision in the suggestion action.
        handleTagHashTextChange()
        scheduleAccountingRefresh()
        // 实时编辑：组词中不上送半成品，提交后整词过去。正文与光标都
        // 走记号口径——textView.text 里内嵌心情/GIF 只是 U+FFFC 占位，
        // 传过去记号即丢、远端回填还会把占位落进草稿。
        if !applyingRemoteText, textView.markedTextRange == nil {
            if let session = realtimeSession, acceptsRealtime(session) {
                let tokenText = committedContent()
                session.localTextChanged(
                    tokenText,
                    cursorUTF16: BearyInlineToken.tokenUTF16Offset(
                        forEditorUTF16Offset: textView.selectedRange.location,
                        in: tokenText, collapses: tokenCollapsesToAttachment))
            }
            if pendingRealtime != nil, !writingToolsSessionActive {
                flushDeferredProgrammaticBodyEdits()
            }
        }
        updateCountLabel()
        // Only share this callback's committed projection. Publishing may change
        // editability and scheduling can retire a cleared document.
        let revision = editorEditVersion
        func canShareBody() -> Bool {
            textView === self.textView && textView.isEditable && !hasMarkedText
                && !writingToolsSessionActive && !editDocumentRetiredByClear
                && !isPublishing && !isClosing && !isDraftExitSaving && !editOriginFrozen
        }
        let body = canShareBody() ? committedContent() : nil
        updatePublishState(committedBody: body)
        scheduleDraftSave()
        let unchanged = editorEditVersion == revision && canShareBody()
        // 正文仅表情放大：≤3 个纯表情时 2 倍字，4 个以上或有文字时恢复正常
        //（组词中不切，落字后下一轮 textViewDidChange 补上）。
        updateBodyEmojiOnlyFont(committedBody: unchanged ? body : nil)
        // S10：contentSize 高度不变时跳过高度重算（同行内敲字不触发布局）；
        // 折行、增删、旋转都会改变 contentSize 高度，变化时正常重算并更新缓存。
        // 高度计算公式与下限不动（见 updateTextViewHeight）。
        let contentHeight = textView.contentSize.height
        guard contentHeight != lastTextViewContentHeight else { return }
        lastTextViewContentHeight = contentHeight
        // 高度先定，fitting 再按新高算 sheet 高。
        updateTextViewHeight()
        updatePreferredContentSize()
    }

    /// 正文滚动：GIF 覆盖层只刷可见性（在屏播／出屏停首帧）；附件矩形是
    /// 内容坐标、覆盖视图随内容一起滚，滚动不用重算位置。外层 scrollView
    /// 也会进本回调，只认正文 textView（`===` 守卫）。
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === self.scrollView { checkWeatherViewport() }
        guard scrollView === textView else { return }
        bodyGIFOverlay.updateVisibility()
        bodyMoodOverlay.updateVisibility()
    }

    /// 记号是否真会转成附件（与 BearyText.inlineAttributedText 同口径）：
    /// 心情 key 在白名单内、GIF rand 能在已插 key 里找回完整 key 才转，
    /// 其余记号渲染留原文。光标在记号/编辑器两种形态间换算时用。
    func tokenCollapsesToAttachment(_ token: String) -> Bool {
        if token.hasPrefix("[mood:") {
            return BearyText.bearMoodKeys.contains(String(token.dropFirst(6).dropLast()))
        }
        if token.hasPrefix("[gif:") {
            return BearyGIF.fullKey(for: String(token.dropFirst(5).dropLast()), in: inlineGifKeys) != nil
        }
        return false
    }

    /// Writing Tools 会话进行中（正文/标题任一）。程序化整篇改文
    /// （远端回填、删标签重建、深浅/字号/行高重建）与组词 markedText
    /// 同层互斥：会话中只记待办、会话结束统一补做，不中途整篇替换。
    var writingToolsSessionActive: Bool {
        if #available(iOS 18.0, *) {
            return textView.isWritingToolsActive || headlineField.isWritingToolsActive
        }
        return false
    }

    /// 正文模型是记号纯文本，粗体/列表等富文本结果保存即丢：声明只收
    /// 纯文本结果，面板改写/校对的产物与落盘口径一致，不静默降级。
    func configureWritingToolsResultOptions() {
        if #available(iOS 18.0, *) {
            textView.allowedWritingToolsResultOptions = [.plainText]
            headlineField.allowedWritingToolsResultOptions = [.plainText]
        }
    }

    @available(iOS 18.0, *)
    func textViewWritingToolsWillBegin(_ textView: UITextView) {
        stopWeatherIntro()
        self.textView.fusion.cancel()
    }

    /// Writing Tools 会话结束：补做会话期间延后的程序化改文。
    /// 派到下一拍再跑，等 isWritingToolsActive 落定为 false。
    @available(iOS 18.0, *)
    func textViewWritingToolsDidEnd(_ textView: UITextView) {
        let pending = pendingRealtime
        let presentation = realtimePresentation
        let document = draftDocumentIdentity.generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.draftDocumentIdentity.matches(document) else { return }
            if self.deferredRealtimeStart == presentation { self.startRealtimeEditorIfEligible() }
            self.flushDeferredProgrammaticBodyEdits(includeRealtime: self.realtimePresentation == presentation
                && self.pendingRealtime == pending)
            if !self.writingToolsSessionActive {
                self.textView.fusion.restore(font: self.effectiveBodyFont)
            }
        }
    }

    /// 补做延后的程序化整篇改文（远端回填、删标签、深浅/字号/行高
    /// 重建）。组词或 Writing Tools 仍在进行时不动，待下次触发。
    func flushDeferredProgrammaticBodyEdits(includeRealtime: Bool = true) {
        guard textView.markedTextRange == nil, headlineField.markedTextRange == nil,
              !writingToolsSessionActive else { return }
        if includeRealtime { flushRealtimeOperations() }
        if !pendingRemovedHashTags.isEmpty {
            let removed = pendingRemovedHashTags
            pendingRemovedHashTags = []
            removeHashTokens(forTags: removed)
        }
        if inlineMoodRefreshPending {
            refreshInlineMoodImages()
        }
        if bodyFontRefreshPending {
            applyEffectiveBodyFont()
        }
        if bodyLineHeightRefreshPending {
            applyBodyLineHeight()
        }
    }

    /// The queue holds operations, never a full-text fallback. Do not
    /// consume them while either input has an active composition.
    func flushRealtimeOperations() {
        guard let pending = pendingRealtime,
              textView.markedTextRange == nil, headlineField.markedTextRange == nil,
              !writingToolsSessionActive else { return }
        pendingRealtime = nil
        guard let session = realtimeSession, session.subscription == pending.subscription,
              acceptsRealtime(session), session.accepts(pending.revision) else { return }
        let local = committedContent()
        let tokenCursor = BearyInlineToken.tokenUTF16Offset(
            forEditorUTF16Offset: textView.selectedRange.location,
            in: local, collapses: tokenCollapsesToAttachment)
        let edit = editorEditVersion
        session.consumeRemoteOperations(pending.revision, local: local, cursorUTF16: tokenCursor) {
            [weak self, weak session] text in
            guard let self, let session, self.acceptsRealtime(session),
                  session.accepts(pending.revision) else { return .notApplied }
            guard self.textView.markedTextRange == nil, self.headlineField.markedTextRange == nil,
                  !self.writingToolsSessionActive, self.editorEditVersion == edit,
                  self.committedContent().utf8.elementsEqual(local.utf8) else { return .notApplied }
            // A duplicate or invisible tombstone still needs a graph ack.
            if text.utf8.elementsEqual(local.utf8) { return .acceptedExact }
            let cursor = BearyInlineToken.tokenUTF16Offset(
                forEditorUTF16Offset: self.textView.selectedRange.location,
                in: local, collapses: self.tokenCollapsesToAttachment)
            guard self.acceptsRealtime(session),
                  pending.permitsReplacement(active: session.delivery, local: local,
                                             current: self.committedContent(), merged: text),
                  session.accepts(pending.revision) else { return .notApplied }
            self.applyingRemoteText = true
            self.setBodyAttributedText(text)
            self.textView.selectedRange = NSRange(
                location: BearyInlineToken.editorUTF16Offset(
                    forTokenUTF16Offset: cursor, in: text,
                    collapses: self.tokenCollapsesToAttachment),
                length: 0)
            self.applyingRemoteText = false
            guard self.acceptsRealtime(session) else { return .unknown }
            self.editorEditVersion += 1
            self.scheduleDraftSave()
            return self.committedContent().utf8.elementsEqual(text.utf8) ? .acceptedExact : .unknown
        }
    }

    /// 已落字正文：全文去掉拼音组合串（marked range）后的部分。只作快照读取，
    /// 不改 textView、不调 unmarkText，组词中的输入法状态不受影响；
    /// 拼音未落字时这段就是空/只有已落字，发布与存草稿不会带出未落字拼音。
    func committedContent() -> String {
        let attributed = textView.attributedText ?? NSAttributedString()
        guard let marked = textView.markedTextRange else {
            return BearyText.inlinePlainText(from: attributed)
        }
        let startOffset = textView.offset(from: textView.beginningOfDocument, to: marked.start)
        let endOffset = textView.offset(from: textView.beginningOfDocument, to: marked.end)
        guard startOffset >= 0, endOffset <= attributed.length, startOffset <= endOffset else {
            return BearyText.inlinePlainText(from: attributed)
        }
        let mutable = NSMutableAttributedString(attributedString: attributed)
        mutable.deleteCharacters(in: NSRange(location: startOffset, length: endOffset - startOffset))
        return BearyText.inlinePlainText(from: mutable)
    }

    /// 正文有无“无记号附件”（粘贴进来的图片）：[mood:]/[gif:] 记号转成的
    /// 附件不算在内——它们是表情；放大门只防粘贴图误触发（#2148 后记号
    /// 算表情，门须同口径，否则记号正文永远进不了放大态）。
    /// 注意 inlinePlainText 会把无记号的粘贴图直接丢掉，故不能只凭纯文本判断。
    private static func bodyHasNonTokenAttachment(_ attributed: NSAttributedString?) -> Bool {
        guard let attributed = attributed, attributed.length > 0 else { return false }
        var found = false
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length), options: []) { attrs, _, stop in
            if attrs[.attachment] != nil
                && attrs[BearyText.inlineMoodKeyAttribute] == nil
                && attrs[BearyText.inlineGifKeyAttribute] == nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// 按当前正文重算“仅表情放大”态并落字体：态变了才动（不打断输入）；
    /// 已是放大态时新插的记号附件按需重建尺寸；组词中不切，落字后下一轮
    /// textViewDidChange 补上。
    func updateBodyEmojiOnlyFont(committedBody: String? = nil) {
        guard textView.markedTextRange == nil else { return }
        let only = BearyText.isEmojiOnlyBodyText(committedBody ?? committedContent()) && !Self.bodyHasNonTokenAttachment(textView.attributedText)
        if only != bodyEmojiOnlyEnlarged {
            bodyEmojiOnlyEnlarged = only
            applyEffectiveBodyFont()
        } else if only {
            // 已是放大态：新插的记号附件按基础字号建，须按生效字号重建尺寸。
            rebuildTokenAttachmentSizesIfNeeded()
        }
    }

    /// 已是放大态时：新插的记号附件按基础字号建，须按生效字号重建尺寸；
    /// 附件自带的 .font 与生效字号一致时不动，免得每次敲字都重建附件。
    func rebuildTokenAttachmentSizesIfNeeded() {
        let font = effectiveBodyFont
        let current = textView.attributedText ?? NSAttributedString()
        guard current.length > 0 else { return }
        var stale = false
        current.enumerateAttributes(in: NSRange(location: 0, length: current.length), options: []) { attrs, _, stop in
            if attrs[.attachment] != nil,
               (attrs[BearyText.inlineMoodKeyAttribute] != nil || attrs[BearyText.inlineGifKeyAttribute] != nil),
               let runFont = attrs[.font] as? UIFont, runFont.pointSize != font.pointSize {
                stale = true
                stop.pointee = true
            }
        }
        guard stale else { return }
        applyEffectiveBodyFont()
    }

    /// 把当前生效字号落到正文：全文文字格换字体、记号附件按生效字号重建
    /// 尺寸（放大态 60pt／回落 30pt）、无记号附件原样保留；typingAttributes
    /// 同步；字符偏移不变，光标与选区原地保留（程序化重建不触发
    /// textViewDidChange，不重入）。
    func applyEffectiveBodyFont() {
        guard !writingToolsSessionActive else {
            bodyFontRefreshPending = true
            return
        }
        bodyFontRefreshPending = false
        let font = effectiveBodyFont
        let current = textView.attributedText ?? NSAttributedString()
        let savedRange = textView.selectedRange
        if current.length > 0 {
            let styled = NSMutableAttributedString()
            let fullString = current.string as NSString
            let dark = traitCollection.userInterfaceStyle == .dark
            current.enumerateAttributes(in: NSRange(location: 0, length: current.length), options: []) { attrs, range, _ in
                if attrs[.attachment] != nil {
                    // 记号附件按生效字号重建（心情／GIF 同款）；重建失败
                    // （未知 key）或无记号附件（粘贴图）原样保留。
                    if let key = attrs[BearyText.inlineMoodKeyAttribute] as? String,
                       let rebuilt = BearyText.inlineAttachment(for: key, font: font, dark: dark) {
                        styled.append(rebuilt)
                    } else if let rand = attrs[BearyText.inlineGifKeyAttribute] as? String,
                              let rebuilt = BearyText.inlineGIFAttachment(randKey: rand, font: font, firstFrame: gifFirstFrames[rand]) {
                        styled.append(rebuilt)
                    } else {
                        styled.append(current.attributedSubstring(from: range))
                    }
                } else {
                    var newAttrs = attrs
                    newAttrs[.font] = font
                    styled.append(NSAttributedString(string: fullString.substring(with: range), attributes: newAttrs))
                }
            }
            installFormattedBody(styled, font: font)
            textView.selectedRange = clampedSelection(savedRange, in: styled.length)
        }
        textView.font = font
        textView.typingAttributes = [.font: font, .foregroundColor: BearyColors.ink, .paragraphStyle: bodyParagraphStyle()]
        textView.layoutIfNeeded()
        // 仅表情放大态换字号后附件重建过，GIF 覆盖层位置要重算。
        refreshEditorGIFOverlays()
    }

    /// Every detached body rebuild must establish the same full indentation
    /// baseline before publication; NSTextStorage need not deliver a character
    /// edit when paragraph styles alone have changed.
    func installFormattedBody(_ styled: NSMutableAttributedString, font: UIFont) {
        BearyEditorPrefs.applyFirstLineIndent(styled, font: font)
        if let layout = textView.layoutManager as? BearyFusionLayout, !layout.runs.isEmpty,
           styled.string.utf16.elementsEqual(textView.textStorage.string.utf16) {
            // Attribute-only changes (notably emoji-only zoom) must not reset native undo.
            let storage = textView.textStorage
            storage.beginEditing()
            styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attrs, range, _ in
                storage.setAttributes(attrs, range: range)
            }
            storage.endEditing()
            textView.fusion.restyle(font: font)
        } else {
            textView.attributedText = styled
            textView.fusion.restore(font: font)
        }
        indentationEdits.didFormatFull(fontSize: font.pointSize, enabled: BearyEditorPrefs.firstLineIndent)
    }

    /// Non-keyboard programmatic changes can bypass UITextViewDelegate.
    /// Correct the actual storage without changing text or the selected range.
    func refreshFullBodyIndentation() {
        guard textView.markedTextRange == nil else {
            indentationEdits.requireFullPass()
            return
        }
        let font = effectiveBodyFont
        BearyEditorPrefs.applyFirstLineIndent(textView.textStorage, font: font)
        indentationEdits.didFormatFull(fontSize: font.pointSize, enabled: BearyEditorPrefs.firstLineIndent)
    }

    /// 正文回填统一入口：记号转回熊脸附件（与标题 setHeadlineText 同款中间层），
    /// typingAttributes 复位为正文字体 + 统一行高（字号×1.41），免得附件后打字跟错样式。
    func bodyParagraphStyle() -> NSMutableParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
        paragraph.lineBreakMode = .byCharWrapping
        // 首行缩进显示样式（2026-12-22）：typing 段先带 2em，
        // 例外段由 applyFirstLineIndent 逐段清掉。
        if BearyEditorPrefs.firstLineIndent {
            paragraph.firstLineHeadIndent = effectiveBodyFont.pointSize * 2
        }
        return paragraph
    }

    func setBodyAttributedText(_ plain: String?) {
        // 回填也按仅表情口径取字号：纯表情草稿恢复后仍放大；仅含 ≤3 个表情（含 [mood:]/[gif:] 记号）的正文同样放大。
        let text = plain ?? ""
        bodyEmojiOnlyEnlarged = BearyText.isEmojiOnlyBodyText(text)
        let font = effectiveBodyFont
        let styled = NSMutableAttributedString(attributedString: BearyText.inlineAttributedText(from: text, font: font, color: BearyColors.ink, paragraphStyle: bodyParagraphStyle(), dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: inlineGifKeys, gifFirstFrames: gifFirstFrames))
        installFormattedBody(styled, font: font)
        textView.typingAttributes = [.font: font, .foregroundColor: BearyColors.ink, .paragraphStyle: bodyParagraphStyle()]
        updateCountLabel()
        scheduleAccountingRefresh()
        // 回填后正文 GIF 覆盖层同步（附件重建过，位置要重算）。
        refreshEditorGIFOverlays()
    }

    /// 深浅切换时重建内联熊脸的深浅变体：先转记号再转回图，光标按可见格复位
    /// （组词中不做，免得打断输入法；下次打开编辑器自然是新变体）。
    func refreshInlineMoodImages() {
        guard textView.markedTextRange == nil, headlineField.markedTextRange == nil,
              !writingToolsSessionActive else {
            // 审计二轮 08：组词期间跳过换色，记待刷新、落字后补执行（见 textViewDidChange）；
            // Writing Tools 会话中同理，记待刷新、会话结束补执行。
            inlineMoodRefreshPending = true
            return
        }
        inlineMoodRefreshPending = false
        textView.fusion.cancel()
        textView.fusion.restyle(font: effectiveBodyFont)
        // 无内联心情时不重建：重建会把非心情附件（如粘贴进来的图片）
        // 经 inlinePlainText 丢掉，还会把选区压成光标；只有真有熊脸附件
        // 时才需要换深浅变体（动态墨色本身随主题自动解析，无需重建）。
        // GIF 同款守门：首帧到站后也靠这次重建把占位换成首帧（见 didSelectGIF）。
        if headlineField.font?.pointSize != headlineFont.pointSize
            || containsInlineMood(headlineField.attributedText)
            || containsInlineGIF(headlineField.attributedText) {
            refreshHeadlineAppearance()
        }
        guard containsInlineMood(textView.attributedText) || containsInlineGIF(textView.attributedText) else { return }
        let bodySelection = textView.selectedRange
        setBodyAttributedText(committedContent())
        textView.selectedRange = clampedSelection(bodySelection, in: textView.attributedText.length)
    }

    /// 选区按新文本长度裁定（位置与长度都夹在文本内；UTF-16 单位，与 selectedRange 一致）。
    func clampedSelection(_ selection: NSRange, in length: Int) -> NSRange {
        let location = min(max(selection.location, 0), length)
        let end = min(max(selection.location + selection.length, location), length)
        return NSRange(location: location, length: end - location)
    }

    /// 是否含内联熊脸附件（主题切换重建的守门：无附件时跳过重建）。
    func containsInlineMood(_ attributed: NSAttributedString?) -> Bool {
        guard let attributed = attributed, attributed.length > 0 else { return false }
        var found = false
        attributed.enumerateAttribute(BearyText.inlineMoodKeyAttribute, in: NSRange(location: 0, length: attributed.length), options: []) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// 是否含内联 GIF 附件（主题切换重建的守门，与心情同款）。
    func containsInlineGIF(_ attributed: NSAttributedString?) -> Bool {
        guard let attributed = attributed, attributed.length > 0 else { return false }
        var found = false
        attributed.enumerateAttribute(BearyText.inlineGifKeyAttribute, in: NSRange(location: 0, length: attributed.length), options: []) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// 正文／标题还有未落字的拼音组合串（marked text）。
    var hasMarkedText: Bool {
        textView.markedTextRange != nil || headlineField.markedTextRange != nil
    }

    /// 把组合串按原样落字（退出存草稿前调）：草稿里留得下这段拼音，
    /// 重进能看见再改，不静默丢（专家 r3 第 10 位）。发布不走这里，
    /// 发布先拦截提示选字，免得把拼音串发出去。
    func commitMarkedText() {
        if textView.markedTextRange != nil { textView.unmarkText() }
        if headlineField.markedTextRange != nil { headlineField.unmarkText() }
    }

    /// P1-15：正文取数统一走已落字口径——trimmedContent 即 trim 后的已落字正文，
    /// 以排除 marked 的口径计；空判定、草稿落盘均以它为准。
    func trimmedContent() -> String {
        return committedContent().trimmed
    }

    /// 正文不限字（2026-12-08 Li 定去掉 5000 上限），字数圆环/计数已删；
    /// 本函数只剩占位显隐。
    func updateCountLabel() {
        // 占位字先清后入不重叠：打字时 0.07s 快速淡出（旧写法
        // micro 淡出与首字重叠糊在一起）；删空时延迟同档再淡入，
        // 连续删改不闪。减动效/未进窗口直设。
        let hasText = !textView.text.isEmpty
        placeholderLabel.syncPromptAction(in: textView)
        guard BearyMotion.animated(true), placeholderLabel.window != nil else {
            placeholderLabel.isHidden = hasText
            placeholderLabel.alpha = 1
            return
        }
        if hasText {
            guard !placeholderLabel.isHidden else { return }
            UIView.animate(withDuration: 0.07, delay: 0, // beary-lint: allow（占位字先清定版 0.06-0.08s）
                           options: [.curveEaseOut, .beginFromCurrentState],
                           animations: { self.placeholderLabel.alpha = 0 },
                           completion: { [weak self] _ in
                guard let self = self, !self.textView.text.isEmpty else { return }
                self.placeholderLabel.isHidden = true
                self.placeholderLabel.alpha = 1
            })
        } else {
            if !placeholderLabel.isHidden, placeholderLabel.alpha == 1 { return }
            placeholderLabel.isHidden = false
            placeholderLabel.alpha = 0
            UIView.animate(withDuration: 0.07, delay: 0.07, // beary-lint: allow（占位字后入定版 0.06-0.08s）
                           options: [.curveEaseOut, .beginFromCurrentState],
                           animations: { self.placeholderLabel.alpha = 1 })
        }
    }


    // MARK: - 正文空态随机句（2026-12-19 Li 定）

    /// 占位搭建：新建且正文为空时 12 句句库随机一句作灰字占位（每次进
    /// 编辑器随机抽、本实例内不变，删空再现还是同一句；无换一句钮）；
    /// 只有点橙色省略号才整句填入正文（见 emptyPromptTapped 与
    /// BearyComposerPlaceholderLabel 命中判定，2026-12-22 Li 定：点整句
    /// 易误填不想用的开头），点句子其他地方穿透聚焦、直接打字灰字按
    /// updateCountLabel 现行口径淡出、不填入。编辑已有日记不出现随机句，
    /// 保留原占位「写一点，留一点」且不可点。句库文案走 xcstrings
    /// composer.empty_prompt_1...12（中英各 12 句，均以省略号收尾、
    /// 第 8 句双省略号）。
    func setupBodyPlaceholder() {
        placeholderLabel.numberOfLines = 0
        // 命中矩形按左排算（见 BearyComposerPlaceholderLabel），对齐锁死
        // 左对齐，不靠外部默认，免得短行省略号横向错位。
        placeholderLabel.textAlignment = .left
        guard !isEditMode else {
            placeholderLabel.text = NSLocalizedString("widget.empty.hint", comment: "")
            placeholderLabel.ellipsisRanges = []
            placeholderLabel.isUserInteractionEnabled = false
            return
        }
        let keys = (1...12).map { "composer.empty_prompt_\($0)" }
        guard let key = keys.randomElement() else {
            placeholderLabel.text = NSLocalizedString("widget.empty.hint", comment: "")
            placeholderLabel.ellipsisRanges = []
            placeholderLabel.isUserInteractionEnabled = false
            return
        }
        let prompt = NSLocalizedString(key, comment: "")
        // 填入文本去全部省略号；光标停第一处省略号的位置——尾句即句尾，
        // 第 8 句「此刻我坐在……，手边是……」填入「此刻我坐在，手边是」、
        // 光标停「坐在」后第一空，用户先填地点再点句尾补手边之物，
        // 正文里不留省略号待删。
        if let firstEllipsis = prompt.firstIndex(of: "…") {
            emptyPromptCursorOffset = prompt[..<firstEllipsis].utf16.count
        } else {
            emptyPromptCursorOffset = prompt.utf16.count
        }
        emptyPromptFillText = prompt.replacingOccurrences(of: "…", with: "")
        // 灰字整句＋省略号橙点（预览定版）；橙走 deepOrangeText 过文字对比。
        let attributed = NSMutableAttributedString(
            string: prompt,
            attributes: [.font: bodyFont, .foregroundColor: BearyColors.gray]
        )
        let nsPrompt = prompt as NSString
        var searchRange = NSRange(location: 0, length: nsPrompt.length)
        var ellipsisRanges: [NSRange] = []
        while searchRange.length > 0 {
            let found = nsPrompt.range(of: "…", options: [], range: searchRange)
            if found.location == NSNotFound { break }
            attributed.addAttribute(.foregroundColor, value: BearyColors.deepOrangeText, range: found)
            ellipsisRanges.append(found)
            let next = found.location + found.length
            searchRange = NSRange(location: next, length: nsPrompt.length - next)
        }
        placeholderLabel.attributedText = attributed
        // 只有省略号可点填入：命中区间与橙色 run 同批记录（第 8 句
        // 中间与句尾两处都可点，填入后光标仍停第一处）。
        placeholderLabel.ellipsisRanges = ellipsisRanges
        placeholderLabel.isUserInteractionEnabled = true
        // 占位句不再与正文框双停：读屏隐藏，填入改挂正文框自定义动作。
        placeholderLabel.isAccessibilityElement = false
        placeholderLabel.accessibilityElementsHidden = true
        placeholderLabel.promptAction = UIAccessibilityCustomAction(name: prompt) { [weak self] _ in
            guard let self = self, self.textView.text.isEmpty else { return false }
            self.emptyPromptTapped()
            return true
        }
        placeholderLabel.syncPromptAction(in: textView)
        placeholderLabel.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(emptyPromptTapped))
        )
        placeholderLabel.onActivate = { [weak self] in
            guard let self = self, self.textView.text.isEmpty else { return false }
            self.emptyPromptTapped()
            return true
        }
    }

    /// 点省略号整句填入：只在新建且正文为空时生效；insertText 走正常输入
    /// 通道（textViewDidChange 照常刷发布态/草稿/高度），随后光标移到
    /// 第一处省略号位置（尾句即句尾）。键盘未起时先聚焦再填入。
    @objc func emptyPromptTapped() {
        guard !isEditMode, textView.text.isEmpty, let fillText = emptyPromptFillText else { return }
        textView.becomeFirstResponder()
        textView.insertText(fillText)
        let location = min(emptyPromptCursorOffset, (fillText as NSString).length)
        textView.selectedRange = NSRange(location: location, length: 0)
    }

    func hasUploadingImage() -> Bool {
        for item in imageItems {
            if item.uploading {
                return true
            }
        }
        return false
    }

    /// 未落盘的图片数（媒体迁移片4）：既无 key 又无本地
    /// 文件（仍在读图／编码）才算没存进草稿／检查点；本地
    /// 文件完整的图是正常闲置态，不计。
    func unsavedImageCount() -> Int {
        imageItems.filter { $0.key == nil && $0.localFile == nil }.count
    }

    /// 发布门：有可发布的图即算有内容——只加图、不打字也能发布（2026-12-11 Li 定去限制）。
    /// 与草稿落盘的空判定同口径（见 saveDraftNow）：已有服务端 key 或本地文件已落盘的图才算；
    /// 连本地文件都没有的内存占位项（仍在读图／编码）不算，免得点发布时中心无图可传。
    /// 发布门内容口径与草稿空判定对齐：正文／标题／图／视频／语音／
    /// 文件附件任一在位即可存（07 主要 5，只加语音存不了）。
    func hasPublishableContent(committedBody: String? = nil) -> Bool {
        let trimmed = committedBody?.trimmed ?? trimmedContent()
        return !trimmed.isEmpty || !headlineText.isEmpty || hasPublishableImage()
            || videoItem != nil || voiceItem != nil || !attachmentItems.isEmpty
    }

    func hasPublishableImage() -> Bool {
        for item in imageItems {
            if item.key != nil || item.localFile != nil {
                return true
            }
        }
        return false
    }

    func updatePublishState() {
        updatePublishState(committedBody: nil)
    }

    private func updatePublishState(committedBody: String?) {
        // C11：超长时发布钮保持可用（不禁用），点发布时 toast 报当前字数。
        // 媒体迁移片4：新建／编辑都不预上传，上传中只剩选图
        // 准备（读图／编码／视频压缩）未落盘的占位态。新建态
        // 不禁用（发布中心接管）；编辑态保留该门——准备中的
        // 图／视频还没本地文件，此时保存会把它们丢掉，须等
        // 准备落盘（闲置态）再保存。
        // U13 改真禁用（2026-11-03 Li 定，旧“视觉置灰但可点、点按给‘先写点什么’”口径作废）：
        // 去空白后正文为空且无可发布的图时按钮真禁用；空态下点按无反应、无提示。
        // 2026-12-11（Li 定去限制）：只加图、不打字也能发布——有图即算有内容，
        // 不再只认文字；无图无字仍禁用（见 hasPublishableImage）。
        // 超长时保持可用的口径不动。
        // 补审 2：引用体缺失占位／后台补拉在途不禁发——
        // quoteId 已保留，未主动清时保存原样保留原引用。
        // B2：关闭进行中时发布钮亦禁用——关闭保存与发布提交不得并发
        //（发布会另起一条 saveDraftNow + 请求链，与关闭保存抢同一篇草稿）。
        // 切到另一账号时冻结（editOriginFrozen，第三轮审计第 5 项），切回原账号即解冻。
        // 编辑态脏门（2026-11-18 Li 定）：内容与原文一致时保存钮置灰不可点，
        // 任一改动即恢复可点；新建态不受此门限制。
        let uploadGate = hasPendingVideoSelection || (isEditMode && (hasUploadingImage() || hasVideoUploading()))
        // 没有传入同次输入快照时，仍按需读取已落字正文。
        lazy var body = committedBody ?? self.committedContent()
        let editDirty = !isEditMode || isEditDirtyVsOriginal(committedBody: body)
        publishButton.isEnabled = !isPublishing && !isClosing && !isDraftExitSaving && attachmentImportBatch == nil && !uploadGate && !editOriginFrozen && hasPublishableContent(committedBody: body) && editDirty
        refreshPublishAppearance()
        refreshPublishBusyState()
        refreshPublishingInputFreeze()
    }

    /// D 批：发布/保存请求在途时冻结编辑输入（发布钮本身由上方的 updatePublishState
    /// 单独管禁用，本函数不动它）：正文不可改；天气（含工具栏天气钮与附加栏
    /// 开关，这两处是天气行的入口）与图片（添加钮 + 每项移除/裁剪钮 + 条内
    /// 点按重试走容器手势，一并关容器交互）不可点。挂在 updatePublishState 里，
    /// 故 performUpdate 的成功与失败分支只要走原有的
    /// isPublishing = false + updatePublishState() 即恢复，无需各分支另写恢复。
    /// 新建发布交接后编辑器直接退出，不再复位 isPublishing。
    /// 取消路径不动：进行中点取消仍走原有“发布中…”提示，不关编辑器、不碰草稿；
    /// 请求结束后的取消直接关（决议第 4 项 B），草稿按原规则保留；本函数不碰
    /// 发布成功后的清草稿逻辑（清草稿由发布中心成功分支做）。
    /// 恢复时直接置回可用：上述控件在别处没有其他禁用逻辑（grep 无其他 isEnabled/
    /// isEditable 赋值），不会误解开本应禁用的项。
    /// B2：关闭保存期间同款冻结（isClosing 进 frozen）：保存期间输入框不再可
    /// 输入，点按入口同禁；冻结经 updatePublishState 统一施加/解除，关闭
    /// 成功随编辑器消失、失败或留页时由 performCloseSave 复位 isClosing 后
    /// 再调 updatePublishState() 恢复。版本核对仍保留（见 performCloseSave）：
    /// 冻结只拦键盘与点按，上传完成回写 key、引用校验回填等异步回包仍可能
    /// 在保存期间递增版本，那时接着保存最新版。
    func refreshPublishingInputFreeze() {
        // 发布在途与关闭保存期间同冻——正文/标题只读
        // （UITextView 不可编辑时仍可选区复制），各入口钮同禁。
        let frozen = isPublishing || isDraftExitSaving || isClosing || editOriginFrozen
        if frozen { invalidateSavedVideoPreview() }
        if frozen { textView.fusion.cancel() }
        textView.isEditable = !frozen
        headlineField.isEditable = !frozen
        // P1-14：冻结清单补齐全部入口——草稿 pill、引用钮、已选 Chip（写给）、
        // @ 清除、引用卡 ×（含已删行“移除”）；其余入口见下。
        draftPillButton.isEnabled = !frozen && attachmentImportBatch == nil
        // 窄屏 5 项之 3：独立行重试钮同属发布冻结清单——在途点重试会与
        // 发布流程并发写同一篇草稿，冻结与工具栏其他入口同口径恢复。
        draftStatusRetryButton.isEnabled = !frozen
        quoteToolButton.isEnabled = !frozen
        quoteCardRemoveButton.isEnabled = !frozen
        quoteDeletedRemoveButton.isEnabled = !frozen
        // 底部元信息行定位钮同理补齐（其 handler 本就有 isPublishing 第二道守卫，此处是第一道禁用）。
        headlineClearButton.isEnabled = !frozen
        headlineClearHitButton.isEnabled = !frozen
        locationMetaButton.isEnabled = !frozen
        dateMetaButton.isEnabled = !frozen
        weatherChipButton.isEnabled = !frozen
        tagMetaButton.isEnabled = !frozen
        imageUndoButton.isEnabled = !frozen
        imageToolButton.isEnabled = !frozen
        templateToolButton.isEnabled = !frozen
        fileToolButton.isEnabled = !frozen && attachmentImportBatch == nil
        // 附件行整体随冻结禁点按（行在 refreshAttachmentRow 里重建，容器级
        // 禁用不受重建时序影响；编辑器行内只有移除钮，预览只在详情页）。
        attachmentRowView.isUserInteractionEnabled = !frozen
        videoItem?.removeButton.isEnabled = !frozen
        videoItem?.retryButton.isEnabled = !frozen
        voiceToolButton.isEnabled = !frozen
        voiceItem?.removeButton.isEnabled = !frozen
        for item in imageItems {
            item.removeButton.isEnabled = !frozen
            item.container.isUserInteractionEnabled = !frozen
        }
    }

    /// 保存中态：玻璃胶囊内正中转圈、文字隐去，胶囊宽高与邻钮位置
    /// 全不变（旧版标题改「保存中…」＋预留忙态宽，撑大视觉间距）；
    /// 读屏标签切「保存中…」，按钮本身保持禁用防重发。
    func refreshPublishBusyState() {
        if isPublishing {
            publishButton.titleLabel?.alpha = 0
            publishButton.accessibilityLabel = BearyRepeatedCopy.saving
            BearyMotion.setHidden(false, on: publishRingView)
            publishRingView.startSpinning()
        } else {
            publishButton.titleLabel?.alpha = 1
            publishButton.accessibilityLabel = NSLocalizedString("books.save", comment: "")
            publishRingView.stopSpinning()
            BearyMotion.setHidden(true, on: publishRingView)
        }
    }

    // MARK: - 内联图片（自定义心情图：自定义选择器里点选插进正文或标题、上传只进库；

    // GIF 与常规图同一 [gif:] 记号，常规图只显首帧静态）

    /// 自定义心情图首帧预取（编辑器里只显首帧）：缩略图到站后记缓存，若该图仍在
    /// 文中，重建一次把占位换成首帧（GIF 与常规图同款，缩略图都是 JPEG）。
    func prefetchGIFFirstFrame(key: String) {
        guard let rand = BearyGIF.randKey(from: key), gifFirstFrames[rand] == nil,
              let url = BearyImageURLs.imageURL(key: key, thumb: true) else { return }
        let generation = draftDocumentIdentity.generation
        BearyImageLoader.shared.loadImageData(url: url) { [weak self] result in
            guard let self = self, case .success(let data) = result, let image = UIImage(data: data) else { return }
            DispatchQueue.main.async {
                guard self.draftDocumentIdentity.matches(generation), self.inlineGifKeys.contains(key) else { return }
                self.gifFirstFrames[rand] = image
                if self.inlineGifKeys.contains(key) { self.refreshInlineMoodImages() }
            }
        }
    }

    /// 正文/标题里实际引用的 GIF key（按 inlineGifKeys 顺序过滤引用）：
    /// 删掉 GIF 后 key 不再进 images，GC 可回收；发布 images 仍按此口径带，
    /// 但 9 张上限只数照片、不数这里（2026-11-20 Li 定：表情不占照片名额）。
    func referencedGifKeys() -> [String] {
        let text = headlineText + "\n" + committedContent()
        return inlineGifKeys.filter { key in
            guard let rand = BearyGIF.randKey(from: key) else { return false }
            return text.contains("[gif:\(rand)]")
        }
    }

    /// 9 张上限的剩余名额：只数照片条（自定义表情不占名额，2026-11-20 Li 定）。
    var albumPickerCapacity: BearyAlbumPickerCapacity {
        BearyAlbumPickerCapacity(imageCount: imageItems.count, maxImages: Self.maxImages, hasVideo: videoItem != nil)
    }

    func createImageItem(localImage: UIImage?, key: String?, uploading: Bool, localFile: String?, failed: Bool) -> ComposerImageItem {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        // 网页 thumb 本身无容器底：单项背后不再铺 faint 底，圆角 10 由容器裁剪提供。
        container.backgroundColor = UIColor.clear
        container.layer.cornerRadius = BearyCorners.single
        container.layer.masksToBounds = true
        let imageView = UIImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.image = localImage
        container.isUserInteractionEnabled = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(didTapImageItem(_:)))
        container.addGestureRecognizer(tap)
        // 长按拖动排序：长按抬起单项、横拖换位（见 didLongPressImageItem）。
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(didLongPressImageItem(_:)))
        longPress.minimumPressDuration = 0.35
        container.addGestureRecognizer(longPress)
        // 图片上传转圈改网页同款圆环（不再用下拉刷新那套 icon_refresh）。
        let spinner = BearyWebRingSpinnerView()
        // F7：上传行内进度——缩略图底边 3pt 橙条（F9 编辑资料页同款：
        // BearyColors.orange、封顶 0.95、成功／失败回包即撤；圆环仍保留）。
        // 平时隐藏，首个上传字节进度回调到达时才亮（选图后原图／压缩确认
        // 窗口内不亮 0 进度条，只走圆环，与现行一致）。
        let progressView = UIProgressView(progressViewStyle: .default)
        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.progressTintColor = BearyColors.orange
        progressView.trackTintColor = UIColor(white: 1, alpha: 0.4)
        progressView.progress = 0
        progressView.isHidden = true
        // 上传态已由 × 钮的“取消上传 N”读出，条本身不单独进 VoiceOver。
        progressView.isAccessibilityElement = false
        // 失败态：行内红底块（网页 thumb-fail 同款：红 10% 底 + 图标 + “上传失败，点按重试”），
        // 点块重试，不弹全局框；发布时有失败图直接 toast 拦截（决议第 5 项 A），不弹框。
        let failView = UIView()
        failView.translatesAutoresizingMaskIntoConstraints = false
        failView.backgroundColor = BearyColors.red.withAlphaComponent(0.10)
        failView.layer.cornerRadius = BearyCorners.single
        failView.layer.masksToBounds = true
        failView.isHidden = !failed
        let failStack = UIStackView()
        failStack.translatesAutoresizingMaskIntoConstraints = false
        failStack.axis = .vertical
        failStack.spacing = 3 // beary-lint: allow
        failStack.alignment = .center
        let failIcon = UIImageView(image: BearyIconImages.image(named: "icon_image", pointSize: 20))
        failIcon.tintColor = BearyColors.red
        failIcon.contentMode = .scaleAspectFit
        failIcon.translatesAutoresizingMaskIntoConstraints = false
        let failLabel = UILabel()
        failLabel.translatesAutoresizingMaskIntoConstraints = false
        failLabel.text = NSLocalizedString("composer.upload_failed", comment: "")
        failLabel.font = BearyDynamicType.captionFont()
        failLabel.textColor = BearyColors.destructiveText
        failLabel.textAlignment = .center
        // 扫包 130（#1253 回归）：文案 9 字 × 12pt 约 108pt，缩略图仅 84pt、
        // failStack 两侧各留 4pt 后只剩 76pt，单行会被截成“上传失败，…”、
        // “点按重试”看不见；放宽至两行（图标 20 + 间距 3 + 两行约 29 = 52 < 84）。
        failLabel.numberOfLines = 2
        failStack.addArrangedSubview(failIcon)
        failStack.addArrangedSubview(failLabel)
        failView.addSubview(failStack)
        let removeButton = BearyHit44Button(type: .system)
        removeButton.isHidden = !uploading
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        // I6：图片移除改用 icon_close 资产（不再用文字 ×）。
        // D-G16：网页 .thumb-x 22×22、top 4、right 4；原 20/top 2/right -2 改齐，
        // 圆角随尺寸改 11 以保持正圆（裁剪钮不在本项内，不动）。
        // UI 审查二轮 A2：原 22×22 钮靠 Hit44 向外扩，扩出 84 容器外的部分
        // 被父容器 hitTest 截掉，有效热区只剩约 37×37。改钮帧 44×44 全收进
        // 容器（贴顶贴右），视觉圆拆成子视图仍停在原 top 4/right 4 的
        // 22×22 位置，默认视觉不变、热区实打实 44×44。
        let removeCircle = UIView()
        removeCircle.translatesAutoresizingMaskIntoConstraints = false
        removeCircle.backgroundColor = BearyColors.imageScrim
        removeCircle.layer.cornerRadius = 11 // beary-lint: allow
        removeCircle.layer.masksToBounds = true
        removeCircle.isUserInteractionEnabled = false
        let removeIcon = UIImageView(image: BearyIconImages.image(named: "icon_close", pointSize: 12))
        removeIcon.translatesAutoresizingMaskIntoConstraints = false
        removeIcon.tintColor = UIColor.white
        removeIcon.contentMode = .scaleAspectFit
        removeCircle.addSubview(removeIcon)
        removeButton.addSubview(removeCircle)
        NSLayoutConstraint.activate([
            removeCircle.topAnchor.constraint(equalTo: removeButton.topAnchor, constant: 4),
            removeCircle.trailingAnchor.constraint(equalTo: removeButton.trailingAnchor, constant: -4),
            removeCircle.widthAnchor.constraint(equalToConstant: 22),
            removeCircle.heightAnchor.constraint(equalToConstant: 22),
            removeIcon.centerXAnchor.constraint(equalTo: removeCircle.centerXAnchor),
            removeIcon.centerYAnchor.constraint(equalTo: removeCircle.centerYAnchor),
            removeIcon.widthAnchor.constraint(equalToConstant: 12),
            removeIcon.heightAnchor.constraint(equalToConstant: 12),
        ])
        removeButton.addTarget(self, action: #selector(didTapRemoveImage(_:)), for: .touchUpInside)
        removeButton.bearyAddPressFeedback()
        // C11：左下角独立裁剪钮已删，点缩略图主体直接进裁剪页（见 didTapImageItem）。
        container.addSubview(imageView)
        container.addSubview(spinner)
        container.addSubview(progressView)
        container.addSubview(failView)
        container.addSubview(removeButton)
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: 84),
            container.heightAnchor.constraint(equalToConstant: 84),
            imageView.topAnchor.constraint(equalTo: container.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            spinner.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: 20),
            spinner.heightAnchor.constraint(equalToConstant: 20),
            progressView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            progressView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            progressView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            progressView.heightAnchor.constraint(equalToConstant: 3),
            failView.topAnchor.constraint(equalTo: container.topAnchor),
            failView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            failView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            failView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            failStack.centerXAnchor.constraint(equalTo: failView.centerXAnchor),
            failStack.centerYAnchor.constraint(equalTo: failView.centerYAnchor),
            failStack.leadingAnchor.constraint(greaterThanOrEqualTo: failView.leadingAnchor, constant: 4),
            failStack.trailingAnchor.constraint(lessThanOrEqualTo: failView.trailingAnchor, constant: -4),
            failIcon.widthAnchor.constraint(equalToConstant: 20),
            failIcon.heightAnchor.constraint(equalToConstant: 20),
            removeButton.topAnchor.constraint(equalTo: container.topAnchor),
            removeButton.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            removeButton.widthAnchor.constraint(equalToConstant: 44),
            removeButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        if uploading {
            spinner.startSpinning()
        } else {
            // 恢复项（编辑回填／草稿恢复／检查点重建）建项时 uploading 为 false：
            // 圆环初始 isHidden 为 false、又无旋转动画，不停就会以静止圆环一直
            // 盖在缩略图上；非上传态建项即藏起，后续起传由 markUploading 重显。
            spinner.stopSpinning()
        }
        if failed {
            imageView.isHidden = true
        }
        let item = ComposerImageItem(key: key, uploading: uploading, localFile: localFile, failed: failed, container: container, imageView: imageView, spinner: spinner, progressView: progressView, failView: failView, removeButton: removeButton)
        let imageElement = BearyComposerImageAccessibilityElement(accessibilityContainer: container)
        imageElement.onActivate = { [weak self, weak item] in
            guard let self = self, let item = item else { return }
            self.activateImageItem(item)
        }
        container.accessibilityElements = [imageElement, removeButton]
        // 审计-编辑器详情：新建即上传态的项，× 同为取消入口。
        removeButton.accessibilityLabel = uploading ? NSLocalizedString("composer.cancel_upload", comment: "") : NSLocalizedString("composer.delete_image", comment: "")
        return item
    }

    // MARK: - 上传状态（上传中 / 已传 / 失败三态；失败只亮红底重试块，不弹框）


    func markUploading(_ item: ComposerImageItem) {
        item.uploading = true
        item.failed = false
        BearyMotion.setHidden(true, on: item.failView)
        BearyMotion.setHidden(false, on: item.imageView)
        item.imageView.alpha = 1.0
        item.spinner.startSpinning()
        // F7：新一轮起传即清进度（上一轮残值不带进本轮）；条仍隐藏，
        // 首个上传字节进度回调到达时再亮（见 updateUploadProgress）。
        item.uploadProgressValue = 0
        item.progressView.setProgress(0, animated: false)
        BearyMotion.setHidden(true, on: item.progressView)
        // 审计-编辑器详情：上传中 × 即取消入口，VoiceOver 明说。
        item.removeButton.isHidden = false
        item.removeButton.accessibilityLabel = NSLocalizedString("composer.cancel_upload", comment: "")
        refreshAttachmentAccessibilityLabels()
    }

    /// F7：上传字节进度回调（URLSession delegate 线程，非主线程）——
    /// 回主线程更新本项缩略图底边进度条；只认本轮代次（取消／重传推高代次
    /// 后过期回调直接丢弃，不写回新一轮的条），进度单调递增、封顶 0.95
    ///（字节发完、等回包期间不先满格；成功／失败回包由 markUploaded／
    /// markFailed 撤条）。首个有效回调到达时才亮条。
    func updateUploadProgress(for item: ComposerImageItem, generation: Int, sent: Int64, expected: Int64) {
        guard expected > 0, sent >= 0 else { return }
        let value = min(Float(sent) / Float(expected), 0.95)
        DispatchQueue.main.async { [weak self, weak item] in
            guard let self, let item, item.uploading, generation == self.lockedUploadGeneration(of: item) else { return }
            guard value > item.uploadProgressValue else { return }
            item.uploadProgressValue = value
            BearyMotion.setHidden(false, on: item.progressView)
            item.progressView.setProgress(value, animated: true)
        }
    }

    func markUploaded(_ item: ComposerImageItem, key: String) {
        item.key = key
        item.uploading = false
        item.failed = false
        // B2：key 落袋即改草稿快照内容（上传完成是异步回包）：保存期间
        // 到达时关闭流程须凭版本变化续存最新版（见 performCloseSave），
        // 故这里递增编辑版本；紧随其后的 liveVideoKey 赋值是同一主线程
        // turn，不另增。
        editorEditVersion += 1
        BearyMotion.setHidden(true, on: item.failView)
        BearyMotion.setHidden(false, on: item.imageView)
        item.imageView.alpha = 1.0
        item.spinner.stopSpinning()
        // F7：上传完成即撤行内进度条。
        item.uploadProgressValue = 0
        item.progressView.setProgress(0, animated: false)
        BearyMotion.setHidden(true, on: item.progressView)
        item.removeButton.isHidden = true
        item.removeButton.accessibilityLabel = NSLocalizedString("composer.delete_image", comment: "")
        refreshAttachmentAccessibilityLabels()
    }

    func markFailed(_ item: ComposerImageItem) {
        item.uploading = false
        item.failed = true
        // B2：与 markUploaded 同口径递增编辑版本，供关闭流程核对
        //（上传失败同样是内容变化；与 B1 合入后失败态进草稿快照，
        // 本支单看时重存一次只是幂等复写，无害）。
        editorEditVersion += 1
        BearyMotion.setHidden(false, on: item.failView)
        BearyMotion.setHidden(true, on: item.imageView)
        item.spinner.stopSpinning()
        // F7：上传失败即撤行内进度条（只亮红底重试块，不动失败态）。
        item.uploadProgressValue = 0
        item.progressView.setProgress(0, animated: false)
        BearyMotion.setHidden(true, on: item.progressView)
        item.removeButton.isHidden = true
        item.removeButton.accessibilityLabel = NSLocalizedString("composer.delete_image", comment: "")
        refreshAttachmentAccessibilityLabels()
    }

    /// 无障碍：附件删除钮按条内顺序编号（“删除图片 1”／“取消上传 2”），
    /// 多图时 VoiceOver 不再读出多个同名按钮；增删、撤销恢复、上传态变化
    /// 后都重算，序号始终与条内实际顺序一致，删除行为本身不动。
    func refreshAttachmentAccessibilityLabels() {
        let scope = currentImageReorderScope()
        let order = imageItems.map { ObjectIdentifier($0) }
        let removalScope = currentPickerPreviewScope()
        let canReorder = canUseAccessibleImageReorder(scope: scope)
        for (index, item) in imageItems.enumerated() {
            item.removeButton.accessibilityLabel = item.uploading ? String(format: NSLocalizedString("composer.cancel_upload_indexed_accessibility", comment: ""), index + 1) : String(format: NSLocalizedString("composer.delete_image_indexed_accessibility", comment: ""), index + 1)
            guard let element = item.container.accessibilityElements?.first as? BearyComposerImageAccessibilityElement else { continue }
            element.accessibilityFrameInContainerSpace = item.container.bounds
            if item.failed {
                element.accessibilityLabel = String(format: NSLocalizedString("composer.image.failed_accessibility_label", comment: ""), Int32(index + 1))
                element.accessibilityTraits = [.button, .image]
            } else if item.uploading {
                element.accessibilityLabel = String(format: NSLocalizedString("composer.image.uploading_accessibility_label", comment: ""), Int32(index + 1))
                element.accessibilityTraits = [.staticText, .image]
            } else {
                element.accessibilityLabel = String(format: NSLocalizedString("composer.image.accessibility_label", comment: ""), Int32(index + 1))
                element.accessibilityTraits = [.button, .image]
            }
            // Rebuild actions with an exact binding, not a captured position.
            // Even removal + undo of the same item retires old rotor actions.
            element.reorderBinding = UUID()
            let binding = element.reorderBinding
            let directions = canReorder
                ? BearyImageReorderDirection.allCases.filter { $0.target(from: index, count: order.count) != nil }
                : []
            element.accessibilityCustomActions = directions.map { direction in
                let title = direction == .earlier
                    ? NSLocalizedString("composer.image.move_earlier_accessibility", comment: "")
                    : NSLocalizedString("composer.image.move_later_accessibility", comment: "")
                return UIAccessibilityCustomAction(name: title) { [weak self, weak item, weak element] _ in
                    guard let self, let item, let element, element.reorderBinding == binding,
                          (item.container.accessibilityElements?.first as? BearyComposerImageAccessibilityElement) === element
                    else { return false }
                    return self.moveImageForAccessibility(item, element: element, direction: direction,
                                                          scope: scope, expectedOrder: order)
                }
            }
            if let removalScope, !item.uploading {
                let action = UIAccessibilityCustomAction(name: NSLocalizedString("composer.delete_image", comment: "")) {
                    [weak self, weak item, weak element] _ in
                    guard let self, let item, let element, element.reorderBinding == binding,
                          self.imageItems.map({ ObjectIdentifier($0) }) == order,
                          self.draggingImageItem == nil, self.canDropImage(item, scope: removalScope) else { return false }
                    self.deleteImageItemWithUndo(item, referenceScope: removalScope)
                    UIAccessibility.post(notification: .layoutChanged, argument: self.imageUndoButton)
                    return true
                }
                element.accessibilityCustomActions = (element.accessibilityCustomActions ?? []) + [action]
            }
        }
    }

    @objc func didTapImageItem(_ gesture: UITapGestureRecognizer) {
        // 拖动排序抬手同帧的点按不打开预览。
        guard draggingImageItem == nil,
              ProcessInfo.processInfo.systemUptime - imageDragEndedAt > 0.3 else { return }
        guard let tappedView = gesture.view else { return }
        for item in imageItems where item.container === tappedView {
            activateImageItem(item)
            return
        }
    }

    /// 图片条激活入口（点按手势与 VoiceOver 双击共用）：失败重试、上传中不动、其余进裁剪。
    func activateImageItem(_ item: ComposerImageItem) {
        if !item.failed, item.imageView.image == nil, item.localFile != nil {
            if recoverPickerLocalPreview(item, completion: { [weak self, weak item] image in
                guard let self, let item else { return }
                if image != nil { self.openImagePreview(for: item) }
                else { self.showToast(message: NSLocalizedString("composer.image_not_loaded_retry", comment: "")) }
            }) { return }
            if item.localPreviewRequest != nil { return }
            showToast(message: NSLocalizedString("composer.image_not_loaded_retry", comment: ""))
            return
        }
                if item.failed {
                    if let name = item.localFile {
                        // 失败图重试：读盘解码也走后台队列，解完回主线程再起上传。
                        let ownerAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
                        imagePrepQueue.async { [weak self, weak item] in
                            let image = BearyDraftImageStore.image(for: name, accountId: ownerAccountId)
                            DispatchQueue.main.async {
                                guard let self = self, let item = item else { return }
                                var stillThere = false
                                for existing in self.imageItems {
                                    if existing === item {
                                        stillThere = true
                                    }
                                }
                                if !stillThere {
                                    return
                                }
                                if let image = image {
                                    self.startUpload(for: item, image: image)
                                }
                                // 本地文件读不出：保持失败态，下次点图再试。
                            }
                        }
                    } else {
                        // 无本地文件又无 key：无物可传，移除该项。
                        removeImageItem(item)
                    }
                    return
                }
                // 点缩略图全屏预览（详情页灯箱组件、本地图模式）；
                // 裁剪从预览里进。上传中也可看，裁剪等传完。
                openImagePreview(for: item)
    }

    /// 全屏预览：优先磁盘原图（本地文件），其次条内图；灯箱里
    /// 「裁剪」钮关预览后进裁剪页（上传中只提示、不进）。
    func openImagePreview(for item: ComposerImageItem) {
        if presentedViewController != nil { return }
        let presentPreview: (UIImage) -> Void = { [weak self, weak item] image in
            guard let self = self, let item = item,
                  self.imageItems.contains(where: { $0 === item }),
                  self.presentedViewController == nil else { return }
            let origin = item.container.superview.map {
                $0.convert(item.container.frame, to: nil)
            }
            self.presentImageViewer(
                startIndex: 0,
                localImages: [image],
                thumbnail: item.imageView.image,
                originFrame: origin
            ) { viewer in
                viewer.onCropAtIndex = { [weak self, weak item] _ in
                    guard let self = self, let item = item else { return }
                    self.presentedViewController?.dismiss(animated: BearyMotion.animated(true)) {
                        if item.uploading {
                            self.showToast(message: NSLocalizedString("composer.image_uploading", comment: ""))
                        } else {
                            self.openCropEditorForImageItem(item)
                        }
                    }
                }
            }
        }
        if let name = item.localFile {
            let ownerAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
            imagePrepQueue.async { [weak self, weak item] in
                let diskImage = BearyDraftImageStore.image(for: name, accountId: ownerAccountId)
                DispatchQueue.main.async {
                    guard let item = item else { return }
                    if let image = diskImage ?? item.imageView.image {
                        presentPreview(image)
                    } else {
                        self?.showToast(message: NSLocalizedString("composer.image_not_loaded_retry", comment: ""))
                    }
                }
            }
        } else if let image = item.imageView.image {
            presentPreview(image)
        } else {
            showToast(message: NSLocalizedString("composer.image_not_loaded_retry", comment: ""))
        }
    }

    func currentImageReorderScope() -> BearyImageReorderScope {
        BearyImageReorderScope(documentGeneration: draftDocumentIdentity.generation,
            ownerAccountId: composerOriginAccountId, currentAccountId: currentAccountIdForPublish(),
            authEpoch: BearyAPI.shared.authEpoch) // local-first: allow local auth epoch getter only, no network
    }

    private var canMutateImageReorder: Bool {
        BearyImageReorderAdmission.allows(isClosing: isClosing, isPublishing: isPublishing,
            isDraftExitSaving: isDraftExitSaving, editOriginFrozen: editOriginFrozen,
            originMismatch: isPublishOriginMismatch())
    }

    private func canUseAccessibleImageReorder(scope: BearyImageReorderScope) -> Bool {
        let session = SessionManager.shared
        guard let owner = BearyImageReorderAdmission.accessibleOwner(
            currentUserId: session.currentUser?.id, confirmedLocalGuest: session.isConfirmedLocalGuest,
            identityResolved: session.identityResolved, authUnknown: session.authUnknown,
            cloudSessionExpired: session.cloudSessionExpired, localAccountId: SessionManager.localAccountId)
        else { return false }
        return canMutateImageReorder && draggingImageItem == nil && imageReorderTransaction == nil
            && scope.ownerAccountId == owner && scope.currentAccountId == owner
            && scope == currentImageReorderScope()
    }

    private func moveImageForAccessibility(_ item: ComposerImageItem,
                                           element: BearyComposerImageAccessibilityElement,
                                           direction: BearyImageReorderDirection,
                                           scope: BearyImageReorderScope,
                                           expectedOrder: [ObjectIdentifier]) -> Bool {
        guard viewIfLoaded?.window != nil, presentedViewController == nil,
              canUseAccessibleImageReorder(scope: scope),
              expectedOrder == imageItems.map({ ObjectIdentifier($0) }),
              imageItems.contains(where: { $0 === item }) else { return false }
        var transaction = BearyImageReorderTransaction(original: expectedOrder, scope: scope)
        guard transaction.moveAdjacent(ObjectIdentifier(item), direction: direction),
              commitImageReorder(transaction, ended: true) else { return false }
        // Keep the same logical attachment focused after its numbered
        // label and available actions have been rebuilt.
        imageScrollView.scrollRectToVisible(item.container.convert(item.container.bounds, to: imageScrollView),
                                            animated: false)
        UIAccessibility.post(notification: .layoutChanged, argument: element)
        return true
    }

    /// Both a confirmed drag and a rotor move commit the existing #117
    /// transaction. No second order model, upload, or draft writer.
    private func commitImageReorder(_ transaction: BearyImageReorderTransaction<ObjectIdentifier>?,
                                    ended: Bool) -> Bool {
        let identities = imageItems.map { ObjectIdentifier($0) }
        guard canMutateImageReorder,
              let order = transaction?.committedOrder(current: identities, scope: currentImageReorderScope(),
                                                       ended: ended) else { return false }
        let installed = imageStackView.arrangedSubviews.map { ObjectIdentifier($0) }
        let containers = imageItems.map { ObjectIdentifier($0.container) }
        guard installed.count == containers.count, Set(installed) == Set(containers) else { return false }
        let byIdentity = Dictionary(uniqueKeysWithValues: imageItems.map { (ObjectIdentifier($0), $0) })
        let reordered = order.compactMap { byIdentity[$0] }
        guard reordered.count == imageItems.count else { return false }
        imageItems = reordered
        // Drag preview is already arranged. A rotor move uses the same
        // final order immediately, with no second gesture/animation.
        if installed != reordered.map({ ObjectIdentifier($0.container) }) {
            UIView.performWithoutAnimation {
                for (index, item) in imageItems.enumerated() {
                    guard let oldIndex = imageStackView.arrangedSubviews.firstIndex(where: { $0 === item.container }),
                          oldIndex != index else { continue }
                    imageStackView.removeArrangedSubview(item.container)
                    imageStackView.insertArrangedSubview(item.container, at: index)
                }
                view.layoutIfNeeded()
            }
        }
        refreshAttachmentAccessibilityLabels()
        scheduleDraftSave()
        return true
    }

    /// Cancel never writes imageItems: any automatic draft save during a
    /// gesture sees the original committed order. Restore only current views,
    /// never recreate items removed by another action or an old document.
    func cancelImageReorderPreview() {
        finishImageReorder(ended: false)
    }

    private func canDropImage(_ item: ComposerImageItem, scope: BearyPickerPreviewScope) -> Bool {
        canMutateImageReorder && currentPickerPreviewScope() == scope && presentedViewController == nil
            && view.window?.isKeyWindow == true && view.window?.windowScene?.activationState == .foregroundActive
            && !item.uploading && !pendingChoiceAwaiting.contains(where: { $0 === item })
            && imageItems.contains(where: { $0 === item })
    }

    private func finishImageReorder(ended: Bool) {
        imageDrop?.clear()
        imageDrop = nil
        guard let item = draggingImageItem else { return }
        let identities = imageItems.map { ObjectIdentifier($0) }
        let scope = currentImageReorderScope()
        let validEnd = ended && canMutateImageReorder
            && imageReorderTransaction?.matches(current: identities, scope: scope) == true
        let unchangedEnd = validEnd && imageReorderTransaction?.preview == identities
        let transaction = imageReorderTransaction
        draggingImageItem = nil
        imageReorderTransaction = nil
        imageDragEndedAt = ProcessInfo.processInfo.systemUptime
        imageScrollView.isScrollEnabled = imageDragScrollWasEnabled
        let committed = commitImageReorder(transaction, ended: validEnd)
        // A cancelled/invalid gesture resets only the live arranged views.
        // The canonical model has not changed, including all attachment data.
        if !committed && !unchangedEnd {
            UIView.performWithoutAnimation {
                item.container.layer.removeAllAnimations()
                item.container.transform = .identity
                for (index, current) in imageItems.enumerated() {
                    guard let installedIndex = imageStackView.arrangedSubviews.firstIndex(where: { $0 === current.container }),
                          installedIndex != index else { continue }
                    imageStackView.removeArrangedSubview(current.container)
                    imageStackView.insertArrangedSubview(current.container,
                        at: min(index, imageStackView.arrangedSubviews.count))
                }
                view.layoutIfNeeded()
            }
        } else if UIAccessibility.isReduceMotionEnabled {
            UIView.performWithoutAnimation { item.container.transform = .identity }
        } else {
            UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                item.container.transform = .identity
            }
        }
        if !committed { refreshAttachmentAccessibilityLabels() }
    }

    /// 图片长按拖动排序：长按抬起（放大＋置顶＋锁横滚），横拖过
    /// 相邻槽位即预览换位（只动视图），抬手确认后一次改模型、存草稿。
    /// 单图不拖；从 × 钮上起手不拖（× 照常删）。
    @objc func didLongPressImageItem(_ gesture: UILongPressGestureRecognizer) {
        guard let container = gesture.view else { return }
        if gesture.state == .cancelled || gesture.state == .failed {
            guard draggingImageItem?.container === container else { return }
            cancelImageReorderPreview()
            return
        }
        guard let item = imageItems.first(where: { $0.container === container }) else {
            if draggingImageItem?.container === container { cancelImageReorderPreview() }
            return
        }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let liftScale: CGFloat = reduceMotion ? 1 : 1.06
        switch gesture.state {
        case .began:
            guard draggingImageItem == nil, gesture.numberOfTouches == 1,
                  canMutateImageReorder, let scope = currentPickerPreviewScope(),
                  item.removeButton.isHidden || !item.removeButton.frame.contains(gesture.location(in: container)) else { return }
            if canDropImage(item, scope: scope) {
                imageDrop = BearyImageDrop(view: view, image: item.imageView.image, scope: scope,
                                           start: gesture.location(in: view))
            } else if imageItems.count == 1 { return }
            imageReorderTransaction = BearyImageReorderTransaction(
                original: imageItems.map { ObjectIdentifier($0) }, scope: currentImageReorderScope())
            draggingImageItem = item
            imageDragStartX = gesture.location(in: imageStackView).x
            imageDragScrollWasEnabled = imageScrollView.isScrollEnabled
            imageScrollView.isScrollEnabled = false
            imageStackView.bringSubviewToFront(container)
            BearyHaptics.medium()
            if reduceMotion {
                UIView.performWithoutAnimation { container.transform = .identity }
            } else {
                UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                    container.transform = CGAffineTransform(scaleX: liftScale, y: liftScale)
                }
            }
        case .changed:
            guard draggingImageItem === item, var transaction = imageReorderTransaction else { return }
            guard transaction.matches(current: imageItems.map { ObjectIdentifier($0) }, scope: currentImageReorderScope()),
                  canMutateImageReorder else {
                cancelImageReorderPreview()
                return
            }
            guard gesture.numberOfTouches == 1 else { cancelImageReorderPreview(); return }
            if let drop = imageDrop {
                guard drop.scope == currentPickerPreviewScope(), canDropImage(item, scope: drop.scope),
                      drop.stable(in: view) else { cancelImageReorderPreview(); return }
                if drop.update(gesture.location(in: view)) { return }
            }
            let translation = CGPoint(x: gesture.location(in: imageStackView).x - imageDragStartX, y: 0)
            container.transform = CGAffineTransform(translationX: translation.x, y: 0)
                .scaledBy(x: liftScale, y: liftScale)
            // 槽位宽 = 单项 84 + 间距 8；手指中心落进哪槽就换到哪。
            let slotWidth: CGFloat = 92
            let centerX = container.center.x + translation.x
            let target = min(max(Int(centerX / slotWidth), 0), transaction.preview.count - 1)
            guard transaction.move(ObjectIdentifier(item), to: target) else { return }
            let centerBefore = container.center.x
            imageReorderTransaction = transaction
            imageStackView.removeArrangedSubview(container)
            imageStackView.insertArrangedSubview(container, at: target)
            // 换位后槽位中心变了：平移量扣掉槽位差，图仍停在手指下；
            // 其余项动画让位。
            if reduceMotion {
                UIView.performWithoutAnimation { self.view.layoutIfNeeded() }
            } else {
                UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                    self.view.layoutIfNeeded()
                }
            }
            let slotDelta = container.center.x - centerBefore
            imageDragStartX += slotDelta
            container.transform = CGAffineTransform(translationX: translation.x - slotDelta, y: 0)
                .scaledBy(x: liftScale, y: liftScale)
            BearyHaptics.press()
        case .ended:
            guard draggingImageItem === item else { return }
            if let drop = imageDrop, drop.intent.vertical {
                let remove = drop.canRemove(gesture.location(in: view)) && drop.stable(in: view)
                    && imageReorderTransaction?.matches(current: imageItems.map { ObjectIdentifier($0) },
                                                        scope: currentImageReorderScope()) == true
                cancelImageReorderPreview()
                if remove, canDropImage(item, scope: drop.scope) {
                    deleteImageItemWithUndo(item, referenceScope: drop.scope)
                }
                return
            }
            finishImageReorder(ended: true)
        default:
            break
        }
    }

    /// C11：裁剪源解析：优先本地原图，其次条内图。
    func openCropEditorForImageItem(_ item: ComposerImageItem) {
        if presentedViewController != nil { return }
        if let name = item.localFile {
            let ownerAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
            imagePrepQueue.async { [weak self, weak item] in
                let diskImage = BearyDraftImageStore.image(for: name, accountId: ownerAccountId)
                DispatchQueue.main.async {
                    guard let self = self, let item = item else { return }
                    var stillThere = false
                    for existing in self.imageItems {
                        if existing === item {
                            stillThere = true
                        }
                    }
                    if !stillThere {
                        return
                    }
                    if let source = diskImage ?? item.imageView.image {
                        self.presentCropEditor(for: item, source: source)
                    } else {
                        self.showToast(message: NSLocalizedString("composer.image_not_loaded_retry", comment: ""))
                    }
                }
            }
        } else if let source = item.imageView.image {
            presentCropEditor(for: item, source: source)
        } else {
            showToast(message: NSLocalizedString("composer.image_not_loaded_retry", comment: ""))
        }
    }

    func insertImageItem(_ item: ComposerImageItem) {
        cancelImageReorderPreview()
        // 审计第 26 项：图片增减同样是字段变化——append 是否触发 didSet
        // 不作依赖，这里显式递增；删除/重置走 imageItems 整体赋值，由 didSet 覆盖。
        editorEditVersion += 1
        imageItems.append(item)
        imageStackView.addArrangedSubview(item.container)
        refreshAttachmentAccessibilityLabels()
        refreshImageStripVisibility()
        updatePublishState()
        updatePreferredContentSize()
        // 加图改内容栈高（图片条 96 高出现）：只调 updatePreferredContentSize
        // 不重算正文高，正文还按加图前的高度撑着，底部留空；与 refreshMetaRow 同病。
        updateTextViewHeight()
    }



    /// 审计-编辑器详情：取消在途上传——cancel 任务 + 代次 +1（迟到回包
    /// 由代次守卫丢弃）+ 清任务句柄与发起账号。上传中缩略图的 × 即取消入口
    /// （进度区，见 markUploading 的无障碍文案）；撤销恢复时
    /// didTapUndoRemovedImage 已会为仍上传态的项重起上传，故取消不丢图。
    /// R22-#6：任务取消、代次 +1、发起账号清掉三者在同一把锁内原子完成；
    /// 仍在后台编码的任务尚未建出，编码完成后的起传门控只认发起时捕获的
    /// 令牌，令牌已作废即不起传。
    func cancelUpload(for item: ComposerImageItem) {
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        item.uploadTask?.cancel()
        item.uploadTask = nil
        item.uploadGeneration += 1
        item.uploadAccountId = nil
    }

    func removeImageItem(_ item: ComposerImageItem) {
        cancelImageReorderPreview()
        cancelUpload(for: item)
        // 上传画质：准备中的项被删时记一笔（幂等），批内其余项不因此等不到收尾。
        notePickPrepFinished(item)
        var kept: [ComposerImageItem] = []
        for existing in imageItems {
            if existing !== item {
                kept.append(existing)
            }
        }
        imageItems = kept
        if let name = item.localFile {
            // P2-11：删图走后台队列（本篇记录随后由 scheduleDraftSave 重写，
            // 内存态里该文件已无引用，见 deletePairsIfUnreferencedAsync）。
            if isEditMode {
                BearyDraftImageStore.deletePairsIfUnreferencedAsync([name], excludingDraftId: currentDraftId,
                    forAccount: composerOriginAccountId ?? BearyDraftStore.currentAccountId, clearTicket: editDocumentClearTicket)
            } else {
                BearyDraftImageStore.deletePairsIfUnreferencedAsync([name], excludingDraftId: currentDraftId, forAccount: composerOriginAccountId ?? BearyDraftStore.currentAccountId, clearTicket: editDocumentClearTicket)
            }
        }
        imageStackView.removeArrangedSubview(item.container)
        item.container.removeFromSuperview()
        refreshAttachmentAccessibilityLabels()
        refreshImageStripVisibility()
        updatePublishState()
        scheduleDraftSave()
        updatePreferredContentSize()
        // 删图改内容栈高（图片条塌掉）：同 insertImageItem，正文高须同步重算。
        updateTextViewHeight()
    }

    /// C11：删图不再弹确认：先入单槽缓冲、条内即时消失、撤销条可见 10 秒。
    /// 期间草稿已按删除后状态落盘（scheduleDraftSave），本地文件暂不删；
    /// 点撤销即按原位恢复（含 key/localFile/上传态），恢复后重新落盘。
    func deleteImageItemWithUndo(_ item: ComposerImageItem, referenceScope: BearyPickerPreviewScope? = nil) {
        cancelImageReorderPreview()
        // 审计-编辑器详情：删图即取消在途上传（网络任务不继续跑、回包不回写）。
        cancelUpload(for: item)
        // 上传画质：准备中的项被删时记一笔（幂等），批内其余项不因此等不到收尾。
        notePickPrepFinished(item)
        var index = imageItems.count
        for (i, existing) in imageItems.enumerated() {
            if existing === item {
                index = i
            }
        }
        // 新删除顶掉旧缓冲：旧项先彻底提交（删本地文件），缓冲永不积压两项。
        commitPendingRemoval()
        var kept: [ComposerImageItem] = []
        for existing in imageItems {
            if existing !== item {
                kept.append(existing)
            }
        }
        imageItems = kept
        imageStackView.removeArrangedSubview(item.container)
        item.container.removeFromSuperview()
        refreshAttachmentAccessibilityLabels()
        pendingRemovedImage = PendingRemovedImage(item: item, index: index, referenceScope: referenceScope)
        pendingUndoTimer = Timer.scheduledTimer(withTimeInterval: Self.imageUndoSeconds, repeats: false) { [weak self] _ in
            self?.commitPendingRemoval()
        }
        refreshImageUndoBar()
        refreshImageStripVisibility()
        updatePublishState()
        scheduleDraftSave()
        updatePreferredContentSize()
    }

    @objc func didTapUndoRemovedImage() {
        // 删语音/文件与删图共用本钮：按当前缓冲分发。
        if pendingRemovedVoice != nil {
            undoRemovedVoice()
            return
        }
        if pendingRemovedAttachment != nil {
            undoRemovedAttachment()
            return
        }
        guard let pending = pendingRemovedImage else { return }
        if let scope = pending.referenceScope, scope != currentPickerPreviewScope() { return }
        // 满 9 张时不插回：撤销即确认删除，缓冲提交、toast 提示。
        if albumPickerCapacity.imageSlots == 0 {
            commitPendingRemoval()
            showToast(message: NSLocalizedString("timeline.toast.max_images", comment: ""))
            return
        }
        cancelImageReorderPreview()
        pendingUndoTimer?.invalidate()
        pendingUndoTimer = nil
        pendingRemovedImage = nil
        let item = pending.item
        let index = min(pending.index, imageItems.count)
        imageItems.insert(item, at: index)
        imageStackView.insertArrangedSubview(item.container, at: index)
        refreshAttachmentAccessibilityLabels()
        refreshImageUndoBar()
        refreshImageStripVisibility()
        updatePublishState()
        scheduleDraftSave()
        updatePreferredContentSize()
        // 上传中途被删又撤销：删期间到账的上传回调因“不在条里”已丢弃，
        // 恢复后若仍是上传态，从本地/条内图重启一次上传，避免永久卡上传中。
        if item.uploading {
            restartUploadForRestoredItem(item)
        }
    }

    func restartUploadForRestoredItem(_ item: ComposerImageItem) {
        // 第 25 轮 19 项：新建态也按已保存的上传方式续传——撤销恢复的项
        // 仍是上传态时，从本地/条内图重启一次上传；startUpload 内已按
        // uploadMode 分流（原图走 startOriginalUpload，压缩走现有路），
        // 不再因新建态跳过、也不静默按压缩传。旧口径“新建态不重启、
        // 等发布中心统一上传”会使撤销恢复的上传态项一直卡上传中。
        if let name = item.localFile {
            let ownerAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
            imagePrepQueue.async { [weak self, weak item] in
                let image = BearyDraftImageStore.image(for: name, accountId: ownerAccountId)
                DispatchQueue.main.async {
                    guard let self = self, let item = item else { return }
                    var stillThere = false
                    for existing in self.imageItems {
                        if existing === item {
                            stillThere = true
                        }
                    }
                    if !stillThere {
                        return
                    }
                    if let image = image {
                        self.startUpload(for: item, image: image)
                    } else {
                        self.markFailed(item)
                        self.updatePublishState()
                    }
                }
            }
        } else if let image = item.imageView.image {
            startUpload(for: item, image: image)
        } else {
            markFailed(item)
            updatePublishState()
        }
    }

    /// 提交缓冲删除（彻底删除）：计时到期、新删除顶替、发布/保存成功、取消、
    /// 切草稿时调用。本地文件后台删除（不堵退场）、key 丢弃（不调服务端，与旧直接删除同款
    /// 孤 key 口径）；无缓冲时为空操作（只清计时器与撤销条）。
    func commitPendingRemoval() {
        if !editDocumentClearIsCurrent {
            retireClearedEditDocument()
            return
        }
        pendingUndoTimer?.invalidate()
        pendingUndoTimer = nil
        commitPendingVoiceRemoval()
        commitPendingAttachmentRemoval()
        guard let pending = pendingRemovedImage else {
            refreshImageUndoBar()
            return
        }
        pendingRemovedImage = nil
        if pending.referenceScope == nil, let name = pending.item.localFile {
            // P2-11：删图走后台队列；本篇记录随后由 saveDraftNow 按删除后状态
            // 重写，内存态里该文件已无引用，见 deletePairsIfUnreferencedAsync。
            BearyDraftImageStore.deletePairsIfUnreferencedAsync([name], excludingDraftId: currentDraftId, forAccount: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
        }
        refreshImageUndoBar()
    }

    func refreshImageUndoBar() {
        // 文案随缓冲类型走（图片/录音/文件），样式与 10 秒口径共用。
        if pendingRemovedVoice != nil {
            imageUndoLabel.text = NSLocalizedString("composer.voice_deleted", comment: "")
        } else if pendingRemovedAttachment != nil {
            imageUndoLabel.text = NSLocalizedString("composer.attachment_deleted", comment: "")
        } else {
            imageUndoLabel.text = NSLocalizedString("composer.image_deleted", comment: "")
        }
        let visible = pendingRemovedImage != nil || pendingRemovedVoice != nil || pendingRemovedAttachment != nil
        imageUndoBar.isHidden = !visible
        refreshTransientBarContainer()
    }

    /// 起 10 秒撤销计时（删图/语音/文件共用单槽，调用方先 commitPendingRemoval 顶掉旧缓冲）。
    func startPendingUndoTimer() {
        pendingUndoTimer = Timer.scheduledTimer(withTimeInterval: Self.imageUndoSeconds, repeats: false) { [weak self] _ in
            self?.commitPendingRemoval()
        }
    }

    /// 浮层容器显隐：撤销条藏起时容器藏起；出现时淡入＋上滑
    ///（减动效或未进窗口时直设终值；条已不在内容栈，不再改内容高）。
    // Derive visibility from the bars actually installed in the shared stack.
    private var hasVisibleTransientBar: Bool {
        transientBarStack.arrangedSubviews.contains { !$0.isHidden }
    }

    func refreshTransientBarContainer() {
        guard isViewLoaded else { return }
        if hasVisibleTransientBar {
            guard transientBarContainer.isHidden || transientBarContainer.alpha < 1 else { return }
            transientBarContainer.layer.removeAllAnimations()
            transientBarContainer.isHidden = false
            if UIAccessibility.isReduceMotionEnabled || transientBarContainer.window == nil {
                transientBarContainer.alpha = 1
                transientBarContainer.transform = .identity
            } else {
                transientBarContainer.alpha = 0
                transientBarContainer.transform = CGAffineTransform(translationX: 0, y: 8)
                UIView.animate(withDuration: BearyMotion.micro, animations: {
                    self.transientBarContainer.alpha = 1
                    self.transientBarContainer.transform = .identity
                })
            }
        } else {
            guard !transientBarContainer.isHidden else { return }
            transientBarContainer.layer.removeAllAnimations()
            if UIAccessibility.isReduceMotionEnabled || transientBarContainer.window == nil {
                transientBarContainer.alpha = 0
                transientBarContainer.isHidden = true
            } else {
                UIView.animate(withDuration: BearyMotion.micro, animations: {
                    self.transientBarContainer.alpha = 0
                    self.transientBarContainer.transform = CGAffineTransform(translationX: 0, y: 8)
                }, completion: { _ in
                    // 动画期间若又有条要显示，不抢藏。
                    if !self.hasVisibleTransientBar {
                        self.transientBarContainer.isHidden = true
                    }
                })
            }
        }
    }

    @objc func didTapRemoveImage(_ sender: UIButton) {
        for item in imageItems {
            if item.removeButton == sender {
                // C11：不再直接删，改删后 10 秒撤销（见 deleteImageItemWithUndo）；
                // 提交后仍只去本地与 key 列表，不调服务端（孤 key 残留同旧口径）。
                deleteImageItemWithUndo(item)
                return
            }
        }
    }
}


@MainActor
final class BearyImageDrop {
    let scope: BearyPickerPreviewScope
    private(set) var intent: BearyDropIntent
    private let target = UIView()
    private let ghost = UIImageView()
    private let icon = UIImageView(image: BearyIconImages.image(named: "icon_trash", pointSize: 26)?.withRenderingMode(.alwaysTemplate))

    private static func frame(in view: UIView) -> CGRect {
        let bottom = min(view.safeAreaLayoutGuide.layoutFrame.maxY, view.keyboardLayoutGuide.layoutFrame.minY)
        return CGRect(x: view.bounds.minX, y: bottom - 60, width: view.bounds.width, height: 60)
    }

    init(view: UIView, image: UIImage?, scope: BearyPickerPreviewScope, start: CGPoint) {
        self.scope = scope
        intent = BearyDropIntent(start: start)
        target.frame = Self.frame(in: view)
        target.isUserInteractionEnabled = false
        target.backgroundColor = .secondarySystemBackground
        icon.frame = target.bounds
        icon.contentMode = .center
        icon.tintColor = .systemRed
        target.addSubview(icon)
        view.addSubview(target)
        ghost.image = image
        ghost.bounds = CGRect(x: 0, y: 0, width: 72, height: 72)
        ghost.layer.cornerRadius = BearyCorners.single
        ghost.clipsToBounds = true
        ghost.contentMode = .scaleAspectFill
        ghost.isHidden = true
        view.addSubview(ghost)
    }

    func stable(in view: UIView) -> Bool { target.frame == Self.frame(in: view) }

    func update(_ point: CGPoint) -> Bool {
        let prior = intent.armed
        intent.update(point, in: target.frame)
        guard intent.vertical else { return false }
        ghost.center = CGPoint(x: point.x, y: point.y - 68)
        ghost.isHidden = false
        if prior != intent.armed {
            if intent.armed { BearyHaptics.press() }
            target.backgroundColor = intent.armed ? .systemRed : .secondarySystemBackground
            icon.tintColor = intent.armed ? .white : .systemRed
        }
        return true
    }

    func canRemove(_ point: CGPoint) -> Bool { intent.canRemove(at: point, in: target.frame) }

    func clear() {
        target.removeFromSuperview()
        ghost.removeFromSuperview()
    }
}
