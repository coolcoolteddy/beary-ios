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
    override func accessibilityActivate() -> Bool {
        guard let onActivate = onActivate else { return false }
        onActivate()
        return true
    }
}

extension BearyComposerViewController {

    // MARK: - 正文与字数



    func textViewDidChange(_ textView: UITextView) {
        // 审计二轮 08：组词落字后补执行被跳过的主题换色（两处 marked 都空才补；
        // refresh 内已清标记，程序化重建不触发本回调，不会重入）。
        if inlineMoodRefreshPending, textView.markedTextRange == nil, headlineField.markedTextRange == nil {
            refreshInlineMoodImages()
        }
        if textView === headlineField {
            headlineDidChange()
            return
        }
        // GIF 覆盖层先刷新：打字移位／删记号时附件位置与覆盖视图同步，
        // 放 S10 高度早退前面（高度不变早退的那一拍也要跟位置）。
        refreshEditorGIFOverlays()
        // 审计第 26 项：正文变化递增编辑版本（标题分支已由 headlineDidChange 递增）。
        editorEditVersion += 1
        updateCountLabel()
        updatePublishState()
        scheduleDraftSave()
        // 正文仅表情放大：≤3 个纯表情时 2 倍字，4 个以上或有文字时恢复正常
        //（组词中不切，落字后下一轮 textViewDidChange 补上）。
        updateBodyEmojiOnlyFont()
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
        guard scrollView === textView else { return }
        bodyGIFOverlay.updateVisibility()
        bodyMoodOverlay.updateVisibility()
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

    // MARK: - 正文仅表情放大（2026-11-18 Li 定）


    /// 正文是否“仅含 ≤3 个表情”：除空白外只剩表情、个数 1...3。
    /// 空白（空格/换行）不计；[mood:]/[gif:] 记号各算一个表情（2026-11-22
    /// Li 定）：先把记号换成单个表情占位再数，正则与 inlineAttributedText
    /// 的记号正则相同。口径与 BearyText 的同名实现一字相同（两处在表情
    /// 放大支里同步改）；#1964 合入后两处统一到 BearyText，删本私有副本。
    private static func isEmojiOnlyBodyText(_ plain: String) -> Bool {
        let replaced: String
        if let regex = try? NSRegularExpression(pattern: "\\[mood:([a-z]+)\\]|\\[gif:([a-z0-9]+)\\]", options: []) {
            let ns = plain as NSString
            replaced = regex.stringByReplacingMatches(in: plain, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "🙂")
        } else {
            replaced = plain
        }
        let meaningful = replaced.filter { !$0.isWhitespace }
        guard (1...3).contains(meaningful.count) else { return false }
        return meaningful.allSatisfy { isEmojiCluster($0) }
    }

    /// 一个字素簇是否表情：至少一个“表情呈现”码点（或 VS16 序列），
    /// 且全部码点都是表情相关。Swift 的 Unicode.Scalar.Properties 没有
    /// Emoji_Component 一项，组件类码点改按值认：ZWJ、VS15/VS16、键帽
    /// （20E3 与 0-9/#/*）、标签字符（E0020–E007F，地区旗）。
    /// 这样纯数字、字母、“#”等不算表情；组合表情（ZWJ 全家、肤色、❤️、1️⃣）算一个。
    private static func isEmojiCluster(_ ch: Character) -> Bool {
        let scalars = ch.unicodeScalars
        guard scalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }) else { return false }
        return scalars.allSatisfy { s in
            s.properties.isEmoji || s.properties.isEmojiModifier
                || s.value == 0x200D || s.value == 0xFE0F || s.value == 0xFE0E || s.value == 0x20E3
                || (0x30...0x39).contains(s.value) || s.value == 0x23 || s.value == 0x2A
                || (0xE0020...0xE007F).contains(s.value)
        }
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
    func updateBodyEmojiOnlyFont() {
        guard textView.markedTextRange == nil else { return }
        let only = Self.isEmojiOnlyBodyText(committedContent()) && !Self.bodyHasNonTokenAttachment(textView.attributedText)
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
            textView.attributedText = styled
            textView.selectedRange = clampedSelection(savedRange, in: styled.length)
        }
        textView.font = font
        textView.typingAttributes = [.font: font, .foregroundColor: BearyColors.ink, .paragraphStyle: bodyParagraphStyle()]
        textView.layoutIfNeeded()
        // 仅表情放大态换字号后附件重建过，GIF 覆盖层位置要重算。
        refreshEditorGIFOverlays()
    }

    /// 正文回填统一入口：记号转回熊脸附件（与标题 setHeadlineText 同款中间层），
    /// typingAttributes 复位为正文字体 + 1.7 行高，免得附件后打字跟错样式。
    func bodyParagraphStyle() -> NSMutableParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.7
        paragraph.lineBreakMode = .byCharWrapping
        return paragraph
    }

    func setBodyAttributedText(_ plain: String?) {
        // 回填也按仅表情口径取字号：纯表情草稿恢复后仍放大；仅含 ≤3 个表情（含 [mood:]/[gif:] 记号）的正文同样放大。
        let text = plain ?? ""
        bodyEmojiOnlyEnlarged = Self.isEmojiOnlyBodyText(text)
        let font = effectiveBodyFont
        textView.attributedText = BearyText.inlineAttributedText(from: text, font: font, color: BearyColors.ink, paragraphStyle: bodyParagraphStyle(), dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: inlineGifKeys, gifFirstFrames: gifFirstFrames)
        textView.typingAttributes = [.font: font, .foregroundColor: BearyColors.ink, .paragraphStyle: bodyParagraphStyle()]
        updateCountLabel()
        // 回填后正文 GIF 覆盖层同步（附件重建过，位置要重算）。
        refreshEditorGIFOverlays()
    }

    /// 深浅切换时重建内联熊脸的深浅变体：先转记号再转回图，光标按可见格复位
    /// （组词中不做，免得打断输入法；下次打开编辑器自然是新变体）。
    func refreshInlineMoodImages() {
        guard textView.markedTextRange == nil, headlineField.markedTextRange == nil else {
            // 审计二轮 08：组词期间跳过换色，记待刷新、落字后补执行（见 textViewDidChange）。
            inlineMoodRefreshPending = true
            return
        }
        inlineMoodRefreshPending = false
        // 无内联心情时不重建：重建会把非心情附件（如粘贴进来的图片）
        // 经 inlinePlainText 丢掉，还会把选区压成光标；只有真有熊脸附件
        // 时才需要换深浅变体（动态墨色本身随主题自动解析，无需重建）。
        // GIF 同款守门：首帧到站后也靠这次重建把占位换成首帧（见 didSelectGIF）。
        guard containsInlineMood(textView.attributedText)
            || containsInlineMood(headlineField.attributedText)
            || containsInlineGIF(textView.attributedText)
            || containsInlineGIF(headlineField.attributedText) else { return }
        let bodySelection = textView.selectedRange
        let headlineSelection = headlineField.selectedRange
        setBodyAttributedText(committedContent())
        setHeadlineText(headlineText)
        // 审计二轮 07：选区长度按新文本长度裁定、不写死 0，选中一段文字切主题后仍是选区。
        textView.selectedRange = clampedSelection(bodySelection, in: textView.attributedText.length)
        headlineField.selectedRange = clampedSelection(headlineSelection, in: headlineField.attributedText.length)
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

    /// P1-15：正文取数统一走已落字口径——trimmedContent 即 trim 后的已落字正文，
    /// 以排除 marked 的口径计；空判定、草稿落盘均以它为准。
    func trimmedContent() -> String {
        return committedContent().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 字数：正文不限字（2026-12-08 Li 定去掉 5000 上限），字数圆环与红字
    /// 计数随上限一并去掉；本函数只剩占位显隐。
    func updateCountLabel() {
        placeholderLabel.isHidden = !textView.text.isEmpty
        charRingView.isHidden = true
        charCountLabel.isHidden = true
    }

    func hasUploadingImage() -> Bool {
        for item in imageItems {
            if item.uploading {
                return true
            }
        }
        return false
    }

    /// 未上传完的图片数：key 为空即还没上传完（上传中／失败同计；
    /// 本地文件完整的图已随 localFile 进草稿，见 saveDraftNow 组装处）。
    func unsavedImageCount() -> Int {
        imageItems.filter { $0.key == nil }.count
    }

    /// 发布门：有可发布的图即算有内容——只加图、不打字也能发布（2026-12-11 Li 定去限制）。
    /// 与草稿落盘的空判定同口径（见 saveDraftNow）：已有服务端 key 或本地文件已落盘的图才算；
    /// 连本地文件都没有的内存占位项（仍在读图／编码）不算，免得点发布时中心无图可传。
    func hasPublishableImage() -> Bool {
        for item in imageItems {
            if item.key != nil || item.localFile != nil {
                return true
            }
        }
        return false
    }

    func updatePublishState() {
        // C11：超长时发布钮保持可用（不禁用），点发布时 toast 报当前字数。
        // 2026-11-14（132 真机）：新建态上传中不再禁用发布钮——#1451 口径是点发布
        // 即退编辑器、图片由发布中心在后台续传；“上传中仍禁用”是回归，发布钮
        // 被上传堵住、底部 pill 也永远等不到交接。编辑态保留该门：PUT 直接发
        // uploadedImageKeys()，没传完的图不在 keys 里，发出去会把这张图从日记里
        // 丢掉，故编辑态仍须等传完（或删图）再保存。
        // U13 改真禁用（2026-11-03 Li 定，旧“视觉置灰但可点、点按给‘先写点什么’”口径作废）：
        // 去空白后正文为空且无可发布的图时按钮真禁用；空态下点按无反应、无提示。
        // 2026-12-11（Li 定去限制）：只加图、不打字也能发布——有图即算有内容，
        // 不再只认文字；无图无字仍禁用（见 hasPublishableImage）。
        // 超长时保持可用的口径不动。
        // 补拉在途/失败时禁发：此时 lockedQuote 与图片条尚未回填，PUT 会把原引用
        // 与原图误清掉（lockedQuote 为空即清 quote_id 的口径，见 didTapRemoveQuote
        // 注释）；重试成功后 setupEditContent 末尾重调此处即恢复。
        // B2：关闭进行中时发布钮亦禁用——关闭保存与发布提交不得并发
        //（发布会另起一条 saveDraftNow + 请求链，与关闭保存抢同一篇草稿）。
        // 切到另一账号时冻结（editOriginFrozen，第三轮审计第 5 项），切回原账号即解冻。
        // 编辑态脏门（2026-11-18 Li 定）：内容与原文一致时保存钮置灰不可点，
        // 任一改动即恢复可点；新建态不受此门限制。
        let uploadGate = isEditMode && (hasUploadingImage() || hasVideoUploading())
        let editDirty = !isEditMode || isEditDirtyVsOriginal()
        publishButton.isEnabled = !isPublishing && !isClosing && !isDraftExitSaving && !uploadGate && !editQuoteFetchFailed && !editQuoteFetchInFlight && !editOriginFrozen && (!trimmedContent().isEmpty || hasPublishableImage()) && editDirty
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
        textView.isEditable = !frozen
        headlineField.isEditable = !frozen
        // P1-14：冻结清单补齐全部入口——草稿 pill、引用钮、已选 Chip（写给）、
        // @ 清除、引用卡 ×（含已删行“移除”）；其余入口见下。
        draftPillButton.isEnabled = !frozen
        // 窄屏 5 项之 3：独立行重试钮同属发布冻结清单——在途点重试会与
        // 发布流程并发写同一篇草稿，冻结与工具栏其他入口同口径恢复。
        draftStatusRetryButton.isEnabled = !frozen
        quoteToolButton.isEnabled = !frozen
        quoteCardRemoveButton.isEnabled = !frozen
        quoteDeletedRemoveButton.isEnabled = !frozen
        emoteToolButton.isEnabled = !frozen
        // 底部元信息行定位钮同理补齐（其 handler 本就有 isPublishing 第二道守卫，此处是第一道禁用）。
        headlineClearButton.isEnabled = !frozen
        headlineClearHitButton.isEnabled = !frozen
        locationToolButton.isEnabled = !frozen
        locationMetaButton.isEnabled = !frozen
        imageUndoButton.isEnabled = !frozen
        imageToolButton.isEnabled = !frozen
        templateToolButton.isEnabled = !frozen
        fileToolButton.isEnabled = !frozen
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

    /// 保存中态（E3-4）：标题改“保存中…”+ 左侧 spinner；
    /// 非保存中时恢复纯文字「保存」。按钮本身在保存中保持禁用（防重发）。
    func refreshPublishBusyState() {
        if isPublishing {
            publishButton.setTitle(BearyRepeatedCopy.saving, for: .normal)
            publishButton.setImage(nil, for: .normal)
            publishButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: Self.publishSpinnerTitleInset, bottom: 0, right: 0)
            publishRingView.isHidden = false
            BearyIconMotion.startSpin(on: publishRingView, duration: BearyIconMotion.officialSpinDuration, key: "bearyPublishSpin")
        } else {
            publishButton.setTitle("保存", for: .normal)
            publishButton.setImage(nil, for: .normal)
            publishButton.titleEdgeInsets = .zero
            publishRingView.isHidden = true
            BearyIconMotion.stopSpin(on: publishRingView, key: "bearyPublishSpin")
        }
        // 标题/图标/边距三处每次变化都重算显式宽度（标题只在这里与 buildTopBar 改，
        // 故此处是唯一需要跟进的运行时更新点；updatePublishState 每次都走这里）。
        refreshPublishButtonWidth()
    }

    // MARK: - 内联图片（自定义心情图：自定义选择器里点选插进正文或标题、上传只进库；

    // GIF 与常规图同一 [gif:] 记号，常规图只显首帧静态）

    /// “自定义”组点选：key 已是完整 key（服务端回的 image key），直接插
    /// 进光标处（标题/正文焦点口径：获焦插该框、两框都没焦点按上次焦点框兜底，
    /// 见 insertGIFAttachmentAtCursor）；
    /// GIF 与常规图同一记号，常规图只显首帧静态（见 BearyGIF）。
    func didSelectGIF(_ key: String) {
        guard let rand = BearyGIF.randKey(from: key) else { return }
        prefetchGIFFirstFrame(key: key)
        insertGIFAttachmentAtCursor(key: key, randKey: rand)
    }

    /// 自定义心情图首帧预取（编辑器里只显首帧）：缩略图到站后记缓存，若该图仍在
    /// 文中，重建一次把占位换成首帧（GIF 与常规图同款，缩略图都是 JPEG）。
    func prefetchGIFFirstFrame(key: String) {
        guard let rand = BearyGIF.randKey(from: key), gifFirstFrames[rand] == nil,
              let url = BearyImageURLs.imageURL(key: key, thumb: true) else { return }
        BearyImageLoader.shared.loadImageData(url: url) { [weak self] result in
            guard let self = self, case .success(let data) = result, let image = UIImage(data: data) else { return }
            DispatchQueue.main.async {
                self.gifFirstFrames[rand] = image
                if self.inlineGifKeys.contains(key) { self.refreshInlineMoodImages() }
            }
        }
    }

    /// “自定义”组首格 ＋ 添加格：一次只传一张；上传中时 toast 拦截；自定义
    /// sheet 是已弹出的 VC，等它退场完再弹相册，否则 present 会撞上退场动画。
    /// 表情不占 9 张照片名额（2026-11-20 Li 定），这里不查 9 张上限。
    /// 相册不过滤 GIF（.images 全选，见 handleGIFPickerResults）。
    func didTapUploadGIF() {
        if gifUploadInFlight {
            showToast(message: "图片正在上传")
            return
        }
        let presentPicker = { [weak self] in
            guard let self = self else { return }
            // 置位放在 present 前一刻：present 若未发生，标志不残留，
            // 之后照片 picker 的回调不会误进自定义图片分流。
            self.gifPickerActive = true
            var config = PHPickerConfiguration(photoLibrary: .shared())
            config.filter = .images
            config.selectionLimit = 1
            let picker = PHPickerViewController(configuration: config)
            picker.delegate = self
            self.present(picker, animated: true)
        }
        if let sheet = emotePickerSheet {
            sheet.dismiss(animated: BearyMotion.animated(true), completion: presentPicker)
        } else {
            presentPicker()
        }
    }

    /// PHPicker 回调的自定义心情图片分流（picker 代理开头先判 gifPickerActive）：
    /// picker 自身先 dismiss（自定义 sheet 已在弹相册前退场）；空选/取消直接复位；
    /// 只取第 1 个结果。GIF 上传前逐帧缩到表情尺寸（见 finishGIFUpload）；
    /// 其余图片取注册类型里第一个图片类型标识读原始文件（fetchOriginalFile 同款
    /// 取法），解成 UIImage 后走表情尺寸上传（见 finishImageUpload）。
    func handleGIFPickerResults(picker: PHPickerViewController, results: [PHPickerResult]) {
        picker.dismiss(animated: BearyMotion.animated(true))
        defer { gifPickerActive = false }
        guard let result = results.first else { return }
        let provider = result.itemProvider
        if provider.hasItemConformingToTypeIdentifier(UTType.gif.identifier) {
            provider.loadFileRepresentation(forTypeIdentifier: UTType.gif.identifier) { [weak self] url, error in
                guard let self = self else { return }
                guard error == nil, let url = url, let data = try? Data(contentsOf: url) else {
                    DispatchQueue.main.async { self.showToast(message: "GIF 上传失败，请重试") }
                    return
                }
                DispatchQueue.main.async { self.finishGIFUpload(data: data) }
            }
            return
        }
        // 非 GIF：注册类型里第一个图片类型即原格式（heic/jpeg/png…）；通用
        // public.image 在后，只在没有更具体的标识时才用它（fetchOriginalFile 同款）。
        var typeIdentifier: String?
        for identifier in provider.registeredTypeIdentifiers {
            guard let type = UTType(identifier), type.conforms(to: .image) else { continue }
            if typeIdentifier == nil || type != .image {
                typeIdentifier = identifier
                if type != .image { break }
            }
        }
        guard let typeIdentifier = typeIdentifier else {
            showToast(message: "图片上传失败，请重试")
            return
        }
        provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { [weak self] url, error in
            guard let self = self else { return }
            guard error == nil, let url = url, let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
                DispatchQueue.main.async { self.showToast(message: "图片上传失败，请重试") }
                return
            }
            DispatchQueue.main.async { self.finishImageUpload(image: image) }
        }
    }

    /// GIF 校验＋上传：上传前逐帧缩放到表情尺寸（最长边 240px，动画保留，
    /// 见 BearyGIF.resizedEmojiGIFData），不再原样传 1000px／1MB；
    /// 本地先验 magic/宽高/帧数/1MB（超了直接 toast，不发请求）；缩放后
    /// 仍超 1MB 时回落原数据（长动图极少数情况，不拒传）；服务端 413
    /// 'gif too large' 同样 toast「GIF 不能超过 1MB」；上传成功后记 key、
    /// 插进光标处；库满时服务端仍回 key，GIF 照插、另 toast 提醒删库；
    /// 去重命中（服务端 duplicate）时 toast「已经添加过了」，照插旧 key。
    /// 线程：1MB 字节上限先在主线程预检（只读 count，O(1)）；GIF 结构
    /// 遍历、逐帧缩放、首帧解码、缩略图、两次 Base64 编码全在 imagePrepQueue（照片
    /// 预处理同款后台队列）上做，主线程只更新界面。旧实现在主线程先遍历
    /// GIF 结构再查 1MB、随后首帧解码＋缩略图＋编码，1MB GIF 会卡主线程一拍。
    func finishGIFUpload(data: Data) {
        // 1MB 预检放最前：不用先遍历 GIF 结构。
        if data.count > BearyGIF.maxBytes {
            showToast(message: "GIF 不能超过 1MB")
            return
        }
        // 在途占位先行：后台校验/编码期间再进上传仍按“上传中”拦，与旧实现
        // （主线程同步校验、期间无窗口）同口径；失败分支在主线程复位。
        guard gifUploadInFlight == false else {
            showToast(message: "GIF 正在上传")
            return
        }
        gifUploadInFlight = true
        imagePrepQueue.async { [weak self] in
            guard BearyGIF.isGIFData(data), let info = BearyGIF.info(data), info.w > 0, info.h > 0, info.frames > 0 else {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.gifUploadInFlight = false
                    self.showToast(message: "GIF 上传失败，请重试")
                }
                return
            }
            guard info.w <= BearyGIF.maxSide, info.h <= BearyGIF.maxSide, info.frames <= BearyGIF.maxFrames else {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.gifUploadInFlight = false
                    self.showToast(message: "这个 GIF 加不了")
                }
                return
            }
            // 上传前压成小表情：逐帧缩放到最长边 240px（动画保留）；
            // 缩放失败或压完仍超 1MB 时回落原数据（不拒传、不只传首帧）。
            let resized = BearyGIF.resizedEmojiGIFData(data)
            let payload: (data: Data, w: Int, h: Int)
            if let r = resized, r.data.count <= BearyGIF.maxBytes {
                payload = r
            } else {
                payload = (data, info.w, info.h)
            }
            guard let firstFrame = BearyGIF.firstFrameImage(payload.data) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.gifUploadInFlight = false
                    self.showToast(message: "GIF 上传失败，请重试")
                }
                return
            }
            let thumbData = BearyImagePrep.thumbData(firstFrame)
            // 去重指纹：对压完后的文件算 SHA-256，服务端命中旧 key 时直接
            // 回旧 key + duplicate，不再存一份（只表情路传，照片不传）。
            let fingerprint = BearyGIF.sha256Hex(payload.data)
            let dataUrl = "data:image/gif;base64,\(payload.data.base64EncodedString())"
            let thumbDataUrl = thumbData.map { BearyImagePrep.dataURL($0) }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                BearyAPI.shared.uploadImage(dataUrl: dataUrl, width: payload.w, height: payload.h, thumbDataUrl: thumbDataUrl, fingerprint: fingerprint) { [weak self] result in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.gifUploadInFlight = false
                        switch result {
                        case .success(let response):
                            guard let key = response.key, let rand = BearyGIF.randKey(from: key) else {
                                self.showToast(message: "GIF 上传失败，请重试")
                                return
                            }
                            if response.libraryFull == true {
                                self.showToast(message: "表情库满了，先删掉一些再添加")
                            }
                            if response.duplicate == true {
                                self.showToast(message: NSLocalizedString("composer.custom_emoji.already_added", comment: ""))
                            }
                            self.gifFirstFrames[rand] = firstFrame
                        case .failure(let error):
                            if case .server(let code, _) = error, code == "gif too large" {
                                self.showToast(message: "GIF 不能超过 1MB")
                            } else {
                                self.showToast(message: "GIF 上传失败，请重试")
                            }
                        }
                    }
                }
            }
        }
    }

    /// 常规图片上传（自定义心情的非 GIF 图）：表情尺寸——JPEG 转码
    /// （最长边 240px、q0.85，见 BearyGIF.emojiMaxSide，不再用照片口径
    /// 1600／0.92）、data:image/jpeg;base64、5MB 上限（服务端非 GIF
    /// 上限同值；压完几乎不可能超）；成功后显式调库接口进库（服务端
    /// 只对 GIF 上传自动进库，部署前 add 会 400、静默忽略）；
    /// 去重命中（服务端 duplicate）时 toast「已经添加过了」、不再调 add。
    /// 失败 toast 用图片口径。线程口径与 finishGIFUpload
    /// 同款（编码在 imagePrepQueue，主线程只更新界面）。
    func finishImageUpload(image: UIImage) {
        guard gifUploadInFlight == false else {
            showToast(message: "图片正在上传")
            return
        }
        gifUploadInFlight = true
        imagePrepQueue.async { [weak self] in
            guard let self = self else { return }
            guard let full = BearyImagePrep.jpegData(image, maxSide: BearyGIF.emojiMaxSide, quality: BearyGIF.emojiJPEGQuality),
                  let thumbData = BearyImagePrep.thumbData(image),
                  let firstFrame = UIImage(data: full.data) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.gifUploadInFlight = false
                    self.showToast(message: "图片上传失败，请重试")
                }
                return
            }
            // JPEG 转码后几乎不可能超 5MB；服务端 413 'too large' 同样 toast。
            guard full.data.count <= 5 * 1024 * 1024 else {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.gifUploadInFlight = false
                    self.showToast(message: "图片太大，请换一张")
                }
                return
            }
            // 去重指纹：对压完后的 JPEG 文件算 SHA-256（只表情路传，照片不传）。
            let fingerprint = BearyGIF.sha256Hex(full.data)
            let dataUrl = BearyImagePrep.dataURL(full.data)
            let thumbDataUrl = BearyImagePrep.dataURL(thumbData)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                BearyAPI.shared.uploadImage(dataUrl: dataUrl, width: full.w, height: full.h, thumbDataUrl: thumbDataUrl, fingerprint: fingerprint) { [weak self] result in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.gifUploadInFlight = false
                        switch result {
                        case .success(let response):
                            guard let key = response.key, let rand = BearyGIF.randKey(from: key) else {
                                self.showToast(message: "图片上传失败，请重试")
                                return
                            }
                            if response.duplicate == true {
                                // 指纹已在库里：服务端直接回了旧 key，不再存一份；
                                // 行已存在，不再调 add，toast 后不插旧 key。
                                self.showToast(message: NSLocalizedString("composer.custom_emoji.already_added", comment: ""))
                            } else {
                                // 非 GIF 上传服务端不自动进库：显式调 add；部署前 400
                                // 静默忽略——图只进自定义库，不插进正文。
                                BearyGIFLibrary.add(key: key, fingerprint: fingerprint) { _ in }
                            }
                            self.gifFirstFrames[rand] = firstFrame
                        case .failure(let error):
                            if case .server(let code, _) = error, code == "too large" {
                                self.showToast(message: "图片太大，请换一张")
                            } else {
                                self.showToast(message: "图片上传失败，请重试")
                            }
                        }
                    }
                }
            }
        }
    }

    /// 自定义心情图插进光标处：焦点口径（标题获焦插标题、
    /// 正文获焦插正文、都没焦点按上次焦点兜底、从未获焦插正文末尾；组词先
    /// 提交落字再插）——为避改动工作路径，焦点块照抄一份不重构。
    func insertGIFAttachmentAtCursor(key: String, randKey: String) {
        if inlineGifKeys.contains(key) == false { inlineGifKeys.append(key) }
        let firstFrame = gifFirstFrames[randKey]
        if headlineField.isFirstResponder || lastFocusedComposerInput == .headline {
            if !isEmotePickerOpen, !headlineField.isFirstResponder {
                headlineField.becomeFirstResponder()
                headlineField.selectedRange = NSRange(location: headlineField.attributedText.length, length: 0)
            }
            if headlineField.markedTextRange != nil {
                headlineField.unmarkText()
            }
            insertGIFAttachment(into: headlineField, randKey: randKey, firstFrame: firstFrame, font: headlineFont)
            headlineDidChange()
            return
        }
        if textView.isFirstResponder || lastFocusedComposerInput == .body {
            if !isEmotePickerOpen, !textView.isFirstResponder {
                textView.becomeFirstResponder()
            }
            if textView.markedTextRange != nil {
                textView.unmarkText()
            }
            insertGIFAttachment(into: textView, randKey: randKey, firstFrame: firstFrame, font: bodyFont)
            textViewDidChange(textView)
            return
        }
        if !isEmotePickerOpen {
            textView.becomeFirstResponder()
        }
        textView.selectedRange = NSRange(location: textView.attributedText.length, length: 0)
        insertGIFAttachment(into: textView, randKey: randKey, firstFrame: firstFrame, font: bodyFont)
        textViewDidChange(textView)
    }

    /// 把一个 GIF 附件插进指定 UITextView 的当前选区（有选区则替换选区），
    /// 插完光标落在图后 1 格，并把 typingAttributes 复位回该框的正文字体
    /// （免得图后打字跟了附件字体）。
    func insertGIFAttachment(into textView: UITextView, randKey: String, firstFrame: UIImage?, font: UIFont) {
        guard let attachment = BearyText.inlineGIFAttachment(randKey: randKey, font: font, firstFrame: firstFrame) else { return }
        let range = textView.selectedRange
        let mutable = NSMutableAttributedString(attributedString: textView.attributedText ?? NSAttributedString())
        let safeLocation = min(range.location, mutable.length)
        let safeLength = min(range.length, mutable.length - safeLocation)
        mutable.replaceCharacters(in: NSRange(location: safeLocation, length: safeLength), with: attachment)
        textView.attributedText = mutable
        if textView === headlineField {
            textView.typingAttributes = [.font: headlineFont, .foregroundColor: BearyColors.ink]
        } else {
            textView.typingAttributes = [.font: bodyFont, .foregroundColor: BearyColors.ink, .paragraphStyle: bodyParagraphStyle()]
        }
        textView.selectedRange = NSRange(location: safeLocation + 1, length: 0)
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
    func remainingImageSlots() -> Int {
        Self.maxImages - imageItems.count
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
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        // I6：图片移除改用 icon_close 资产（不再用文字 ×）。
        // D-G16：网页 .thumb-x 22×22、top 4、right 4；原 20/top 2/right -2 改齐，
        // 圆角随尺寸改 11 以保持正圆（裁剪钮不在本项内，不动）。
        removeButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 12), for: .normal)
        removeButton.tintColor = UIColor.white
        removeButton.backgroundColor = BearyColors.scrim
        removeButton.layer.cornerRadius = 11 // beary-lint: allow
        removeButton.layer.masksToBounds = true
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
            removeButton.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            removeButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
            removeButton.widthAnchor.constraint(equalToConstant: 22),
            removeButton.heightAnchor.constraint(equalToConstant: 22),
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
        removeButton.accessibilityLabel = uploading ? "取消上传" : "删除图片"
        return item
    }

    // MARK: - 上传状态（上传中 / 已传 / 失败三态；失败只亮红底重试块，不弹框）


    func markUploading(_ item: ComposerImageItem) {
        item.uploading = true
        item.failed = false
        item.failView.isHidden = true
        item.imageView.isHidden = false
        item.imageView.alpha = 1.0
        item.spinner.startSpinning()
        // F7：新一轮起传即清进度（上一轮残值不带进本轮）；条仍隐藏，
        // 首个上传字节进度回调到达时再亮（见 updateUploadProgress）。
        item.uploadProgressValue = 0
        item.progressView.setProgress(0, animated: false)
        item.progressView.isHidden = true
        // 审计-编辑器详情：上传中 × 即取消入口，VoiceOver 明说。
        item.removeButton.accessibilityLabel = "取消上传"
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
            item.progressView.isHidden = false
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
        item.failView.isHidden = true
        item.imageView.isHidden = false
        item.imageView.alpha = 1.0
        item.spinner.stopSpinning()
        // F7：上传完成即撤行内进度条。
        item.uploadProgressValue = 0
        item.progressView.setProgress(0, animated: false)
        item.progressView.isHidden = true
        item.removeButton.accessibilityLabel = "删除图片"
        refreshAttachmentAccessibilityLabels()
    }

    func markFailed(_ item: ComposerImageItem) {
        item.uploading = false
        item.failed = true
        // B2：与 markUploaded 同口径递增编辑版本，供关闭流程核对
        //（上传失败同样是内容变化；与 B1 合入后失败态进草稿快照，
        // 本支单看时重存一次只是幂等复写，无害）。
        editorEditVersion += 1
        item.failView.isHidden = false
        item.imageView.isHidden = true
        item.spinner.stopSpinning()
        // F7：上传失败即撤行内进度条（只亮红底重试块，不动失败态）。
        item.uploadProgressValue = 0
        item.progressView.setProgress(0, animated: false)
        item.progressView.isHidden = true
        item.removeButton.accessibilityLabel = "删除图片"
        refreshAttachmentAccessibilityLabels()
    }

    /// 无障碍：附件删除钮按条内顺序编号（“删除图片 1”／“取消上传 2”），
    /// 多图时 VoiceOver 不再读出多个同名按钮；增删、撤销恢复、上传态变化
    /// 后都重算，序号始终与条内实际顺序一致，删除行为本身不动。
    func refreshAttachmentAccessibilityLabels() {
        for (index, item) in imageItems.enumerated() {
            item.removeButton.accessibilityLabel = item.uploading ? "取消上传 \(index + 1)" : "删除图片 \(index + 1)"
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
        }
    }

    @objc func didTapImageItem(_ gesture: UITapGestureRecognizer) {
        guard let tappedView = gesture.view else { return }
        for item in imageItems where item.container === tappedView {
            activateImageItem(item)
            return
        }
    }

    /// 图片条激活入口（点按手势与 VoiceOver 双击共用）：失败重试、上传中不动、其余进裁剪。
    func activateImageItem(_ item: ComposerImageItem) {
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
                // C11：点缩略图主体直接进预览/裁剪页（左下角独立裁剪钮已删）；
                // 上传中不进（裁剪源未落定）。
                if item.uploading { return }
                openCropEditorForImageItem(item)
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
                        self.showToast(message: "图片还没加载好，稍后再试")
                    }
                }
            }
        } else if let source = item.imageView.image {
            presentCropEditor(for: item, source: source)
        } else {
            showToast(message: "图片还没加载好，稍后再试")
        }
    }

    func insertImageItem(_ item: ComposerImageItem) {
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
            BearyDraftImageStore.deletePairsIfUnreferencedAsync([name], excludingDraftId: currentDraftId, forAccount: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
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
    func deleteImageItemWithUndo(_ item: ComposerImageItem) {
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
        pendingRemovedImage = PendingRemovedImage(item: item, index: index)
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
        guard let pending = pendingRemovedImage else { return }
        // 满 9 张时不插回：撤销即确认删除，缓冲提交、toast 提示。
        if remainingImageSlots() <= 0 {
            commitPendingRemoval()
            showToast(message: "最多 9 张图片")
            return
        }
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
        pendingUndoTimer?.invalidate()
        pendingUndoTimer = nil
        guard let pending = pendingRemovedImage else {
            refreshImageUndoBar()
            return
        }
        pendingRemovedImage = nil
        if let name = pending.item.localFile {
            // P2-11：删图走后台队列；本篇记录随后由 saveDraftNow 按删除后状态
            // 重写，内存态里该文件已无引用，见 deletePairsIfUnreferencedAsync。
            BearyDraftImageStore.deletePairsIfUnreferencedAsync([name], excludingDraftId: currentDraftId, forAccount: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
        }
        refreshImageUndoBar()
    }

    func refreshImageUndoBar() {
        let visible = pendingRemovedImage != nil
        imageUndoBar.isHidden = !visible
        refreshTransientBarContainer()
    }

    /// 浮层容器显隐：撤销条藏起时容器藏起；出现时淡入＋上滑
    ///（减动效或未进窗口时直设终值；条已不在内容栈，不再改内容高）。
    func refreshTransientBarContainer() {
        guard isViewLoaded else { return }
        let visible = !imageUndoBar.isHidden
        if visible {
            guard transientBarContainer.isHidden || transientBarContainer.alpha < 1 else { return }
            transientBarContainer.layer.removeAllAnimations()
            transientBarContainer.isHidden = false
            if UIAccessibility.isReduceMotionEnabled || transientBarContainer.window == nil {
                transientBarContainer.alpha = 1
                transientBarContainer.transform = .identity
            } else {
                transientBarContainer.alpha = 0
                transientBarContainer.transform = CGAffineTransform(translationX: 0, y: 8)
                UIView.animate(withDuration: BearyMotion.localStateDuration, animations: {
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
                UIView.animate(withDuration: BearyMotion.localStateDuration, animations: {
                    self.transientBarContainer.alpha = 0
                    self.transientBarContainer.transform = CGAffineTransform(translationX: 0, y: 8)
                }, completion: { _ in
                    // 动画期间若又有条要显示，不抢藏。
                    if self.imageUndoBar.isHidden {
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
