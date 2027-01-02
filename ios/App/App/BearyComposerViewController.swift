import UIKit
import AVKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText
import CryptoKit

// ===== beary 原生编辑器（第二阶段 + 主线闭环第一块 + 网页对齐批）=====
// 只负责写日记：正文 + 心情 + 天气 + @ + 引用 + 图片（上限 9 张）。
// 编辑模式复用同一界面：正文/心情/天气/图片/引用/@ 可改，
// 不走新日记草稿流（不读不写 beary_draft_v3、不复用新篇 client_req）。
// iCity：新建默认私密；
// C1 段落顺序：正文 → 已选 Chip 行 → 图片预览 → 状态行 → 引用；
// A3：规则框已移出内容栈，锚在工具栏上方（不随正文滚动，键盘顶起工具栏时跟走）；
// 工具栏贴键盘上方（始终可见，不随正文滚动），心情/天气/@ 改工具栏上方选择条
// （同一时刻只展开一条，点工具栏钮切换、点 Chip 行打开对应条）。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。
// 文案一律中文；深浅色一律用 BearyColors 的动态色（含语义红 red 与图片上深色衬底 scrim）。
// 网络数据一律不用 force unwrap；图片移除只动本地与 key 列表，不调服务端；
// C11：删图无确认，删后 10 秒内可撤销（缓冲提交后才删本地文件，见 deleteImageItemWithUndo）。

/// 64 包反馈修（第 14 项）+ 编辑器批修正：正文段落 lineHeightMultiple=1.7
/// 会把系统 caret 拉到行片段高（约 32pt），比 16pt 字大一圈；64 包的“居中收敛”
/// 仍不对准——TextKit 下 1.7 倍行高的额外高度按比例撑在 ascent/descent 上，
/// 字形基线在行片段内并不居中（基线 = 片段顶 + ascender × 倍数），居中 caret
/// 会比字形偏上约 4pt、底部也够不着字形底。故 caret 改按基线锚定：
/// 高 = ascender − descender，顶 = 基线 − ascender（即片段顶 + ascender × (倍数 − 1)），
/// 宽与 x 不动；选区手柄不走 caretRect，不受影响。倍数优先取编辑器设定的固定值
/// （见 fixedLineHeightMultiple）：光标处属性 lookup 在输入法提交文本上不可靠——
/// 提交文本可能不带段落样式，且 UITextView 会把 typingAttributes 同步成光标处属性，
/// 两路同时失效就会回退到居中旧口径、光标偏上约 4pt（99 包真机实测正是此状）；
/// 未设定固定值时才走光标处 lookup（已填文本取该处属性、空文本取 typingAttributes），
/// 取不到时回退居中旧口径；
/// 字体取 typingAttributes 优先（attributedText 回填后 textView.font 可能取不到，
/// 此时旧守卫会直接返回 32pt 高 caret，正是对不准的另一半原因）。
/// 固定偏上修（本支）：110 门限（super 高 > 行高 × 1.3 才下移）分不清两种
/// super 短矩形——片段顶锚定的短矩形与字形锚定的短矩形高度相近，前者原样
/// 返回即每行固定偏上 ascender × (倍数 − 1)（16pt 字约 11pt，不随行数增长；
/// 真机纠正：此前“逐行变大”的说法不成立）。本支不再用 super 的 y：从光标
/// 所在行同行字符的选区矩形取行片段顶，再按基线公式锚定（顶 = 片段顶 +
/// ascender × (倍数 − 1)，高 = ascender − descender），两种 super 行为下
/// 结果一致；取不到片段时回退 110 门限旧口径。x 与宽仍取 super；
/// isScrollEnabled、倍数、inset、占位与天气 chip 一律不动。
/// 墨水锚定修（本支，132 真机）：#853 公式仍偏上——132 截图量数（原图
/// 1206×2622，3x）：光标 y 771–830px（59px）、同行字形“回来了” y 792–
/// 833px（41px），光标顶比字形顶高 21px（约 7pt）、底比字形底高 3px；
/// 行距约 98px、字形仅 41–44px。按实测反推：#853 公式应得光标 787–
/// 844px，与实测差 13–16px；而系统居中光标（行高盒 32.5pt 内居中
/// 19.1pt）应得约 772–832px，与实测逐像素吻合——即该覆盖未决定实际
/// 光标。且公式本身的几何也不对：它按拉丁度量（SF ascender 15.2pt、
/// descender −3.9pt）定框，但行内字形是 PingFang CJK，字面（ICF）只占
/// 基线上 0.822em、基线下 0.102em（16pt 下墨水高 14.8pt），拉丁框
/// （19.1pt）天生比墨水高一圈、顶高出约 2pt。故本支改按本行真实字形
/// 的墨水框锚定（CTLine image bounds + layoutManager 实测基线，见
/// inkCaretRect），附件 run（心情/GIF 图）不计入墨水；空行复用邻行
/// 墨水几何，全空文档用代表字“永”经 fallback 字体取墨水框；三态
/// （空行/拼音组合/落字）基线一致，光标不跳。另正文 textView 显式走
/// TextKit 1 栈（见 textView 处注释），使 caretRect 覆盖成为实际光标
/// 来源；#853 基线公式保留作取不到墨水框时的回退。
/// 光标高与墨水脱钩、并在墨水框上垂直居中（本支）：墨水锚定后纯数字行墨水仅约 11.3pt、
/// 汉字行约 14.8pt，光标高直接取墨水高则数字行看着短一截（133 截图「111」实测）；
/// 高改取字体度量 ascender − descender（约 19.1pt），顶 = 墨水顶 − (高 − 墨水高)/2，
/// 上下一样长、居中在文字上，各行光标同高、同一顶。
/// 光标顶改按基线锚定（本支，2026-11-27 Li 报“空态光标输入后下移”）：#1978 的
/// 墨水居中只让光标同高，没让光标同顶——墨水框随字形变，小写拉丁（拼音组词态）
/// 墨水顶比汉字低约 5pt，居中后光标顶跟着字形走，空态（代表字“永”）与落字态
/// 差约 1.7pt（带降部的字母约 2.5pt），输入瞬间即见下移；基线在三态一致，改按
/// 基线锚定（顶 = 片段顶 + ascender × (倍数 − 1)，与 #853 公式同值）后空行/
/// 组词/落字同一顶；墨水探针整段删除，占位顶与光标顶同值，空态两者对齐。
final class BearyBodyTextView: UITextView {
    // TextKit measures glyphs only. Reserve just the uncovered portion of
    // the committed sticker extent without changing the editor viewport.
    private var stickerEnd: CGFloat = 0
    private var stickerInset: CGFloat = 0

    override var contentSize: CGSize {
        didSet {
            if stickerEnd > 0 && oldValue.height != contentSize.height {
                updateStickerEnd(stickerEnd)
            }
        }
    }

    func updateStickerEnd(_ end: CGFloat, preserving offset: CGPoint? = nil) {
        guard stickerEnd > 0 || end > 0 else {
            if let offset { contentOffset = offset }
            return
        }
        stickerEnd = end
        let extra = max(0, end - contentSize.height)
        let anchor = offset ?? contentOffset
        if extra != stickerInset {
            var inset = contentInset
            inset.bottom += extra - stickerInset
            stickerInset = extra
            contentInset = inset
        }
        guard !isTracking, !isDragging, !isDecelerating, bounds.height > 0 else { return }
        let low = -adjustedContentInset.top
        let high = max(low, contentSize.height + adjustedContentInset.bottom - bounds.height)
        let target = CGPoint(x: anchor.x, y: min(high, max(low, anchor.y)))
        if contentOffset != target { contentOffset = target }
    }

    lazy var fusion = BearyBodyFusion(view: self)

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { fusion.cancel() }
    }

    override func deleteBackward() {
        if undoManager?.isUndoing != true, undoManager?.isRedoing != true,
           selectedRange.length == 0, let group = fusion.deletion(at: selectedRange.location) {
            selectedRange = group
        }
        super.deleteBackward()
    }

    override func copy(_ sender: Any?) {
        if !fusion.copySelection() { super.copy(sender) }
    }

    override func cut(_ sender: Any?) {
        guard isEditable, markedTextRange == nil, fusion.copySelection() else {
            super.cut(sender)
            return
        }
        deleteBackward()
    }

    /// 正文编辑器恒定的行高倍数，由 Composer 在 buildTextArea 里与 typingAttributes
    /// 用同一个 bodyParagraph 一并设定；本类只用于正文编辑器，倍数恒定。
    var fixedLineHeightMultiple: CGFloat?
    /// 粘贴到无记号图片时 Composer 的回调：TextView 自身不弹 UI，
    /// 由 Composer 在 buildTextArea 里接上，弹 toast 提示。
    var onPasteImageRejected: (() -> Void)?

    /// 粘贴拦截（规范 v28 :172 ＋ v15 §三合成）：贴板只有纯外部图时
    /// 拒绝插入并回调提示（toast「图片请用图片按钮添加」）；其余先让
    /// 系统完成粘贴，再扫描本次插入区间，把无记号附件删掉（同一 undo
    /// 组内，撤销即回到粘贴前，不会把图“撤销回来”），不留到保存时
    /// 再静默丢掉。默认粘贴会把照片／截图当附件插进正文，保存时
    /// inlinePlainText 又把无记号附件直接丢掉（见 BearyText.inlinePlainText），
    /// 用户写完才发现图没了。带 [mood:]/[gif:] 记号的附件
    /// （inlineMoodKeyAttribute／inlineGifKeyAttribute）按原记号还原，不动；
    /// 纯文本粘贴不动。
    /// 记号是挂在附件字符 range 上的自定义属性（BearyInlineMoodKey /
    /// BearyInlineGifKey），过 RTF 会丢，贴板侧验不出记号——故只拦
    /// “只有图”的纯外部图片粘贴：有图、无富文本表示、无文字时才拦；
    /// App 内复制的表情附件（带 flat-RTF，纯文本里含 U+FFFC 附件占位）
    /// 与图文混贴一律放行，插入后仍走扫描处理。
    override func paste(_ sender: Any?) {
        if fusion.pasteSelection() { return }
        if Self.pasteboardHasOnlyUnmarkedImage(UIPasteboard.general) {
            onPasteImageRejected?()
            return
        }
        let start = selectedRange.location
        undoManager?.beginUndoGrouping()
        super.paste(sender)
        let end = selectedRange.location
        if end > start {
            let text = attributedText ?? NSAttributedString()
            let scanEnd = min(end, text.length)
            if scanEnd > start {
                var doomed: [NSRange] = []
                text.enumerateAttribute(.attachment, in: NSRange(location: start, length: scanEnd - start), options: []) { value, range, _ in
                    guard value != nil else { return }
                    let hasMood = text.attribute(BearyText.inlineMoodKeyAttribute, at: range.location, effectiveRange: nil) != nil
                    let hasGif = text.attribute(BearyText.inlineGifKeyAttribute, at: range.location, effectiveRange: nil) != nil
                    if !hasMood && !hasGif { doomed.append(range) }
                }
                if !doomed.isEmpty {
                    // 混贴里的无记号附件删掉时给一句提示，不静默消失
                    // （复用纯图粘贴被拒的同一句 toast 文案）。
                    onPasteImageRejected?()
                    let storage = textStorage
                    storage.beginEditing()
                    for range in doomed.reversed() {
                        storage.deleteCharacters(in: range)
                    }
                    storage.endEditing()
                }
            }
        }
        undoManager?.endUndoGrouping()
    }

    /// 纯外部图片粘贴：贴板有图，且既无 RTF/富文本表示、也无任何文字。
    private static func pasteboardHasOnlyUnmarkedImage(_ board: UIPasteboard) -> Bool {
        guard board.hasImages else { return false }
        if board.contains(pasteboardTypes: ["public.rtf", "com.apple.flat-rtf", "public.rtfd", "com.apple.flat-rtfd"]) { return false }
        if let string = board.string, !string.trimmed.isEmpty { return false }
        return true
    }

    /// 光标行实际渲染字体：优先取光标处 attributedText 的字体属性（粘贴/
    /// 回填后该处字体可能与 typingAttributes 不一致时，以渲染字体为准），
    /// 取不到时回退 typingAttributes，再回退 textView.font。
    private func caretFont(at position: UITextPosition) -> UIFont? {
        let text = attributedText ?? NSAttributedString()
        if text.length > 0 {
            let offset = self.offset(from: beginningOfDocument, to: position)
            let index = min(max(offset - 1, 0), text.length - 1)
            if let lineFont = text.attribute(.font, at: index, effectiveRange: nil) as? UIFont {
                return lineFont
            }
        }
        if let typed = typingAttributes[.font] as? UIFont {
            return typed
        }
        return font
    }

    private func lineHeightMultiple(at position: UITextPosition) -> CGFloat? {
        let offset = self.offset(from: beginningOfDocument, to: position)
        let text = attributedText ?? NSAttributedString()
        if text.length > 0 {
            let index = min(max(offset - 1, 0), text.length - 1)
            if let style = text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle,
               style.lineHeightMultiple > 0 {
                return style.lineHeightMultiple
            }
        }
        if let style = typingAttributes[.paragraphStyle] as? NSParagraphStyle,
           style.lineHeightMultiple > 0 {
            return style.lineHeightMultiple
        }
        return nil
    }

    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        // 打字光标下移修：不再用系统 caret 高度与行高之差守门是否锚定——空行/拼音
        // 组合中系统 caret 约 19pt 时旧守卫不通过、落字后约 32pt 时才通过，落字瞬间
        // 高位→低位切换即光标下掉一截；只要倍数 > 1 就无条件按基线锚定，三态基线一致。
        guard rect.height > 0, let caretFont = caretFont(at: position), caretFont.lineHeight > 0 else { return rect }
        let multiple = fixedLineHeightMultiple ?? lineHeightMultiple(at: position)
        if let multiple = multiple, multiple > 1.0 {
            // 光标顶改按基线锚定，不再按行内墨水框居中（本支）：墨水框随字形变——
            // 小写拉丁墨水顶比汉字低约 5pt（x 高约 8.3pt 对汉字 13.2pt），居中后光标顶
            // 跟着字形走：空态按代表字“永”锚在基线 −15.35pt，拼音组词/小写落字后锚到
            // 基线 −13.7pt 附近，输入瞬间光标下掉约 1.7pt（带降部的字母约 2.5pt），
            // 正是本支报的“空态光标输入后下移”；#1978“居中后各行同一顶”的说法只在墨水
            // 顶相同的行之间成立，跨字形并不成立。基线在三态一致（片段顶 + ascender ×
            // 倍数，132 截图反推验证），按它锚定则空行/组词/落字同一顶，光标不动。
            // 高仍取 ascender − descender（约 19.1pt，#1978 口径），各行同高；
            // 顶 = 基线 − ascender = 片段顶 + ascender × (倍数 − 1)，与占位顶
            // （ascender × (倍数 − 1)，见 buildTextArea）同值，空态光标与占位对齐。
            // 墨水探针（inkCaretRect 等）随本支删除，不再使用。
            let height = caretFont.ascender - caretFont.descender
            guard height > 0 else { return rect }
            if let fragmentTop = currentLineFragmentTop(for: position, caretX: rect.origin.x) {
                rect.origin.y = fragmentTop + caretFont.ascender * (multiple - 1)
                rect.size.height = height
                return rect
            }
            // 取不到行片段时回退 110 门限旧口径（空文档等）。
            if rect.height > caretFont.lineHeight * 1.3 {
                rect.origin.y = rect.origin.y + caretFont.ascender * (multiple - 1)
                rect.size.height = height
                return rect
            }
            return rect
        }
        let centerY = rect.midY
        rect.origin.y = centerY - caretFont.lineHeight / 2
        rect.size.height = caretFont.lineHeight
        return rect
    }

    /// 光标所在行片段顶（textView 坐标系，与 caretRect 同空间）。
    /// 取同行文字字符的选区矩形 origin.y：选区高亮按行片段满高绘制，
    /// 故该 y 即行片段顶，与 super 的 y 取值无关——super 在 TextKit 2 下
    /// 的锚点差异不再影响结果，每行各取各行的片段顶。
    /// 换行边界（前字符与后字符属不同行）时以 super 的 x 判定归属：
    /// x 贴左缘（行首）归后一行，否则归前一行；附件字符、换行符不作
    /// 行内探针；文档末尾换行后，下一行片段顶 = 换行符所在行片段底。
    /// 探不到时返回 nil，调用方回退 110 门限旧口径。
    private func lineFragmentTop(for position: UITextPosition, caretX: CGFloat) -> CGFloat? {
        let text = attributedText ?? NSAttributedString()
        let offset = self.offset(from: beginningOfDocument, to: position)
        guard offset >= 0 else { return nil }
        let nsText = text.string as NSString
        // 单字符选区矩形；附件字符不作探针（其矩形是图高、不是行片段）。
        func selectionRect(ofCharAt index: Int) -> CGRect? {
            guard index >= 0, index < text.length else { return nil }
            if nsText.character(at: index) == 0xFFFC { return nil }
            if text.attribute(.attachment, at: index, effectiveRange: nil) != nil { return nil }
            guard let start = self.position(from: beginningOfDocument, offset: index),
                  let end = self.position(from: beginningOfDocument, offset: index + 1),
                  let range = self.textRange(from: start, to: end),
                  let first = selectionRects(for: range).first,
                  first.rect.height > 0 else { return nil }
            return first.rect
        }
        let prevIsNewline = offset > 0 && offset - 1 < text.length && nsText.character(at: offset - 1) == 0x000A
        let prevRect = offset > 0 ? selectionRect(ofCharAt: offset - 1) : nil
        let nextRect = offset < text.length ? selectionRect(ofCharAt: offset) : nil
        // 换行符属前一行，不作行内探针。
        let prevTop = prevIsNewline ? nil : prevRect?.origin.y
        let nextTop = nextRect?.origin.y
        if let prevTop = prevTop, let nextTop = nextTop {
            if abs(prevTop - nextTop) < 0.5 { return prevTop }
            return caretX <= textContainerInset.left + 2 ? nextTop : prevTop
        }
        if let prevTop = prevTop { return prevTop }
        if let nextTop = nextTop { return nextTop }
        if prevIsNewline, let prevRect = prevRect { return prevRect.origin.y + prevRect.height }
        return nil
    }

    /// 当前行片段顶（textView 坐标系）：有字行走 lineFragmentTop 的选区探针；
    /// 全空文档无字符可探针，走 extra 行片段顶（容器坐标，需加 inset.top 换算
    /// 成 textView 坐标；lineFragmentTop 给的已是 textView 坐标，不再加）。
    private func currentLineFragmentTop(for position: UITextPosition, caretX: CGFloat) -> CGFloat? {
        if let top = lineFragmentTop(for: position, caretX: caretX) { return top }
        if layoutManager.numberOfGlyphs == 0 {
            return layoutManager.extraLineFragmentRect.origin.y + textContainerInset.top
        }
        return nil
    }

}

final class BearyComposerViewController: UIViewController, UITextViewDelegate, PHPickerViewControllerDelegate, UIGestureRecognizerDelegate, UIDocumentPickerDelegate, UINavigationControllerDelegate {

    /// 硬件键盘：⌘↩ 保存（保存钮禁用时不触发，与点按同门）、
    /// Esc 关闭并存草稿（走 didTapCancel 原流程）、⌘Z 撤销。
    /// 三条都带 discoverabilityTitle，长按 ⌘ 的快捷键提示里可发现。
    override var keyCommands: [UIKeyCommand]? {
        if toolbarEditor != nil { return [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelWithKeyboardShortcut))] }
        return [
            UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(saveWithKeyboardShortcut),
                         discoverabilityTitle: NSLocalizedString("books.save", comment: "")),
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelWithKeyboardShortcut),
                         discoverabilityTitle: NSLocalizedString("composer.keyboard.close_save_draft", comment: "")),
            UIKeyCommand(input: "z", modifierFlags: .command, action: #selector(undoWithKeyboardShortcut),
                         discoverabilityTitle: NSLocalizedString("common.undo", comment: "")),
            UIKeyCommand(input: "z", modifierFlags: [.command, .shift], action: #selector(redoWithKeyboardShortcut),
                         discoverabilityTitle: NSLocalizedString("common.redo", comment: "")),
        ]
    }

    @objc private func saveWithKeyboardShortcut() {
        guard publishButton.isEnabled else { return }
        didTapPublish()
    }

    /// Esc：与点返回钮同路（新建存草稿、编辑走丢弃确认、引用面板开着只退面板）。
    @objc private func cancelWithKeyboardShortcut() {
        if let toolbarEditor { toolbarEditor.abort(); return }
        _ = didTapCancel()
    }

    /// ⌘Z：撤销当前输入框的编辑（标题/正文谁聚焦撤谁；都没聚焦撤编辑器级）。
    @objc private func undoWithKeyboardShortcut() {
        if headlineField.isFirstResponder {
            headlineField.undoManager?.undo()
        } else if textView.isFirstResponder {
            textView.undoManager?.undo()
        } else {
            undoManager?.undo()
        }
    }

    /// ⌘Shift+Z：重做，与撤销同路由（谁聚焦重做谁）。
    @objc private func redoWithKeyboardShortcut() {
        if headlineField.isFirstResponder {
            headlineField.undoManager?.redo()
        } else if textView.isFirstResponder {
            textView.undoManager?.redo()
        } else {
            undoManager?.redo()
        }
    }

    // MARK: - 公开接口


    /// 发布成功，传新日记 id＋本次发布的代次（容器开编辑器时发的
    /// publishToken，中心原样回传；容器凭它判断回调是否仍是最新发布）。
    var onPublished: ((String, UUID) -> Void)?
    /// 本次发布的代次：容器每次开编辑器发一个，交接时带进发布任务；
    /// 未走容器入口时为编辑器自带的默认值，成功回调会被容器判为过期。
    var publishToken = UUID()
    /// 编辑保存成功：传更新后的完整 Entry（内容/图片/心情/天气/引用均为编辑器终态，
    /// 引用已清时 quoteId 与 quote 均为 nil）。调用方据此定向刷新各面（不整表刷新）。
    var onUpdated: ((Entry) -> Void)?
    /// 关闭编辑器（保留草稿或丢弃后均走这里；编辑模式取消也走这里，不删原日记）。
    var onCancelled: (() -> Void)?
    /// 发布时未登录走这里，不发请求。
    var onRequireLogin: (() -> Void)?
    /// 第 25 轮 18 项：发布失败“打开草稿重试”入口——编辑器已退场时由容器
    /// 打开草稿箱；由容器在建编辑器时接线，交接时传给发布中心。
    var onOpenDraft: (() -> Void)?
    /// 两栏右栏内嵌时的关闭路由（2026-12-18）：非 nil 表示本页是
    /// 容器 child 而非 modal，全部 dismiss 改走容器摘除右栏；
    /// modal 呈现时为 nil，dismiss 走系统原路。取消/保存流程本身
    /// （存草稿、清临时文件）仍先走完，才经 onCancelled/onUpdated
    /// 等回调走到 dismiss，本路由只换最后的关页动作。
    var onCloseRequest: (() -> Void)?

    /// Only the admitted detail → editor sheet pair installs this hook. Its
    /// return value confirms that the editor itself, not a child modal, closed.
    var onDetailPaperSheetDidClose: (() -> Bool)?
    // Purely visual, one-shot receipt for the actual Today composer sheet exit.
    var onTodayFirstPaperSheetClosed: ((Bool) -> Void)?
    var todayPaperMotion: BearyTodayPaperMotion?

    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        // 先收键盘再关页面（Li 2026-12-21 定 A）：键盘还立着时
        // 先 endEditing，等键盘动画落定再走原关页动作，页面与
        // 键盘不一起退场打架。草稿保存／发布快照在此之前已
        // 完成（onCancelled 在保存成功后才调），延迟不丢内容。
        dismissKeyboardThenClose({ [weak self] in
            guard let self else { completion?(); return }
            self.performDismiss(animated: flag, completion: completion)
        }, coalescedCompletion: completion)
    }

    /// 原关页动作（非覆写）：super 不能写在显式 self 闭包内，
    /// 先收键盘的延迟闭包统一经这里落关页，不再嵌 super。
    func performDismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        if let onCloseRequest = onCloseRequest {
            onCloseRequest()
            completion?()
        } else {
            super.dismiss(animated: flag) {
                if let didClose = self.onDetailPaperSheetDidClose {
                    self.onDetailPaperSheetDidClose = nil
                    // Child dismissal is not the editor exit; keep the hook.
                    if !didClose() { self.onDetailPaperSheetDidClose = didClose }
                }
                completion?()
                SceneDelegate.composerClosedForLanguageRefresh()
            }
        }
    }

    /// 关页统一入口：键盘可见且非减动效时先收键盘、延迟一个
    /// 键盘动画时长再执行 close；否则直关。已排队时关页动作
    /// 只执行首个（防重复关），后到 dismiss 的 completion
    /// 合并到首个关页后回调，不被吞。
    func dismissKeyboardThenClose(
        _ close: @escaping () -> Void,
        coalescedCompletion: (() -> Void)? = nil
    ) {
        // 先查排队再查键盘：排队期间键盘已收时后到 dismiss
        // 也只合并 completion，不绕过排队重复关页。
        if closeAfterKeyboardScheduled {
            if let coalescedCompletion {
                closeAfterKeyboardCompletions.append(coalescedCompletion)
            }
            return
        }
        guard keyboardVisible, currentKeyboardHeight > 0,
              !UIAccessibility.isReduceMotionEnabled else {
            close()
            return
        }
        retireRealtimeEditor()
        stopWeatherIntro()
        closeAfterKeyboardScheduled = true
        view.endEditing(true)
        let delay = min(max(lastKeyboardAnimationDuration, 0.1), 0.5)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            // close 执行期间标志保持置位：close 内嵌套 dismiss
            // 只合并 completion，不重复关、不二次排队；执行完
            // 再清标志与合并表并回调。
            close()
            let completions = self?.closeAfterKeyboardCompletions ?? []
            self?.closeAfterKeyboardCompletions = []
            self?.closeAfterKeyboardScheduled = false
            completions.forEach { $0() }
        }
    }

    // MARK: - 编辑模式


    /// 非 nil 即编辑模式：回填正文/心情/天气/图片/@；引用可改可删。
    var editingEntry: Entry? {
        willSet {
            if newValue?.id != editingEntry?.id || newValue?.isContentVisible != editingEntry?.isContentVisible
                || newValue?.isDeviceOnly != editingEntry?.isDeviceOnly {
                stopWeatherIntro()
                realtimeContextChanged()
            }
        }
    }
    /// Captured when the editor is constructed, never renewed by a late save.
    let editDocumentClearTicket = BearyLocalClearDurableState.captureLocalMutation()
    var editDocumentRetiredByClear = false
    var editDocumentCloseRequested = false

    var editDocumentClearIsCurrent: Bool {
        BearyLocalClearDurableState.acceptsLocalMutation(editDocumentClearTicket)
    }

    /// Only actual local clear retires an edit. Ordinary resync/auth changes
    /// retain the existing account-freeze path. No discard cleanup on retirement.
    @objc func retireClearedEditDocument() {
        guard !editDocumentClearIsCurrent else { return }
        if !editDocumentRetiredByClear {
            invalidateLightInteractions()
            retireRealtimeEditor()
            editDocumentRetiredByClear = true
            editSaveGeneration += 1
            editVoiceMarkerReceipt = nil
            editAttachmentRemovalReceipt = nil
            publishGeneration &+= 1
            draftDocumentIdentity.replace()
            attachmentImportBatch = nil
            videoPickGeneration &+= 1
            voiceSuccessToken &+= 1
            transcriptRowView.clear()
            cameraPreviewScope = nil
            cameraPickerIdentity = nil
            // The recorder observes the shared clear-start event itself. Do
            // not call cancel() here, which is a user-requested file deletion.
            for item in imageItems { cancelUpload(for: item) }
            if let videoItem { cancelVideoUpload(for: videoItem) }
            invalidateVideoPreview()
            draftTimer?.invalidate()
            draftTimer = nil
            draftFlight = nil
            pendingUndoTimer?.invalidate()
            pendingUndoTimer = nil
            pendingRemovedImage = nil
            pendingRemovedVoice = nil
            pendingRemovedAttachment = nil
            retireCheckpointPrompt()
            metadataRetired = true
            invalidateMetadataRequests()
            isClosing = true
            isPublishing = false
        }
        // Dismissal itself does not submit or delete any user files.
        if viewIfLoaded?.window != nil, !editDocumentCloseRequested, !isBeingDismissed {
            editDocumentCloseRequested = true
            if let presentedViewController {
                presentedViewController.dismiss(animated: false) { [weak self] in
                    self?.dismiss(animated: false)
                }
            } else {
                dismiss(animated: false)
            }
        }
    }
    /// 编辑基线：打开编辑器时条目的 updated_at（毫秒）；本地
    /// 保存成功后以新值刷新（媒体迁移片4 起保存不走服务端，
    /// 不再作冲突比对，仅留作同会话再保存的基线记录）。
    var editBaselineUpdatedAt: Int?
    // Keep the original checkpoint authority across recovery, even if the diary has changed.
    var recoveredEditSourceStamp: String?
    var recoveredEditSourceUnproven = false
    var pendingEditPrimaryStamp: String?
    var editConflictCopyRequested = false
    /// 编辑保存代次（媒体迁移片4）：每次保存 +1，异步组装／
    /// 上传／落盘回调只认本代次，超时看门狗与重入不串单。
    var editSaveGeneration = 0
    // The first marker identity survives a partial save; a retry must not
    // adopt an unrelated replacement marker under the original clear ticket.
    var editVoiceMarkerReceipt: BearyEditorVoiceMarkerReceipt?
    var editAttachmentRemovalReceipt: (entryId: String, original: [BearyDiaryAttachment],
                                       current: [BearyDiaryAttachment], removed: [BearyDiaryAttachment])?
    let editAttachmentEffects = BearyDiaryAttachmentStore.EditAttachmentEffects()
    /// 用户亲手清掉编辑引用（媒体迁移片4）：本地篇保存时
    /// lockedQuote 为空分不清「引用体没补拉」与「用户清了」，
    /// 靠本旗标区分，后者不复活原 quoteId。
    var editQuoteClearedByUser = false
    var isEditMode: Bool { editingEntry != nil }
    /// 实时编辑会话（轻版，排 154 之后）：上锁/暗格不启动。
    private let realtimeOrigin = BearyHandoffDraftTarget.current(draftId: "")
    private(set) var realtimePresentation = UUID()
    private(set) var realtimeSession: BearyRealtimeEditorSession?
    var realtimeDraftBox: UUID?
    var pendingRealtime: BearyRealtimeDelivery?
    private(set) var deferredRealtimeStart: UUID?
    var realtimeBanner: UILabel?
    var applyingRemoteText = false
    /// 程序化整篇改文的延后队列（Writing Tools 会话中／组词中不整篇
    /// 替换，见 BearyComposerText.flushDeferredProgrammaticBodyEdits）：
    /// 远端只留本连接的待合并通知，删标签累积，字号／行高刷新记待办。
    var pendingRemovedHashTags: [String] = []
    var bodyFontRefreshPending = false
    var bodyLineHeightRefreshPending = false
    /// 快照恢复进编辑器：详情快照预览点「恢复到编辑器」时由容器置入；
    /// setupEditContent 首次回填后以快照文字（标题＋正文）覆盖回填，
    /// 原文仍以 editingEntry 为准——脏检查据此认作已改动，保存走正常 PUT
    /// （服务端保存前自动把恢复前版本存为快照），手动保存才落盘。
    var restoredSnapshotText: (title: String?, content: String)?

    init() {
        super.init(nibName: nil, bundle: nil)
    }

    init(entry: Entry) {
        self.editingEntry = entry
        self.editBaselineUpdatedAt = entry.updatedAt
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 天气顺序：与 BearyText.weatherNames 字面顺序一致（勿用字典 keys 排序，会打乱顺序）。
    let weatherOrder: [String] = [
        "sun", "cloud", "cloudy", "rain", "snow", "fog", "thunder", "wind",
    ]

    /// 引用 lite 卡状态：展示用字段（作者/头像/图片/是否公开供 lite 卡用），不存整条 Entry。
    /// imgDims 只供 lite 卡图片条按原图比例定宽（面板选篇时取 Entry.imgDims；编辑锁定
    /// 的 Quote 结构本身无尺寸字段，故为 nil，走 118 兜底宽，不另发明尺寸来源）。
    struct SelectedQuote {
        let entryId: String
        let content: String
        let createdAt: Int?
        let authorName: String?
        let authorAvatar: String?
        /// 引用规则简化门禁：来源作者判定用（is_mine 优先，其次 author_id 比对；
        /// 草稿还原时两者皆无则按他人处理，绝不挂一并公开项）。
        let authorId: Int?
        let isMine: Bool?
        /// 引用规则简化来源行：来源作者 handle（面板选篇取 Entry.authorHandle、
        /// 编辑锁定取 Quote.authorHandle；草稿还原时无则 nil，来源行不编造）。
        let authorHandle: String?
        let images: [String]
        /// 补缺 P3-41：此处存来源的公开态（isPublic 原值）；
        /// 新选与恢复校验以 isPublic 写入；编辑态锁定同样走公开态。
        let isPublic: Bool?
        /// 审计 2026-11-02 第十节：来源可见性三档（草稿往返保留）。
        let visibility: String?
        /// iCity：旧送达时间字段已废（面板选篇行不再挂 pill）；保留字段仅作解码兼容。
        let publishAt: Int?
        let imgDims: [String: [Int]]?
        /// 已删态：原日记已删时只剩 id，恢复时不按正常 lite 卡显示，见 refreshQuoteSection。
        /// 发布时已删引用不传 quoteId（服务端会拒），只作展示态保留到用户清除或发布。
        let isDeleted: Bool
        /// B6 暂时看不到态：回包占位/明确无权限时只剩 id，不按正常 lite 卡显示，
        /// 见 refreshQuoteSection；下次恢复重新校验，可恢复（不落盘标记）。
        let isUnavailable: Bool
        /// 审计 26-2 恢复占位态：草稿快照未验权前不渲染旧正文/缩略图，
        /// refreshQuoteSection 只露“暂时看不到”占位行；验权通过后由
        /// applyRestoredQuoteVerified 换成服务端回包（不带本标记），终态
        /// （已删/无权限）同样换掉本标记。只控显示，不清快照数据。
        let isPendingVerification: Bool

        /// 修红（#632 合入后 CI 红）：合成逐成员 init 只含 13 个无默认值字段，
        /// 不含带默认值的 visibility/isUnavailable，故 #632 新增的
        /// 5 处 15 参构造编译不过；此处显式 init 把三字段放末尾并给默认值，新旧
        /// 6 处构造全兼容。
        init(entryId: String, content: String, createdAt: Int?, authorName: String?, authorAvatar: String?, authorId: Int?, isMine: Bool?, authorHandle: String?, images: [String], isPublic: Bool?, publishAt: Int?, imgDims: [String: [Int]]?, isDeleted: Bool, visibility: String? = nil, isUnavailable: Bool = false, isPendingVerification: Bool = false) {
            self.entryId = entryId
            self.content = content
            self.createdAt = createdAt
            self.authorName = authorName
            self.authorAvatar = authorAvatar
            self.authorId = authorId
            self.isMine = isMine
            self.authorHandle = authorHandle
            self.images = images
            self.isPublic = isPublic
            self.visibility = visibility
            self.publishAt = publishAt
            self.imgDims = imgDims
            self.isDeleted = isDeleted
            self.isUnavailable = isUnavailable
            self.isPendingVerification = isPendingVerification
        }
    }

    // MARK: - 状态

    static let maxImages = 9


    /// 标签完整版（2026-11-18）：本篇选中的标签列（原序保留）；编辑回填、
    /// 草稿保存/恢复、检查点保存/恢复、发布快照均走本字段。
    var selectedTags: [String] = [] {
        didSet { editorEditVersion += 1 }
    }
    /// 编辑原篇的标签列（首次回填时拍定；PUT 只在 selectedTags 与它不同时发 tags）。
    var originalTags: [String] = []
    /// 插入式图片的上次焦点框：点选表情钮/弹出框选项时焦点可能已被
    /// 拾取动作带走，单靠 isFirstResponder 会误判；本字段记最后一次
    /// 获焦的框（标题/正文），兜底时仍插到上次光标所在的框。
    enum ComposerInput { case headline, body }
    var lastFocusedComposerInput: ComposerInput?
    var selectedWeather: String? {
        didSet {
            editorEditVersion += 1
            guard !applyingPickedWeather, selectedWeather != oldValue else { return }
            // 初次显示前可以等布局，离开后迟到的回填只更新元数据。
            requestWeatherIntro()
        }
    }
    private let weatherIntro = BearyComposerWeatherIntro()
    private let weatherLoader = BearyComposerWeatherIntro.Loader()
    private var weatherPickerTicket: UUID?
    // 选单退场、等键盘、解码和播放必须属于同一份文档及会话。
    private var weatherIntroContext: (scope: MetadataScope, hadDraft: Bool)?
    // 键盘布局只看贴底高度，天气还需避开悬浮键盘。仅保存屏幕坐标，不干预布局。
    var weatherKeyboardScreenFrame: CGRect? {
        didSet { checkWeatherViewport() }
    }
    private var applyingPickedWeather = false
    private var weatherIntroDelay: Task<Void, Never>?
    private var weatherIntroVisible = false
    private var weatherIntroObservers: [NSObjectProtocol] = []
    /// 天气气温（摄氏度整数）：自动填后才有值；无天气类型时为空。
    var selectedTemperature: Int? {
        didSet { editorEditVersion += 1 }
    }
    /// 当地天气取数代次：选新地点/切草稿/重置空白时旧回包过期作废，不覆盖
    /// 新一次的结果；再选地点会重新取数（代次再 +1）。
    var weatherFetchGeneration = 0
    var locationFetchGeneration = 0
    var metadataPickerGeneration = 0
    var metadataFreshDocumentOwner: BearyBookmarkProjection.Owner?
    var metadataRetired = false
    var weatherUserDecided = false
    var locationUserDecided = false
    struct MetadataScope: Equatable {
        let document: Int
        let owner: BearyBookmarkProjection.Owner
        let diaryDay: String
        let today: String
        let timeZone: String
    }
    var weatherRetryScope: MetadataScope?
    struct WeatherCoordinates: Equatable {
        let latitude: Double
        let longitude: Double
    }
    /// In-memory provenance of an automatic weather sample. Legacy draft
    /// metadata keeps its recorded auto/manual flag, not an invented source.
    var automaticWeatherCoordinates: WeatherCoordinates?
    /// Only for the two ambient GPS callbacks. A nil timestamp means pending.
    var ambientWeather: (scope: MetadataScope, generation: Int, coordinates: WeatherCoordinates, fetchedAt: Date?)?
    /// A retry owns its existing document/generation and weather request cell.
    /// Cleared with weather invalidation or its own accepted completion.
    var manualWeatherRetry: (scope: MetadataScope, generation: Int, coordinates: WeatherCoordinates)?
    /// 选地点天气取数进行中：自动填天气不抢代次（见 autoFillWeatherIfNeeded）。
    var pickedLocationWeatherFetchInFlight = false
    /// 新篇自动填位置进行中：天气自动填回落让路，等位置落定后再取天气。
    var autoLocationFillInFlight = false
    /// 新篇自动填位置本编辑器只试一次（失败后不再反复发 GPS 请求）。
    var autoLocationFillAttempted = false
    /// 天气取数失败后 chip 的重试态：有坐标可重取时才亮（无坐标的 IP 回落
    /// 失败保持静默，见 noteWeatherFetchFailed）。
    /// 当前天气／地点是否为本会话自动填入（手动选／已存值不算）：
    /// 改到非今天时只清自动值，手动值保留（专家审计 07 主要 2）。
    var weatherIsAutoFilled = false
    var locationIsAutoFilled = false
    var weatherRetryAvailable = false
    /// 重试用的坐标（已选地点，或逆地理编码失败后的 GPS 坐标）。
    enum WeatherSource { case ambientGPS, pickedLocation, ip }
    typealias WeatherRetryCoordinates = (latitude: Double, longitude: Double, source: WeatherSource)
    var weatherRetryCoordinates: WeatherRetryCoordinates?
    /// 天气取数中占位 chip 是否显示（2026-12-14 天气三态：取数中弱占位、
    /// 约 3 秒未回收起，见 beginWeatherPlaceholder）。
    var weatherPlaceholderVisible = false
    /// 占位收起的延迟任务（代次守卫防串代，见 beginWeatherPlaceholder）。
    var weatherPlaceholderWorkItem: DispatchWorkItem?
    /// 天气代码认不出时只展示的气温（不写 selectedWeather/selectedTemperature，
    /// 防旧类型配新气温存进草稿；保存后不落库，重进按已存天气走）。
    var weatherDisplayOnlyTemperature: Int?
    /// 大致位置提示每编辑器只弹一次（见 viewDidLoad 挂的 onReducedAccuracy）。
    var didShowReducedAccuracyNotice = false
    /// 批 E 编辑器位置：已确认的位置（两段文本＋经纬度，2026-11-14 Li 定改存经纬度）。
    /// nil = 未定位；选地点面板里点 × 清除，失败不改本值（已确认过的位置
    /// 不被失败清掉；从未确认过时底部元信息行即隐藏 = 未定位态）。
    var selectedLocation: DiaryLocation? {
        didSet { editorEditVersion += 1 }
    }
    /// 批 E 编辑态原位置快照（setupEditContent 首次回填时记下）：PUT 时与终态比对，
    /// 未动省略、改选发新值、清除发显式 null；新建模式恒为 nil。
    var originalLocation: DiaryLocation?
    /// 新建模式的引用（编辑模式不用它，引用锁定，见 lockedQuote）。
    var selectedQuote: SelectedQuote? {
        didSet { editorEditVersion += 1 }
    }
    /// 编辑模式的引用：初始为原值，可改可删（网页 PUT 同款：body 带新 quote_id；
    /// 删为空时 updateEntry 省略 quote_id，服务端按 null 写，旧引用即清掉）。
    var lockedQuote: SelectedQuote?
    /// 引用规则简化存量提示：本编辑器实例内只弹一次；setupEditContent 时若尚未
    /// appear 则先挂起（viewDidAppear 里补弹），补拉回填后已 appear 则当场弹。
    var composerDidAppear = false
    /// 编辑回填补拉单篇只做一次（quote 体缺失时）：避免已删引用（gone 只有 id、无正文）
    /// 补拉后仍无正文时反复请求。
    var editQuoteFetchAttempted = false
    /// 编辑回填补拉失败态：true 时编辑器留在页上、引用区露“加载失败 + 重试”行，
    /// 保存钮禁用（此时 lockedQuote 与图片条尚未回填，PUT 会误清原引用与原图，
    /// 故禁发）；点重试重新补拉，成功后清掉并走正常回填。失败不再关编辑器。
    var editQuoteFetchFailed = false
    /// 编辑回填补拉在途态：true 时引用区失败行暂隐（防重复点重试）、保存钮同样
    /// 禁用（回填未完成时 PUT 同样会误清原引用与原图）；成功或失败回落时清掉。
    var editQuoteFetchInFlight = false
    /// 检查点引用换篇恢复失败后待重试的被引篇 id（restoreCheckpointQuote
    /// 失败时记下，成功时清掉；用户手动改引用时清掉并连同 editQuoteFetchFailed
    /// 一并复位，防重试拉回已放弃的旧篇）。didTapRetryEditQuoteFetch 凭它
    /// 区分两种失败：有值 → 重拉检查点引用；为空 → 重拉被编日记补引用体。
    var pendingCheckpointQuoteId: String?
    /// C11：删图撤销缓冲（单槽，只留最近一次删除）：项本身不改字段（key/localFile/
    /// uploading/failed 原样保留），本地文件在提交前不删；10 秒内点撤销即按原位恢复。
    struct PendingRemovedImage {
        let item: ComposerImageItem
        let index: Int
        let referenceScope: BearyPickerPreviewScope?
    }
    var imageDrop: BearyImageDrop?
    var pendingRemovedImage: PendingRemovedImage?
    /// 删语音/文件复用图片 10 秒撤销条（单槽互斥：新删除顶掉旧缓冲先提交）。
    /// 语音项原样保留（文件提交前不删）；文件记原位与是否原篇附件。
    var pendingRemovedVoice: ComposerVoiceItem?
    struct PendingRemovedAttachment {
        let item: BearyDiaryAttachment
        let index: Int
        let wasOriginal: Bool
        let wasUnavailableOrdinaryDraftReference: Bool
        let owner: BearyBookmarkProjection.Owner
        let document: Int
        let accountId: Int?
    }
    var pendingRemovedAttachment: PendingRemovedAttachment?
    // Only one admitted picker import can own this editor document.
    var attachmentImportBatch: UUID?
    let attachmentImportQueue = DispatchQueue(label: "beary.composer.filePrep", qos: .userInitiated)
    var pendingUndoTimer: Timer?
    /// C11：撤销保留时长（秒）。到期未撤销即彻底删除：本地文件删除、key 丢弃（不调
    /// 服务端，与旧直接删除同款孤 key 口径），撤销入口随之消失。
    static let imageUndoSeconds: TimeInterval = 10
    /// 草稿 pill 的 present 在途标记（与 presentedViewController 守卫并用，防连点叠页）。
    var isDraftBoxPresenting = false
    /// 图片编码走的后台串行队列（主线程只更新 UI）。
    /// 草稿整库读写不另起队列：一律走 BearyDraftStore.ioQueue（与草稿箱的
    /// saveAsync/deleteAsync 同一串行队列），旧读回写不再跨队列交错、不会把已删
    /// 草稿复活；写盘本身已是原子替换。
    let imagePrepQueue = DispatchQueue(label: "beary.composer.imagePrep", qos: .userInitiated)
    /// R22-#6：上传状态统一同步边界。uploadGeneration / uploadAccountId /
    /// uploadTask 的一切读写都走这把锁：主线程取消与后台队列递增不再各改
    /// 各的；编码完成后的起传门控（校验 + 建任务）在同一把锁内原子完成，
    /// 取消无法插进校验与建任务之间。锁内只做整数校验与任务创建，不调用
    /// 任何会回主线程或重入本锁的代码；authAccountId 的读（authStateQueue
    /// 的 sync）不回调编辑器，无死锁环。
    let uploadStateLock = NSLock()

    /// 发起一次上传：发新令牌（代次 +1）并绑定当前鉴权账号，返回发起时
    /// 捕获的（代次，账号）。调用方把令牌带进编码闭包，编码完成后传给
    /// uploadPrepared 作起传门控；令牌在编码期间被取消作废即不起传。
    func issueUploadToken(for item: ComposerImageItem) -> (generation: Int, accountId: Int?) {
        let accountId = BearyAPI.shared.authAccountId
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        item.uploadGeneration += 1
        item.uploadAccountId = accountId
        return (item.uploadGeneration, accountId)
    }

    /// 锁内读当代次（回包认领用）。
    func lockedUploadGeneration(of item: ComposerImageItem) -> Int {
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        return item.uploadGeneration
    }

    /// 锁内清任务句柄（回包认领后）。
    func lockedClearUploadTask(of item: ComposerImageItem) {
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        item.uploadTask = nil
    }
    var draftClientReq: String? {
        willSet { if newValue != draftClientReq { realtimeContextChanged() } }
        didSet { if oldValue != draftClientReq { invalidateHandoffDonation(clearProof: true) } }
    }
    /// 日记时区（2026-11-21 v21 §二，17:02 Li 改）：创建草稿时的设备时区 IANA 标识，
    /// 草稿创建时取一次、之后全程复用（与 clientReq/draftId 同款“创建时生成”口径）；
    /// 从箱内/恢复打开时取草稿存下的值，无记录的旧草稿为 nil、发布时取设备时区回落。
    var draftTimeZoneName: String?
    /// Explicit minute in the diary time zone. Same-day edits leave the day-move intent untouched.
    var selectedDiaryInstantMs: Int? {
        didSet {
            if oldValue != selectedDiaryInstantMs {
                editorEditVersion += 1
                stopWeatherIntro()
            }
        }
    }
    /// 用户在编辑器里选定的日记日期（yyyy-MM-dd，按日记时区计日）；
    /// nil＝未改（新建按发布当天、编辑按原篇日期）。随草稿／编辑
    /// 检查点落盘，保存时据此归档（见 currentDiaryDateKey）。
    var selectedDiaryDate: String? {
        didSet {
            // 值未变不增版本：恢复／重置时同值赋值不是用户
            // 改动，不造假脏。
            if oldValue != selectedDiaryDate {
                editorEditVersion += 1
                stopWeatherIntro()
            }
        }
    }
    /// 当前正在写的草稿篇 id（v3 多槽键）：恢复/从箱打开时取该篇 draftId，
    /// 首次保存时生成；发布成功与丢弃只删这一篇，不碰其他篇。
    var currentDraftId: String? {
        willSet { if newValue != currentDraftId { realtimeContextChanged() } }
        didSet {
            if oldValue != currentDraftId { invalidateHandoffDonation(clearProof: true) }
        }
    }
    var initialReminderDraftIntent: BearyReminderDraftIntent?
    var initialHandoffDraft: (draft: BearyDraft, target: BearyHandoffDraftTarget, version: UInt64)?
    private(set) var initialHandoffRejected = false
    private var handoffPresentationProof: (target: BearyHandoffDraftTarget, version: UInt64)?
    private struct HandoffProof {
        let target: BearyHandoffDraftTarget
        let document: Int
        let version: UInt64
        let clientReq: String
        let updatedAt: TimeInterval
        let fingerprint: Data
    }
    private var confirmedHandoffProof: HandoffProof?
    private var handoffProofGeneration = 0
    private var handoffVisible = false
    private var handoffOrigin: BearyHandoffDraftTarget?
    /// 审计 P1-9：箱内删“正在写”草稿时被清掉的 draftId（onDeleteCurrentDraft 处记下），
    /// 供箱内撤销恢复时比对——只绑回正是这一篇的恢复，防串篇；新篇接管/重开/发布重置时清掉。
    var clearedCurrentDraftId: String?
    /// 2026-11-14 点仍要关闭后已删草稿复活修：本编辑器打开以来、经草稿箱
    /// 删盘成功的草稿 id 集合（盒子删任何一篇都通知，不只正在写的那篇）。
    /// restoreDraft 落地时若快照里那篇已在集合里，整单跳过——快照是删前
    /// 拍的，不能把它填回来；撤销恢复时再从集合里摘掉。
    var deletedDraftIdsSinceOpen: Set<String> = []
    /// 审计第 26 项：编辑版本——打开编辑器（restoreDraft 入口）时记下基线，
    /// 此后任何草稿字段变化都 +1（各字段的 didSet、正文/标题变化入口），
    /// 异步恢复回包仅在版本与草稿身份均未变化时才应用；跳过时旧草稿
    /// 仍在草稿箱，不丢数据。恢复自身的回填发生在门通过之后，不影响门。
    /// B2：关闭流程复用本版本绑定当前内容（见 performCloseSave）。
    var editorEditVersion = 0
    /// 编辑版本追输入，文档代次追整篇替换；A → B → A 也不接收 A 的旧回包。
    var draftDocumentIdentity = BearyDraftDocumentIdentity()
    /// 审计二轮 08：组词期间切主题被 refreshInlineMoodImages 跳过时记待刷新，
    /// 组词落字后补执行一次（textViewDidChange 里检测）。
    var inlineMoodRefreshPending = false
    /// 内联 GIF：已插进正文/标题的完整 key（插入顺序；发布时与 images 合并
    /// 成 entry.images，见 uploadedImageKeys）。首帧缓存供编辑器回填时
    /// 贴静态图；动画由下面两 overlay 贴在正文/标题上播（编辑器主文本
    /// 的 NSTextAttachment 只画首帧）。
    var inlineGifKeys: [String] = []
    var gifFirstFrames: [String: UIImage] = [:]
    /// 编辑器 GIF 覆盖层：正文／标题各一，宿主是 UITextView（与卡片
    /// UILabel 宿主同款 overlay，附件矩形用 textView 自身 layoutManager 算；
    /// 覆盖视图不收触摸，点按／选区／滚动全走 textView）。attach 时按
    /// 宿主＋key 签名短路，重复调不重建。
    var bodyGIFOverlay = BearyInlineGIFOverlay()
    var headlineGIFOverlay = BearyInlineGIFOverlay()
    /// 编辑器心情表情覆盖层：[mood:] 附件只画静态图，Lottie 动画靠
    /// 覆盖层贴 BearyEmoteView 播（小熊/节日同款，与 GIF overlay 同机制）。
    var bodyMoodOverlay = BearyInlineMoodOverlay()
    var headlineMoodOverlay = BearyInlineMoodOverlay()

    /// 正文／标题 GIF 覆盖层刷新：打字、回填、换字号、布局落位后调；
    /// 附件矩形变化时重算、删记号时清掉覆盖视图、滚出屏的切首帧。
    func refreshEditorGIFOverlays() {
        bodyGIFOverlay.attach(to: textView, gifKeys: inlineGifKeys)
        headlineGIFOverlay.attach(to: headlineField, gifKeys: inlineGifKeys)
        let dark = traitCollection.userInterfaceStyle == .dark
        bodyMoodOverlay.attach(to: textView, dark: dark)
        headlineMoodOverlay.attach(to: headlineField, dark: dark)
    }
    /// B2：关闭进行中守卫——didTapCancel（取消钮）与边缘关闭共用同一入口，
    /// 快速连点只接一次关闭流程；在途关闭再次点按直接忽略（返回 false，
    /// 边缘手势把视图滑回原位）。成功关闭时随编辑器一起消失，不复位；
    /// 失败/留页分支须复位（见 performCloseSave），否则再点关闭会被挡住。
    var isClosing = false {
        didSet {
            if oldValue && !isClosing {
                (transitioningDelegate as? BearyEdgeDismissController)?.cancelPendingEditorExit(self)
            }
            if oldValue != isClosing { realtimeContextChanged() }
            if isClosing && !oldValue {
                stampBoard.cancel()
                retireMetadataForBusyEditor()
            }
            if isClosing && !oldValue { retireCheckpointPrompt() }
            if isClosing { invalidateHandoffDonation(clearProof: false) }
        }
    }
    var isPublishing = false {
        didSet {
            if oldValue != isPublishing { realtimeContextChanged() }
            if isPublishing && !oldValue { retireMetadataForBusyEditor() }
            if isPublishing && !oldValue { retireCheckpointPrompt() }
            if isPublishing { invalidateHandoffDonation(clearProof: false) }
        }
    }
    /// P1-4：本篇已发布成功标记——成功回包后待执行的自动保存计时器
    /// 若触发，saveDraftNow 不得把内存里已发布的内容当新草稿落盘。
    /// 只在切篇/重置为空白时清掉（新篇重新计）；用户输入不经过它清，
    /// 发布成功后编辑器即退场，残留输入本就不应再落盘。
    var publishedCurrentDraft = false {
        didSet {
            if publishedCurrentDraft {
                stopWeatherIntro()
                retireRealtimeEditor()
                invalidateHandoffDonation(clearProof: true)
            }
        }
    }
    /// R14 P1-6：退出保存进行态（关闭／保留并新建两路共用）。写盘期间编辑器
    /// 未冻结时用户继续输入会使首拍快照过期（#1002 只修了关闭路径的版本
    /// 复核，未修冻结）；置位期间 refreshPublishingInputFreeze 把正文／标题
    /// 与全部入口钮一并冻住，发布钮亦禁用，状态行显“保存中…”＋转圈（与
    /// scheduleDraftSave 的保存中态同款视觉），输入不再产生新版本；等待
    /// 结束（成功／失败任一终态）即恢复。只由退出保存路径置位，日常防抖
    /// 保存不动它；setDraftExitSaving(false) 只走终态分支，不走 #1002 式
    /// 版本复核的重存中途（重存期间冻结保持，见 saveDraftVersionedForExit）。
    var isDraftExitSaving = false {
        didSet {
            if oldValue != isDraftExitSaving { realtimeContextChanged() }
            if isDraftExitSaving && !oldValue {
                stampBoard.cancel()
                retireMetadataForBusyEditor()
            }
            if isDraftExitSaving && !oldValue { retireCheckpointPrompt() }
            if isDraftExitSaving { invalidateHandoffDonation(clearProof: false) }
        }
    }
    /// 审计四轮增量 09：编辑检查点恢复提示状态（每编辑器实例只弹一次）。
    /// pending 由回填末尾的检查点查到后挂起，viewDidAppear 后才弹
    /// （存量引用提示同款 composerDidAppear 守卫）；弹层挡住时 1 秒
    /// 重试、最多 3 次，仍被挡时留盘、下次进编辑器再问。
    var editCheckpointPromptShown = false
    struct EditCheckpointPresentationScope {
        let editorVersion: Int
        let authEpoch: Int
        let documentGeneration: Int
        let presentationGeneration: Int
        let metadataScope: MetadataScope
    }
    var checkpointPresentationGeneration = 0
    let editCheckpointOwnership = BearyDraftStore.EditCheckpointOwnership()
    var pendingEditCheckpoint: (snapshot: BearyDraftStore.EditCheckpointReadSnapshot,
                                scope: EditCheckpointPresentationScope)?
    var editCheckpointPromptRetries = 0
    /// 一并公开引用发布流程代次（quote-freeze）：每次点发布（新建态）即 +1，
    /// 交接给发布中心的回调只认创建时的代次；过期回调直接
    /// 丢弃，不碰 isPublishing、不 toast、不覆盖新一轮流程的状态。
    var publishGeneration = 0
    /// 发布发起账号（新建发布专用）：首次点发布时捕获，之后本篇的发布重试
    /// 一律认它，不随重登改写。401 后重登成另一账号时，旧账号内容不得
    /// 写进新账号草稿文件、也不得以新账号发出：didTapPublish、saveDraftNow
    /// 与发布中心起飞前校验均以它校验，失配即中止并
    /// 提示回到原账号或重新开始（见 showPublishAccountMismatchAlert）。
    /// 同账号重登 id 不变，校验通过、同一草稿可续写；编辑模式不设它
    /// （saveDraftNow 在编辑态本就是空操作，见 saveDraftNow 首行守卫）。
    var publishOriginAccountId: Int?
    /// 打开编辑器时绑定的账号（#1009 P0-1 同款绑定，本支扩展到编辑态）：
    /// viewDidLoad 即记下打开时的账号，之后检查点保存／恢复／清除与编辑
    /// PUT 一律认它，不随重登改写。编辑态不写草稿、publishOriginAccountId
    /// 又只在首次点发布时才定，故编辑态另用本绑定；#1009 合入后变基时与
    /// 它统一成同一绑定（见 isEditOriginMismatch 注释）。
    var composerOriginAccountId: Int?

    /// 只留在这台手机（数据层状态，编辑页不再有开关，2026-12-13 Li 定：
    /// 入口挪到卡片 ••• 隐私流程，移入暗格时选同步范围）。本状态只承接
    /// 存量：编辑已是只留本机的篇、恢复旧草稿（BearyDraft.deviceOnly）
    /// 时仍为 true，照片/视频/原图不预上传服务端，发布只存本地。
    var composerDeviceOnly: Bool = false {
        willSet {
            if newValue != composerDeviceOnly {
                stopWeatherIntro()
                realtimeContextChanged()
            }
        }
        didSet {
            if composerDeviceOnly && !oldValue { invalidateHandoffDonation(clearProof: true) }
        }
    }
    /// 游客本地篇编辑（authorId == -1 且未登录）：保存只落本地 -1 桶，
    /// 与只留本机同走本地路，但不置 deviceOnly 标记——游客篇将来登录
    /// 合并时不应被当成只留在这台手机。
    var isGuestLocalEdit: Bool {
        editingEntry != nil && !SessionManager.shared.isLoggedIn
    }
    /// 待同步篇编辑（媒体迁移片3／4）：条目只在本机、尚未被
    /// 同步路拉回确认（localOrigin）。保存只走本地／
    /// transport，绝不发服务端 PUT（服务端无此 id）。
    var isPendingLocalEdit: Bool {
        editingEntry?.isLocalOrigin == true
    }
    /// 游客新建本地发布（片1）：未登录、非编辑模式、身份已
    /// 证实为游客（authUnknown 不算，防登录用户误落 -1 桶）。
    /// 发布走本地桶，不弹登录；与只留本机开关正交。
    var isGuestLocalPublish: Bool {
        !isEditMode && !SessionManager.shared.isLoggedIn && !SessionManager.shared.authUnknown
    }
    /// 本地发布媒体门豁免：只留本机／游客本地篇编辑／游客
    /// 新建本地发布时，失败的只是预上传、本地字节在，失败图
    /// 与视频上传中／失败门不拦（实况丢失门不豁免，另行守）。
    var isLocalPublishMediaExempt: Bool {
        composerDeviceOnly || isGuestLocalEdit || isGuestLocalPublish
    }
    /// 发布账号口径：登录态 id 优先，取不到时退回草稿分桶 id（两者正常
    /// 情况下一致，登录切换时由容器 setAccount 同步）。
    func currentAccountIdForPublish() -> Int? {
        if let id = SessionManager.shared.currentUser?.id {
            return id
        }
        return BearyDraftStore.currentAccountId
    }
    /// 发起账号是否已失配：发起账号已定、且当前账号已定、两者不同。
    /// 当前账号未定（如 401 刚清态、尚未重登）不算失配，沿旧口径走
    /// 登录入口，不在此处误拦。
    /// P0-1：首次点发布前 publishOriginAccountId 尚未定，此时认打开编辑器
    /// 时绑定的 composerOriginAccountId——重登成另一账号后自动保存与
    /// 发布都在三处校验点（saveDraftNow/didTapPublish/发布中心起飞前）
    /// 被同一函数拦下，不另起校验。
    func isPublishOriginMismatch() -> Bool {
        guard let origin = publishOriginAccountId ?? composerOriginAccountId,
              let current = currentAccountIdForPublish() else { return false }
        return origin != current
    }
    /// 编辑原账号是否已失配（第三轮审计第 5 项）：绑定已定、且当前账号已定、
    /// 两者不同。当前账号未定（如 401 刚清态、尚未重登）不算失配，沿旧口径
    /// 走登录入口，不在此处误拦。publishOriginAccountId 在编辑态恒为 nil，
    /// 故不用 isPublishOriginMismatch，另认打开时绑定的 composerOriginAccountId；
    /// #1009 合入后变基时 isPublishOriginMismatch 改认
    /// publishOriginAccountId ?? composerOriginAccountId，本函数可直接复用它。
    func isEditOriginMismatch() -> Bool {
        guard isEditMode, let origin = composerOriginAccountId,
              let current = currentAccountIdForPublish() else { return false }
        return origin != current
    }
    /// 检查点所属账号：打开编辑器时绑定的原账号优先，未绑定（老路径／游客）
    /// 时退回全局当前账号（与 #1009 的 saveDraftNow 捕获口径一致）。
    func editCheckpointAccountId() -> Int? {
        composerOriginAccountId ?? BearyDraftStore.currentAccountId
    }
    /// 编辑中切到另一账号时的冻结态（第三轮审计第 5 项）：发布钮与全部输入
    /// 入口随 refreshPublishingInputFreeze 一起禁，内容保留在原账号；切回
    /// 原账号后自动解冻。
    var editOriginFrozen = false
    var editOriginMismatchAlertRetries = 0
    /// 账号变化通知处理（.bearyUserDidChange）：编辑态失配冻结、切回解冻。
    /// 同时重绑已有图片的 AX 动作，首次身份确认或同号重登也不沿用旧动作。
    @objc func handleEditOriginAccountChanged() {
        invalidateLightInteractions()
        invalidateMetadataRequests()
        if isViewLoaded, metaFlowView.superview != nil { refreshMetaRow() }
        invalidateHandoffDonation(clearProof: true)
        _ = validateInitialHandoffPresentation()
        if isEditMode { refreshEditOriginFreeze() }
        refreshAttachmentAccessibilityLabels()
    }

    func refreshEditOriginFreeze() {
        guard isEditMode else { return }
        let mismatched = isEditOriginMismatch()
        guard mismatched != editOriginFrozen else { return }
        editOriginFrozen = mismatched
        updatePublishState()
        if mismatched {
            editOriginMismatchAlertRetries = 0
            presentEditOriginMismatchAlert()
        }
    }
    /// 账号已变化提示：内容保留在原账号，请切回原账号继续。登录页在上时
    /// present 会失败，1 秒重试、最多 3 次（恢复提示同款守卫）；仍被挡时
    /// 放弃本次提示，冻结态本身仍在，用户切回后自动解冻。
    func presentEditOriginMismatchAlert() {
        guard isEditMode, isEditOriginMismatch() else { return }
        guard presentedViewController == nil else {
            guard editOriginMismatchAlertRetries < 3 else { return }
            editOriginMismatchAlertRetries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.presentEditOriginMismatchAlert()
            }
            return
        }
        showAlert(message: NSLocalizedString("account.changed_edit", comment: ""))
    }
    /// 账号失配提示：只提示、不删不改任何草稿与已公开态。
    /// “重新开始”不由本弹框自动执行：用户走现有草稿箱“丢弃并新建”，
    /// clearDraftAndFiles 会清掉发起账号绑定，新篇再发布即按新账号计。
    /// 部分成功态（原日记已公开）的账号失配文案在发布中心
    /// （accountMismatchMessage），编辑器侧不再区分。
    func showPublishAccountMismatchAlert() {
        showAlert(message: NSLocalizedString("account.changed_publish", comment: ""))
    }
    /// 新建发布快照（quote-freeze）：在 didTapPublish 校验通过后、门禁弹出
    /// 前调用。clientReq 在此创建，调用方随后等
    /// saveDraftNow 落盘成功才发首个会改变服务端状态的请求（P1-5），
    /// 保证服务端幂等键在任何请求发出前已持久化（不只是入队）。
    func makePublishSnapshot(trimmed: String) -> PublishSnapshot? {
        let intent = currentVideoIntent()
        guard intent != .unresolved, !hasVideoUploading() else {
            if intent == .unresolved, let item = videoItem, !item.uploading {
                markVideoFailed(item)
                updatePublishState()
            }
            showToast(message: NSLocalizedString("composer.video.failed_block_publish", comment: ""))
            return nil
        }
        let files: [String]
        let duration: Int?
        let reference: EntryVideo?
        switch intent {
        case .none: files = []; duration = nil; reference = nil
        case .localPair(let video, let poster, let seconds):
            files = [video, poster]; duration = seconds; reference = uploadedVideo()
        case .uploadedReference(let key, let posterKey, let seconds):
            files = []; duration = seconds; reference = EntryVideo(key: key, posterKey: posterKey, duration: seconds)
        case .unresolved: return nil
        }
        if draftClientReq == nil {
            draftClientReq = BearyDraftStore.newClientReq()
        }
        // P0-2：快照同时记下提交时的草稿 id——saveDraftNow 复用同一 id 落盘，
        // 成功回包只删这一篇，不按回包时刻的现值删。
        if currentDraftId == nil {
            currentDraftId = BearyDraftStore.newDraftId()
            clearedCurrentDraftId = nil
            // 日记时区：未经过保存直发时在此取一次（见 saveDraftNow 同款口径）——
            // 正常路径保存已取过，这里不再重复取；编辑模式取原日记的时区（编辑不改时区）。
            if draftTimeZoneName == nil {
                draftTimeZoneName = editingEntry?.tzName ?? TimeZone.current.identifier
            }
        }
        guard let req = draftClientReq else { return nil }
        // 快照账号归一（片1）：游客 origin=nil、accountId=-1
        // 显式、localBucket=true；登录态原样。发布中心 origin
        // 校验与 succeed 的 onPublished 守卫因此不误拦游客。
        let identity = BearyGuestPublishPolicy.snapshotIdentity(
            isLoggedIn: SessionManager.shared.isLoggedIn,
            currentAccountId: currentAccountIdForPublish())
        let transcript: BearyTranscriptRecord?
        if voiceItem != nil {
            guard let confirmed = transcriptRowView.snapshotForCommit(stopOperation: true) else {
                showToast(message: NSLocalizedString("transcript.failed_toast", comment: ""))
                return nil
            }
            transcript = confirmed
        } else { transcript = nil }
        var snapshot = PublishSnapshot(
            content: trimmed,
            weather: selectedWeather,
            temperature: selectedTemperature,
            quoteId: (selectedQuote?.isDeleted == true) ? nil : selectedQuote?.entryId,
            published: 0,
            visibility: "private",
            title: headlineForCreate,
            tags: selectedTags,
            locationName: selectedLocation?.name,
            locationDistrict: selectedLocation?.district,
            locationLatitude: selectedLocation?.latitude,
            locationLongitude: selectedLocation?.longitude,
            locationCountry: selectedLocation?.country,
            locationRegion: selectedLocation?.region,
            locationCity: selectedLocation?.city,
            locationStreet: selectedLocation?.street,
            // 日记时区（2026-11-21 v21 §二，17:02 Li 改）：创建草稿时的设备时区 IANA 标识
            //（草稿创建时取一次，之后编辑/发布都不改；无记录的旧草稿回落发布时设备时区）。
            tzName: draftTimeZoneName ?? TimeZone.current.identifier,
            clientReq: req,
            originAccountId: identity.originAccountId,
            draftId: currentDraftId,
            accountId: identity.accountId,
            imageLocalFiles: imageItems.compactMap { $0.localFile },
            images: imageItems.map { BearyPublishImage(localFile: $0.localFile, serverKey: $0.key, liveVideoKey: $0.liveVideoKey, liveVideoFile: $0.liveVideoFile, liveVideoData: $0.liveVideoData, uploadMode: $0.uploadMode, originalFile: $0.originalFile) },
            // 视频日记：新建态停预上传，video 一般为 nil（旧预传
            // key 在时带上）；本地文件＋时长＋原图参数进快照，
            // 发布中心 POST 前据此上传（见 runPost），本地文件
            // 随成功清理。
            video: reference,
            videoLocalFiles: files,
            attachments: attachmentItems,
            voice: voiceItem.map {
                BearyDraftVoiceItem(voiceId: $0.voiceId, duration: $0.duration,
                                    fileExtension: $0.fileExtension,
                                    transcriptText: transcript?.transcriptText,
                                    transcriptState: transcript?.state.rawValue,
                                    transcriptInserted: transcript?.inserted ?? false,
                                    transcriptSourceHash: transcript?.sourceHash)
            },
            bookId: selectedBookId,
            songClearTicket: editDocumentClearTicket,
            publicationSong: selectedSong,
            deviceOnly: composerDeviceOnly,
            localBucket: identity.localBucket,
            videoDuration: duration,
            videoIsOriginal: videoItem?.isOriginal ?? false,
            videoMimeType: videoItem?.mimeType,
            videoFileSize: videoItem?.fileSize ?? 0,
            videoWidth: videoItem?.width ?? 0,
            videoHeight: videoItem?.height ?? 0)
        // 选了非今天的日期才带 date（发布中心按该日正午盖
        // createdAt 归档）；选今天／未选不带，仍按发布时间盖戳，
        // 当天内排序不被正午化打乱。
        if let selectedDiaryDate = selectedDiaryDate,
           selectedDiaryDate != diaryTodayKey() {
            snapshot.date = selectedDiaryDate
        }
        snapshot.diaryInstantMs = selectedDiaryInstantMs
        return snapshot
    }
    var didAutoFocus = false
    // 标题行已去掉：进页拉回旗标与 ensureTitleRowVisibleOnEntry 已整段删除
    //（#219 只覆盖打字时、长草稿光标在末尾进页拉回故意不执行那 case 本就未解决；
    // 本批不修可见性、直接去掉标题行根除该问题，进页聚焦默认只走正文）。
    var draftTimer: DraftSaveTimer?
    var draftFlight: DraftFlight?
    // 部分媒体回调只调用 scheduleDraftSave，不一定改变 editorEditVersion。
    var draftChangeSerial: UInt64 = 0
    var imageItems: [ComposerImageItem] = [] {
        didSet { editorEditVersion += 1 }
    }
    /// 图片长按拖动排序在途项（nil=未拖）；拖动结束时刻供点按手势
    /// 吞掉拖后误触的预览打开（长按抬手与点按同帧到达）。
    var draggingImageItem: ComposerImageItem?
    var imageReorderTransaction: BearyImageReorderTransaction<ObjectIdentifier>?
    var imageDragScrollWasEnabled = true
    var imageDragStartX: CGFloat = 0
    var imageDragEndedAt: TimeInterval = 0
    /// 视频日记（单段，最长 60 秒）：nil=无视频；非 nil 即视频行在位。
    /// 新建态不预上传、闲置待发布，发布时由发布中心上传（媒体
    /// 迁移片2）；编辑态仍走编辑器即时上传（令牌代次门控，见
    /// startVideoUpload），上传中/失败拦截保存（见 didTapPublish）。
    var videoItem: ComposerVideoItem?
    var videoPreviewGeneration = 0
    var videoPreviewPending = false
    var videoPreviewUsesSavedMedia = false
    var videoPreviewPlayer: AVPlayerViewController? // local-first: allow local preview controller reference only
    var videoPreviewStatusObservation: NSKeyValueObservation?
    var videoPreviewOriginSession = 0
    var videoPreviewOriginAuthEpoch = 0
    var videoPreviewOriginClearEpoch = 0
    /// 选视频代次：后台落盘回来时凭代次认领，期间重选/移除/退出
    /// 的旧任务结果丢弃并删已落盘文件，不把旧视频复活。
    var videoPickGeneration = 0
    var pendingVideoPick: BearyVideoPickScope?
    var videoPickerBinding = BearyVideoPickerBinding()
    /// 编辑态用户已移除原篇视频（setupEditContent 二次回填时不再把原视频加回来）。
    var editVideoRemoved = false
    /// 视频行容器（contentStack 内、图片条之后）：无视频时隐藏、不占位。
    let videoRowView = UIStackView()
    /// 语音日记项（单段录音，见 BearyVoiceDiary.swift）：nil=无录音。
    var voiceItem: ComposerVoiceItem?
    /// 编辑态用户已移除原篇录音（setupEditContent 二次回填时不再把原录音加回来；
    /// 文件只在 PUT 成功后删，见 commitVoiceEdit——语音只存本地、无服务端备份，
    /// 未保存的移除不删文件）。
    var editVoiceRemoved = false
    var editVoiceRefillUnknown = false
    /// 语音行容器（contentStack 内、视频行之后）：无录音／不在录音时隐藏、不占位。
    let voiceRowView = UIStackView()
    /// 转录入口行（录音条下固定一行，编辑器与详情同款；无录音时隐藏）。
    let transcriptRowView = BearyTranscriptRowView()
    /// 在途录音器（非 nil=正在录音；录音中拦截发布，见 didTapPublish）。
    var voiceRecorder: BearyVoiceRecorder?
    var voiceDocument: BearyRecordingRecovery.EditorDocument?
    var voiceImport: (picker: ObjectIdentifier, capture: BearyRecordingRecovery.Capture)?
    var pendingVoiceCapture: BearyRecordingRecovery.Capture?
    /// 在途录音弹窗（三态曲线版，见 BearyVoiceRecordSheetViewController）。
    var voiceRecordSheet: BearyVoiceRecordSheetViewController?
    /// 录好了待飞进录音行的播放项（弹窗关闭时接管飞卡）。
    var pendingVoiceItem: ComposerVoiceItem?
    /// 点「转成文字」关闭时，飞卡落定后起转写。
    var voiceTranscribeAfterFly = false
    /// 录音代次（取消／重开时递增，作废在途成功回调）。
    var voiceSuccessToken = 0
    /// 附件行容器（contentStack 内、视频行之后）：无附件时隐藏、不占位。
    let attachmentRowView = UIStackView()
    /// 上传画质（2026-11-29 Li 定）：一次选图（一个 picker 回调）内新选
    /// 的图先只显示本地图、不上传，准备全部 settled 后按设置里的上传画质
    /// 定方式再传；原图档的 Plus 门在起传时把关（见 startUpload）。
    /// pendingChoiceAwaiting：准备未完成（压缩落盘＋原图取文件未都 settled）
    /// 的项；pendingChoiceBatchItems：本批全部新选图（收尾时起传用）。
    /// 两批先后选图时合并为一批处理（后一批 settled 前不收尾）。
    /// 原图不限大小（媒体迁移片5：照片 5MB 门拆除，含 DNG 人人不限；
    /// 原图只存本地／走 transport，不再有单发／分片服务器路）。
    var pendingChoiceAwaiting: [ComposerImageItem] = []
    var pendingChoiceBatchItems: [ComposerImageItem] = []
    var plusPageEdgeDismiss: BearyEdgeDismissController?
    /// 草稿保存级别：nil=未显示；2=草稿已保存；1=文字已保存，图片未保存；0=保存失败（红字）。
    var draftStatusLevel: Int?
    /// 引用选择底 sheet 状态：本人日记列表缓存与加载序号。
    /// 面板现为通顶底 sheet（2026-11-17 Li 定），quotePanelOpen = sheet 已打开。
    /// 2026-12-06 本地优先收窄：赞过／收藏 tab 已删，面板只列本人日记，无 tab。
    var quotePanelOpen = false
    var quotePanelCachedEntries: [Entry]?
    /// 引用搜索：当前关键词（空=最近 50 篇默认）、全量可见篇缓存（首次搜索
    /// 时后台读一次、面板内复用）、上次渲染的关键词（变了行须重建刷高亮）。
    var quotePanelSearchQuery = ""
    var quotePanelAllEntries: [Entry]?
    /// 引用搜索全部命中（新到旧）与已渲染上限：滚动到底按 50 递增，
    /// 结果标签报真实命中数，不把前 50 说成总数（07 主要 3）。
    var quotePanelSearchHits: [Entry] = []
    var quotePanelRenderedLimit = 50
    var quotePanelRenderedQuery = ""
    var quotePanelSeq = 0
    var quotePanelLoading = false
    var quotePanelFailed = false
    /// 引用 sheet 呈现态：通顶底 sheet 实例（每次打开新建，关闭完成置 nil）。
    var quoteSheet: BearyQuoteSheetViewController?
    /// 引用 sheet 转场进行中（present/dismiss 动画 0.26s 内忽略重复开关，避免 present/dismiss 打架）。
    var quoteSheetTransitioning = false
    /// quotePanel 在 sheet 滚动区内的约束（关闭时停用）。
    var quotePanelSheetConstraints: [NSLayoutConstraint] = []
    /// quotePanel 在内容栈里的原位置（关闭时插回此处）。
    var quotePanelStackIndex = 0

    // MARK: - 视图（段落顺序即网页版顺序，见文件头注释）


    let topBar = UIView()
    let cancelButton = BearyGlassButton.navCircle(type: .system)
    // 顶栏标题（2026-12-20 Li 定恢复，预览 v2 靠左版：贴返回圆右侧
    // 左对齐，不居中、不与右组抢宽；2026-12-14 删标题的挤压问题靠
    // 靠左＋右组框距收紧解决）。配置见 buildTopBar。
    let topTitleLabel = UILabel()
    // 2026-12-13 Li 定：保存钮是「保存」文字套液态玻璃胶囊（iOS 26 玻璃
    // 工具栏按钮那种），不是裸文字、也不是对勾圆钮；可保存态橙玻璃着色、
    // 不可保存态中性玻璃置灰，形态不变。配置见 buildTopBar。
    let publishButton = BearyGlassButton(type: .custom)
    let publishRingView = BearyRefreshIconView(pointSize: 18, spinDuration: BearyIconMotion.officialSpinDuration)
    let topSeparator = BearyDividerView.make()
    let scrollView = UIScrollView()
    let contentView = UIView()
    let contentStack = UIStackView()

    // MARK: - 109 标题重写（从零新写，不复用 #244 前的旧标题实现）
    /// 设计（先写清再施工）：
    /// - 输入位置：内容栈首项、正文 textView 上方，一行独立输入区
    ///   （headlineWrap：单行输入框 + 底部 0.5pt 细线），不进顶栏、不叠正文。
    /// - 长度：不限（2026-12-08 Li 定去掉 30 字上限；服务端 normalizeEntryTitle
    ///   校验 dormant，前端不截断）。
    /// - 显示位置与样式：卡片与详情已有标题行（18 粗体，空标题整行
    ///   隐藏、不占位），本支不改其样式；编辑器输入框 17 粗体、占位灰字
    ///   “给这篇日记起个标题”，空 = 无标题。
    /// - 空态：字段留空即无标题；卡片/详情空标题不占位、不显“日记”占位；
    ///   列表行（那年今日/对话原篇、地图列表）的“无标题又无
    ///   正文显日记”回退一并去掉，改为空串（只剩日期/副文案可读）。
    /// - 数据口径：只复用现行数据字段（Entry.title、BearyDraft.title、
    ///   publish/update API 的 title 参数），不复用旧前端代码；编辑不限时
    ///   （2026-12-08 Li 定去掉发布后 1 小时限制），标题改动与正文同规则，
    ///   无需另设标题门控。
    /// - 清空语义：编辑时字段清空 → PUT 发显式空串，服务端归一化为空
    ///   标题 NULL（即清掉旧标题）；新建时空字段按省略不传（同为无标题）。
    let headlineWrap = UIView()
    /// 标题输入：单行 UITextView（UITextField 放不下图片附件；熊脸图必须
    /// 直接显示在标题里，故换成能放附件的 UITextView，再以单行口径约束：
    /// 不换行、横向滚动、高度钉死一行，视觉与原单行框一致）。用 TextKit 1
    /// 容器创建（与正文 textView 同款）：GIF 覆盖层要走 layoutManager 算
    /// 附件矩形，默认 TextKit 2 的 layoutManager 不可用；单行横向滚动
    /// 行为与 TextKit 1 无差别。显式建栈：裸 NSTextContainer() 无
    /// layoutManager，iOS 27.3 上 UITextView 隐式接 TextKit 1 栈时断言
    /// 崩溃（137 实证：点“+”即崩，见 init 内属性初始化）。
    let headlineField: UITextView = {
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(size: .zero)
        layoutManager.addTextContainer(textContainer)
        return UITextView(frame: .zero, textContainer: textContainer)
    }()
    let headlinePlaceholderLabel = UILabel()
    let headlineClearButton = UIButton(type: .system)
    /// 审计三轮第 2 项：清除钮 44pt 透明命中容器——视觉钮仍 22pt 不动，
    /// 命中钮浮在内容栈上层、右缘与视觉钮对齐（不超出内容右缘），读屏只认命中钮。
    let headlineClearHitButton = UIButton(type: .custom)
    var headlineHeightConstraint: NSLayoutConstraint?
    let headlineRule = BearyDividerView.make()
    /// 正文仅表情放大倍数：参考图实测放大后约 2.2 倍，取 2 倍。
    static let emojiOnlyFontScale: CGFloat = 2
    /// 当前正文是否处于“仅表情放大”态（textViewDidChange / 回填时更新）。
    var bodyEmojiOnlyEnlarged = false
    /// 正文显式走 TextKit 1 栈：132 真机实证——默认 TextKit 2 下 caretRect
    /// 覆盖未决定实际光标（渲染值与系统居中光标逐像素吻合，#853 公式值
    /// 对不上）；本编辑器自 iOS 15 起即按 TextKit 1 语义编写（layoutManager
    /// / selectionRects 探针均以其为准），显式建栈恢复该语义，使 caretRect
    /// 覆盖成为实际光标来源；附件、typingAttributes、输入法行为与原默认
    /// 栈一致，buildTextArea 里 textContainer 的 padding/inset 设定不动。
    var indentationEdits = BearyIndentationEdits()
    let textView: BearyBodyTextView = BearyFusionLayout.makeView { BearyBodyTextView(frame: .zero, textContainer: $0) }
    /// 正文区高度约束（2026-11-01 撑满口径：区高 = 滚动区可用高 − 其他区高，
    /// 下限 140；内容短时撑满、内容长时内层滚动，旧 sheet 封顶已废）。
    var textViewHeightConstraint: NSLayoutConstraint?
    /// 占位顶约束（字号档位变化时跟 bodyFont 重算基线偏移，见 trait 回调）。
    var placeholderTopConstraint: NSLayoutConstraint?
    /// 当前键盘高度（applyKeyboard 算出，编辑器批第 5 项）：updateTextViewHeight 的封顶
    /// 须再减它，否则正文帧底伸到键盘下方、末行被盖且内层滚到头也露不出来；
    /// 键盘收起/移出屏时为 0，WillChangeFrame 路径同值幂等。
    var currentKeyboardHeight: CGFloat = 0
    /// 2026-10-29 第 28 项：键盘弹出前保存的滚动位置（收起时恢复原位）与
    /// 键盘可见跟踪（帧变化通知不重复保存，避免覆盖弹出时刻的原位）。
    var keyboardSavedContentOffset: CGPoint?
    var keyboardVisible = false
    /// 最近一次键盘动画时长（通知给出）：关页先收键盘时按它
    /// 等键盘落定再关，不写死猜测值；无通知时缺省 0.25。
    var lastKeyboardAnimationDuration: TimeInterval = 0.25
    /// 关页已排队等键盘收起：防连点／多路 dismiss 重复排队。
    var closeAfterKeyboardScheduled = false
    /// 排队期间后到 dismiss 合并的 completion（首个关页后回调）。
    var closeAfterKeyboardCompletions: [() -> Void] = []
    /// currentKeyboardHeight 是通知目标。只有本次成功完成的高度才能用于落定去重。
    var keyboardTransitionTicket: UInt64 = 0
    var keyboardPageSuspended = false
    var keyboardAnimationInFlight = false
    var lastAppliedKeyboardHeight: CGFloat = -1
    var pendingFocusScrollAfterKeyboard = false
    // 2026-11-01：标题聚焦快照/守卫/代次已随标题滚动链整段删除
    // （点标题只聚焦、不滚动，见 headlineDidBeginEditing）。
    /// S10：textViewDidChange 高度缓存（contentSize 高度作判据）；高度不变时跳过
    /// updateTextViewHeight + updatePreferredContentSize 的重算。注意不用换行符
    /// 计行：长段落视觉折行不产生换行符，用换行符判会漏掉折行导致编辑器不跟长。
    var lastTextViewContentHeight: CGFloat?
    let placeholderLabel = BearyComposerPlaceholderLabel()
    /// 正文空态随机句的填入文本（去省略号）与光标落点（UTF-16 偏移，
    /// 第一处省略号位置：尾句即句尾，第 8 句双空停第一空）；编辑态为 nil。
    /// 每次进编辑器在 setupBodyPlaceholder 随机抽一句、本实例内不变。
    var emptyPromptFillText: String?
    var emptyPromptCursorOffset = 0
    // 图片预览（无标题、无 + 块；空时整条隐藏，添加走工具栏图片钮）
    let imageScrollView = UIScrollView()
    let imageStackView = UIStackView()
    /// 浮条容器：撤销条的浮层（2026-11-27 Li 定：不占内容栈，浮在工具栏上方）。
    /// 底边与工具栏顶边之间留 12pt（Li 定：跟工具栏图标顶到分割线的 toolRowTopToSeparator 12pt 一致；约束定死；键盘升起时随工具栏一起抬，间隙不变）。
    let transientBarContainer = UIView()
    let transientBarStack = UIStackView()
    // C1：工具栏贴键盘上方（见 buildLayout：底锚 keyboardLayoutGuide.topAnchor），
    // 不随正文滚动；选择条（toolStripStack）贴在它上方，引用面板打开时两者同藏，
    // scrollView 底锚随之在准备发布行/选择条/整页三档切换（见 updateScrollBottomAnchoring）。
    let toolbarContainer = UIView()
    let toolStripStack = UIStackView()
    /// 2026-10-31：工具栏上方限时行已整组删除（行、开关、文案、约束全清）；
    /// 滚动区底锚直接走准备发布行档
    /// （见 updateScrollBottomAnchoring；行高 0 时即工具栏顶，2026-11-22 行由顶栏下方移到底部）。
    var scrollBottomToStripConstraint: NSLayoutConstraint?
    var scrollBottomToViewConstraint: NSLayoutConstraint?
    /// 2026-10-29 第 27 项：回应面板（心情条）改锚小熊按钮本体——条底贴工具栏顶
    /// （触发按钮行正上方），不再随 toolStripStack 锚在限时行上方。
    /// 关闭退场 B 修法：工具栏底锚两档——编辑态钉键盘顶（默认激活），
    /// 真正被 dismiss 时换钉自身 safeArea 底（初始不激活），簇随页滑走；
    /// 被其他 modal 盖住时的 viewWillDisappear 不换（见 viewWillDisappear 的 isBeingDismissed 判定）。
    var toolbarBottomToKeyboardConstraint: NSLayoutConstraint?
    var toolbarBottomToSafeAreaConstraint: NSLayoutConstraint?
    var toolbarReanchoredForDismiss = false
    /// 工具栏与正文共用安全宽度，常规内容保留两侧内边距。
    var topBarLeadingConstraint: NSLayoutConstraint?
    var topBarTrailingConstraint: NSLayoutConstraint?
    var toolbarLeadingConstraint: NSLayoutConstraint?
    var toolbarTrailingConstraint: NSLayoutConstraint?
    var scrollLeadingConstraint: NSLayoutConstraint?
    var scrollTrailingConstraint: NSLayoutConstraint?
    var topBarCenterXConstraint: NSLayoutConstraint?
    var topBarWidthConstraint: NSLayoutConstraint?
    var toolbarCenterXConstraint: NSLayoutConstraint?
    var toolbarWidthConstraint: NSLayoutConstraint?
    var scrollCenterXConstraint: NSLayoutConstraint?
    var scrollWidthConstraint: NSLayoutConstraint?
    var isColumnCentered = false
    /// 清单第 15 项：发布钮 / 草稿 pill 的显式宽度约束（点赞钮同款修法，见各自刷新函数）。
    var publishWidthConstraint: NSLayoutConstraint?
    var draftPillWidthConstraint: NSLayoutConstraint?
    let toolbarSeparator = BearyDividerView.make()
    var toolbarOrder = [String]()
    var toolbarEditor: BearyToolbarOrganizer? {
        didSet { if toolbarEditor != nil { stopWeatherIntro() } }
    }
    weak var toolbarDismissTap: UITapGestureRecognizer?
    let toolbarHold = UILongPressGestureRecognizer()
    let toolbarTools = UIStackView()
    let toolbarDockContainer = UIView()
    var toolbarDockHeightConstraint: NSLayoutConstraint?
    var toolbarDockBelowToolsConstraint: NSLayoutConstraint?
    var toolbarDockReplacingToolsConstraint: NSLayoutConstraint?
    var toolbarDockRequestedHeight: CGFloat = 0
    var toolbarDockOrganizing = false
    var toolbarStickerDockView: UIView?
    var lastToolLayoutWidth: CGFloat?
    let draftStatusBanner = UIStackView()
    let draftStatusRetryButton = BearyHit44Button(type: .system)
    var toolbarToolRowTopToSeparatorConstraint: NSLayoutConstraint?
    var toolbarToolRowTopToBannerConstraint: NSLayoutConstraint?
    let imageToolButton = UIButton(type: .system)
    /// 相机钮：图片钮右边独立钮（2026-12-19 Li 选 A 案，工具栏太空）；
    /// 只拍照调原生取景器，拍完进本篇图片条（见 didTapCamera）；无相机
    /// 设备运行时隐藏（见 buildToolbarRow）。
    let cameraToolButton = UIButton(type: .system)
    let stickerToolButton = UIButton(type: .system)
    /// 拍照前记下的光标与键盘态：取消/拍完回编辑器恢复，不丢落点。
    var cameraPreviewScope: BearyPickerPreviewScope?
    var cameraPickerIdentity: ObjectIdentifier?
    var cameraSavedSelectedRange: NSRange?
    var cameraSavedWasFirstResponder = false
    /// 模板钮：工具栏首位（先选模板再写，见 buildToolbarRow）；点按弹模板
    /// 选择底 sheet（BearyTemplatePicker），预置 5 套＋自定义。
    let templateToolButton = UIButton(type: .system)
    /// 语音日记钮（图片右边，见 buildToolbarRow）；
    /// icon_mic 在官方手绘包内已有；不走 Plus 门（1.0 人人能用）。
    let voiceToolButton = UIButton(type: .system)
    /// 文件附件钮（引用右边，见 buildToolbarRow）；
    /// 点开系统文件选择器（见 didTapAddFile），收文档（PDF/Word/表格等）
    /// ＋音频＋视频，图片走照片入口、音频走语音路、视频走视频路。
    let fileToolButton = UIButton(type: .system)
    /// 文件附件列（内存态；草稿期随 BearyDraft.attachments 落盘，发布后随
    /// 日记 sidecar meta.json 走；编辑态原列见 originalAttachments）。
    let stampBoard = StampBoard()
    var attachmentItems: [BearyDiaryAttachment] = []
    /// 编辑态保存前的附件原列（setupEditContent 首次回填时拍下；保存成功
    /// 后按终态与原列比对提交，见 commitEditAttachments）。
    var originalAttachments: [BearyDiaryAttachment] = []
    /// 编辑态附件是否已回填（setupEditContent 可能二次调用，回填只跑一次，
    /// 否则删掉的附件会被 meta.json 重新加回来）。
    var editAttachmentsBackfilled = false
    let quoteToolButton = UIButton(type: .system)
    /// 这一天的歌钮：紧邻 @，icon_music 手绘候选 2 号进库。
    let songToolButton = UIButton(type: .system)
    /// @ 人钮：工具栏末位，icon_at，点按插入 @ 弹人物浮条。
    let mentionToolButton = UIButton(type: .system)
    var selectedSong: BearySong?
    // Edit-only baseline: unavailable does not mean empty.
    var originalEditSong: BearySongReceipt?
    var editSongIntent: BearyEditSongIntent?
    let songMetaButton = BearyComposerSongSelectionControl(frame: .zero)
    let metaSectionStack = UIStackView()
    /// 草稿钮：裸图标（2026-12-14 Li 定去玻璃圆底：玻璃只留返回圆与
    /// 保存胶囊，草稿/日记本是次级切换，44 热区保留、图标 24 不变）。
    let draftPillButton = BearyHit44Button(type: .custom)
    /// 日记本钮：选本（系统 UIMenu 直选），新建与编辑同款（编辑可改归属）。
    /// 同草稿钮裸图标去玻璃圆底。
    let bookButton = BearyHit44Button(type: .custom)
    /// 本次写的日记归属的本 id；nil＝未分类，只活在本次编辑器会话里，退出即忘。
    /// 编辑模式初值是原篇当前归属（restoreLastUsedBook 填）。
    var selectedBookId: String? {
        didSet {
            guard isViewLoaded, oldValue != selectedBookId else { return }
            // 只标脏不排保存：恢复承接不触发落盘，用户改本后退出保存/
            // 下一次输入保存都会带上新 bookId。
            editorEditVersion += 1
        }
    }
    /// 编辑模式用户亲手改过归属（选本/未分类/新建本）：保存成功后才落
    /// assign，没改过不重打归属时间戳、不盖对端并发改动；脏判定同认它。
    var bookSelectionChanged = false
    /// 底部元信息行（2026-11-18 定位重做，预览 v2）：引用卡下方、@ chips 行与
    /// 标签行上方（2026-11-27 起 @ 与标签行挪到内容栈最末）：定位钮（图钉＋地名，点按重开选地点面板）＋天气 chip
    /// （图标＋天气名＋气温，仅展示、不可点）。无地点时天气 chip 在左下角；
    /// 有地点时天气 chip 在定位右边（见 refreshMetaRow）。
    /// meta 流式容器（2026-12-21 重做）：单个自计算高度容器按实际宽
    /// 流式排日期/地点/天气/标签四项，行数不限；旧 3 固定行 stack＋
    /// 999 定宽＋手算贪心整套删除（见 BearyComposerMetaFlowView）。
    let metaFlowView = BearyComposerMetaFlowView()
    let locationMetaButton = BearyHit44Control()
    /// 定位容器内自钉的图钉＋地址标签：地址完整显示、长地址换行。
    /// 不用 UIButton：其 intrinsic 不算自钉子视图，宽塌陷逐字竖排。
    let locationMetaIconView = UIImageView()
    let locationMetaLabel = UILabel()
    /// 图钉 centerY 锚地址首行中心（2026-12-20 图钉偏上修）：
    /// 常量＝标签行高一半，refreshMetaRow 随动态字号更新。
    var locationMetaIconCenterYConstraint: NSLayoutConstraint?
    // C1：已选中项轻量 Chip 行（内容栈底部，定位行下方）：写给一枚，点 chip 打开对应选择条；
    // 天气已移到底部元信息行（见 buildMetaRow），只展示、不可点。
    let selectedChipsRow = UIStackView()
    /// 标签完整版（2026-11-18）：标签 chips 横向滚动行（selectedChipsRow 下方），
    /// 无标签时隐藏、不占位；chip 点 × 移除该标签（见 refreshTagsRow）。
    let tagsScrollView = UIScrollView()
    let tagsStackView = UIStackView()
    /// Chip 行首行（只剩写给一枚；天气已移到底部元信息行）。
    let selectedChipsFirstRow = UIStackView()
    let weatherChipButton = BearyHit44Button(type: .system)
    /// 元信息行标签 chip（2026-12-14：标签工具移出工具栏进元信息行，
    /// 无标签显「添加标签」、有标签显首枚 +N，点按弹标签选择器）。
    let tagMetaButton = BearyHit44Button(type: .system)
    /// 元信息行日期项（专家48第二批第5条，2026-12-20 Li 定 A 版
    /// 无外框）：行首显本篇日期，点按弹日期选择改日，改完按新
    /// 日期归档；与位置同款轻量灰字，无底色无边框。
    let dateMetaButton = BearyHit44Button(type: .system)
    /// 打 # 浮最近标签（2026-12-15 Li 定）：键盘上方浮条装最近标签 chips，
    /// 与删图撤销条同住 transientBarStack（工具栏上方浮层）。
    let tagHashBar = UIView()
    let tagHashScrollView = UIScrollView()
    let tagHashStackView = UIStackView()
    /// 已知标签名（最近使用序）：本地可见日记按篇时间倒序首现序，
    /// 服务端历史补在后面；# 浮条与正文 token 派生共用。
    var knownTagNames: [String] = []
    var knownTagProof: BearyEntrySyncStore.RowSnapshot?
    var knownTagLoadGeneration = 0
    var knownTagLoading = false
    var knownTagSourceComplete = false
    var tagCreationRow: UIView?
    var presentingTagSuggestion = false
    /// 正文 #token 当前派生出的标签（小写 key 集）：与 selectedTags 的差集
    /// 即存量/选择器标签，提交重算时只解绑本集里已消失的 token 标签。
    var hashTokenTagKeys: Set<String> = []
    /// 浮条当前对应的 #查询段（UTF-16 range，含 #）；点 chip 按它替换。
    var tagHashQueryRange: NSRange?
    /// 上次正文长（UTF-16）：删除缩短不触发自动选上，防删成短标签误切绑。
    var lastTagHashBodyLength = 0
    /// 输入 @ 浮人物选择（2026-12-23 Li 定）：与 # 标签浮条同栈同款，
    /// 选中插入 @名字 并关联本篇（档案提及按正文派生）。
    let mentionBar = UIView()
    let mentionScrollView = UIScrollView()
    let mentionStackView = UIStackView()
    var mentionQueryRange: NSRange?
    var mentionNames: [String] = []
    var mentionEdit: BearyPeopleStore.Edit?
    // C11：删图撤销条（浮在工具栏上方，2026-11-27 改）：文案 + 撤销钮，10 秒到期自动消失并提交删除。
    let imageUndoBar = UIView()
    /// 记账横幅（2026-12-17）：记账区间收支实时汇总，点按写入文末。
    let accountingBar = BearyActivateView()
    let accountingSummaryLabel = UILabel()
    let accountingWriteLabel = UILabel()
    var accountingRefreshTimer: Timer?
    var accountingCurrentSummary: BearyAccountingSummary?
    /// 智能算法条（2026-12-22）：与记账横幅同住 transientBarStack，
    /// 点按展开逐条明细；关时整条隐藏不解析。
    let smartCalcBar = BearyActivateView()
    let smartCalcLabel = UILabel()
    var smartCalcExpanded = false
    var smartCalcItems: [BearySmartCalcItem] = []
    /// 慢保存才显形的工作项。
    var draftSavingShowWorkItem: DispatchWorkItem?
    var draftStatusHideWorkItem: DispatchWorkItem?
    var draftSavingShown = false
    /// 草稿同步共同基线（恢复时承接，保存时原样带回）。
    var draftSyncBaseUpdatedAt: TimeInterval?
    let imageUndoLabel = UILabel()
    let imageUndoButton = BearyHit44Button(type: .system)
    /// 第二轮增量审计第 6 项：图片条固定高约束（96）。无图隐藏整条时须停用它，
    /// 否则隐藏的 arranged 子项仍被自身 96 必需高撑住、与 stack 的隐藏折叠冲突。
    var imageStripHeightConstraint: NSLayoutConstraint?
    let draftStatusIcon = UIImageView()
    let draftStatusLabel = UILabel()
    // 引用（lite 卡）+ 内嵌展开面板
    // C1：正文中部“引用一篇日记”全宽大按钮已删，引用入口改工具栏引用钮与时间线卡片右滑；
    // 无引用时 quoteSection 只剩隐藏的 lite 卡与已删行，栈自动塌掉不留空位。
    let quoteSection = UIStackView()
    /// 2-4+8-10（fixall-composer）：引用区复用共享 BearyQuoteCardView，自绘卡已删；
    /// 字号 13.5 / 图高 42 / 圆角 8 / 左 3pt 线随共享卡走。移除钮不进卡内，叠加在外层 wrap 上，
    /// 故卡本身点按不进详情（onTapped/onRetryTapped 均不接，见 buildQuoteSection）。
    let quoteCardWrap = UIView()
    let quoteCard = BearyQuoteCardView()
    let quoteCardRemoveButton = BearyHit44Button(type: .system)
    /// 引用已删态行：灰字“引用的日记已删除”+ 右端“移除”钮（lite 卡隐藏时仍可清除引用，
    /// 否则已删引用会堵住引用入口，用户无法再选引用）。
    /// “移除”钮走 BearyHit44Button：13pt 文字视觉帧不动，热区由 point(inside:) 扩至 44；
    /// 引用卡右上角 ×（quoteCardRemoveButton）本身已是 Hit44，本支不动它。
    let quoteDeletedRow = UIStackView()
    let quoteDeletedLabel = UILabel()
    let quoteDeletedRemoveButton = BearyHit44Button(type: .system)
    /// B6 暂时看不到态行：灰字“引用的日记暂时看不到”+ 右端“移除”钮（已删行同款布局，
    /// 见 buildQuoteSection）；回包占位/明确无权限时露，旧预览正文/缩略图已清。
    let quoteUnavailableRow = UIStackView()
    let quoteUnavailableLabel = UILabel()
    let quoteUnavailableRemoveButton = BearyHit44Button(type: .system)
    /// 编辑回填补拉失败行：灰字“引用的日记加载失败”+ 右端“重试”钮（已删行同款
    /// 布局，见 buildQuoteSection）；失败态才露，在途时暂隐防重复点按。
    let quoteFetchFailedRow = UIStackView()
    let quoteFetchFailedLabel = UILabel()
    // 审计：引用加载失败「重试」钮用 BearyHit44Button，视觉不变、命中扩到 44pt
    //（行上下 16/14pt 边距内，扩区不越出父行）。
    let quoteFetchFailedRetryButton = BearyHit44Button(type: .system)
    let quotePanel = UIView()
    let quotePanelSpinner = BearyRefreshIconView(pointSize: 20)
    /// 录屏批 (f)：加载态光转圈太空，加一句说明（与转圈同显同隐，见 loadQuotePanelTab）。
    let quotePanelLoadingLabel = UILabel()
    let quotePanelEmptyLabel = UILabel()
    let quotePanelRetryButton = BearyHit44Button(type: .system)
    let quotePanelRows = UIStackView()
    let quotePanelSectionLabel = UILabel()
    /// 审计 R9 A：三态（加载／空／失败）互斥状态容器——有数据时行栈撑高，
    /// 三态时状态容器撑高；失败区与消息同处一区、有缓存行时落到行下方，
    /// 不再绝对定位覆盖行。
    let quotePanelStateStack = UIStackView()
    let quotePanelSpinnerWrap = UIView()
    var quotePanelRowsBottomConstraint: NSLayoutConstraint?
    var quotePanelStateTopToPanelConstraint: NSLayoutConstraint?
    var quotePanelStateTopToRowsConstraint: NSLayoutConstraint?
    var quotePanelStateBottomConstraint: NSLayoutConstraint?

    // MARK: - 生命周期


    override func viewDidLoad() {
        super.viewDidLoad()
        // 编辑器打开量测：建页全程，早退 defer 收尾。
        let openInterval = BearyPerf.begin(BearyPerf.Name.editorOpen)
        defer { BearyPerf.end(openInterval) }
        BearyLog.debug(tag: "Diag", message: "composer-viewDidLoad-enter")
        // 大致位置权限下一次定位即提示一次（去设置开精确位置；每编辑器只弹
        // 一次，见 didShowReducedAccuracyNotice；deinit 摘掉）。
        BearyOneShotLocation.onReducedAccuracy = { [weak self] in
            guard let self = self, !self.didShowReducedAccuracyNotice else { return }
            self.didShowReducedAccuracyNotice = true
            BearyToast.show(in: self.view, message: NSLocalizedString("location.approximate_notice", comment: ""), actionTitle: NSLocalizedString("local_notifications.go_to_settings", comment: "")) {
                BearySystemSettings.open()
            }
        }
        // 编辑器页底改与首页（广场）同色：玻璃背板已撤，实色 bg 底（浅白／深纯黑）；
        // 顶栏／标题／正文／工具栏均为 clear，自动跟页底走；后续 build* 加的
        // 子视图自然在其上；呈现层文件不动，卡片内按钮点亮色与功能全不动。
        view.backgroundColor = BearyColors.bg
        buildLayout()
        buildTopBar()
        // 109：内容栈首项为新标题输入区（见 buildHeadlineField），其下为正文。
        buildTextArea()
        buildImageRow()
        buildVideoRow()
        buildVoiceRow()
        buildAttachmentRow()
        buildImageUndoBar()
        buildTagHashBar()
        buildAccountingBar()
        buildSmartCalcBar()
        buildToolbarRow()
        buildQuoteSection()
        buildQuotePanel()
        // 底部元信息行（定位＋天气）见 buildMetaRow，须在 buildQuotePanel 之后建；
        // @ chips 行与标签行（见 buildSelectedChipsRow）最后建，进内容栈最末
        // （定位行下方），顺序即栈顺序（2026-11-27 Li 定：与发布后卡片顺序一致）。
        buildMetaRow()
        buildSelectedChipsRow()
        for name in [Notification.Name.bearyUserDidChange, BearyAPI.authEpochDidChange, // local-first: allow Invalidate local chips only.
                     BearyLocalClearDurableState.didBeginNotification, UIApplication.didEnterBackgroundNotification,
                     .bearyPeoplePrivacySourcesDidChange, .bearyLocalEntriesDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(hideMentionBar), name: name, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(retireKnownTagNames), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refreshMentionProof), name: .bearyPeopleExposureDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshMentionProof), name: .bearyPeopleGroupsDidChange, object: nil)
        // 第三轮审计第 5 项：打开编辑器即绑定原账号（先于 setupEditContent /
        // restoreDraft 记下，检查点读写与编辑 PUT 都认它，不随重登改写；
        // 见 composerOriginAccountId，与 #1009 P0-1 同一绑定）。
        composerOriginAccountId = currentAccountIdForPublish()
        voiceDocument = .init(draftDocumentIdentity, session: BearyBookmarkStore.currentOwner(),
                              ticket: editDocumentClearTicket)
        handoffOrigin = BearyHandoffDraftTarget.current(draftId: "")
        videoPreviewOriginSession = SessionManager.shared.currentSessionGeneration
        videoPreviewOriginAuthEpoch = SessionManager.shared.currentAuthEpoch
        videoPreviewOriginClearEpoch = BearyCloudKitCheckpointStore.currentClearEpoch
        loadKnownTagNames()
        if isEditMode {
            setupEditContent()
        } else if let handed = initialHandoffDraft {
            initialHandoffDraft = nil
            if editDocumentClearIsCurrent, handed.target.isCurrent, handed.draft.draftId == handed.target.draftId,
               handed.version == BearyDraftStore.currentCommittedVersion(),
               !handed.draft.deviceOnly, handed.draft.committedReceipt == nil, !handed.draft.sourcePublished,
               !BearyPublishCenter.shared.isPublishing(draftId: handed.draft.draftId) {
                // Apply before presentation, never run automatic latest-draft restore.
                handoffPresentationProof = (handed.target, handed.version)
                loadDraftFromBox(handed.draft)
            } else {
                initialHandoffRejected = true
            }
        } else if let reminder = initialReminderDraftIntent {
            initialReminderDraftIntent = nil
            // The notification promised a fresh document. Never load/sweep
            // an unrelated last draft (even if the reminder is invalidated).
            if reminder.isCurrent, editDocumentClearIsCurrent {
                startBlankDraftForReminder()
            }
        } else {
            #if DEBUG && targetEnvironment(simulator)
            // 离线输入测试只用合成空稿，跳过磁盘恢复和由其启动的自动定位。
            if !installWeatherInputProbeIfRequested() { restoreDraft() }
            #else
            restoreDraft()
            #endif
        }
        updateCountLabel()
        updatePublishState()
        refreshToolStrip()
        refreshDraftPillWidth()
        // 首帧高度预先算好（D-12 编辑器部分）：viewDidLoad 末尾即按内容栈 fitting
        // 定一次 preferredContentSize，呈现层首帧不再以 0 占位走 80%/88% 满高封顶；
        // 此时 view.bounds 可能仍为 0，updatePreferredContentSize 内用屏宽估算兜底，
        // viewDidLayoutSubviews 后再按真实宽纠正一次。
        updatePreferredContentSize()
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillChangeFrame(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        // 审计四轮 07：失活/入后台时冲刷未落盘的草稿——防抖只有 400ms 窗口，
        // 进程若在窗口内被终止，最后输入会丢。deinit 已统一 removeObserver。
        NotificationCenter.default.addObserver(self, selector: #selector(flushDraftBeforeBackground), name: UIApplication.willResignActiveNotification, object: nil)
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification,
                     UIScene.didDisconnectNotification, UIWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(weatherWindowResigned(_:)), name: name, object: nil)
        }
        let weatherStops = [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                            UIApplication.significantTimeChangeNotification, NSNotification.Name.NSCalendarDayChanged,
                            UIAccessibility.reduceTransparencyStatusDidChangeNotification,
                            UIAccessibility.reduceMotionStatusDidChangeNotification] + BearyPowerState.changeNotificationNames
        weatherIntroObservers = weatherStops.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopWeatherIntro() }
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(flushDraftBeforeBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(presentBackgroundFlushFailureIfNeeded), name: UIApplication.willEnterForegroundNotification, object: nil)
        for name in [Notification.Name.bearyUserDidChange, BearyAPI.authEpochDidChange,
                     BearyLANSyncEnabled.didChangeNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshRealtimeEligibility), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(retireRealtimeEditor),
            name: UIApplication.willResignActiveNotification, object: nil)
        // 第三轮审计第 5 项：编辑中切号立即冻结（见 handleEditOriginAccountChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleEditOriginAccountChanged), name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(retireClearedEditDocument), name: BearyLocalClearDurableState.didBeginNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(retireClearedEditDocument), name: .bearyLocalDataDidClear, object: nil)
        for name in [.bearyUserDidChange, .bearyLocalDataDidClear, BearyAPI.authEpochDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(invalidateVideoPreview), name: name, object: nil)
        }
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                     .bearyPeoplePrivacySourcesDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(invalidateSavedVideoPreview), name: name, object: nil)
        }
        for name in [.bearyLocalDataDidClear, BearyLocalClearDurableState.didBeginNotification, BearyAPI.authEpochDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(handleHandoffClear), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(handleHandoffCommittedWrite),
            name: BearyDraftStore.committedWriteNotification, object: nil)
        BearyLog.debug(tag: "Diag", message: "composer-viewDidLoad-exit")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if let previousTraitCollection,
           previousTraitCollection.userInterfaceStyle != traitCollection.userInterfaceStyle ||
           previousTraitCollection.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            stopWeatherIntro()
        }
        // 深浅切换时 CGColor 只在赋值时解析一次，必须重赋：
        // 天气 chip 描边、草稿 pill 描边
        // 全走已有刷新函数重算。
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            refreshSelectedChips()
            refreshMetaRow()
            // 审计 15 项第 5 项：此前此处紧接着又调一次 refreshSelectedChips
            // （补丁叠加留下的重复调用），已删——一次刷新即含图标与换行重算。
            refreshInlineMoodImages()
            updateHeadlineHeight()
            draftPillButton.layer.bearyDynamicBorderColor = BearyColors.line
            updateCountLabel()
        }
        // 审计补漏：字号档变化时发布钮宽度重算（此前只在搭建与忙态切换时算，
        // 编辑器开着时改系统字号，pill 宽度直接过期、大字号下裁标题）。
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            topTitleLabel.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 17, weight: .semibold)) // beary-lint: allow
            refreshPublishButtonWidth()
            // meta 图钉首行中心按字号实测，字号档变了须重算，
            // 否则图钉常量过期；容器自身 trait 变化也会重排。
            if metaFlowView.superview != nil { refreshMetaRow() }
            updatePreferredContentSize()
        }
        if headlineField.font?.pointSize != headlineFont.pointSize {
            refreshHeadlineAppearance()
        }
        // 正文动态字号跟随（UITextView 不自动跟档位，标题同款手动刷新）：
        // 字号变了才重设，不打断正在输入的正文；已有文本走回填同款重刷。
        if textView.font?.pointSize != effectiveBodyFont.pointSize {
            textView.font = effectiveBodyFont
            textView.typingAttributes = [.font: effectiveBodyFont, .foregroundColor: BearyColors.ink, .paragraphStyle: bodyParagraphStyle()]
            placeholderLabel.font = bodyFont
            // fixedLineHeightMultiple 为 nil = 未设倍数覆盖，按默认 1.0 计（偏移 0）；约束只在
            // buildTextArea 后存在，而那里恒设 1.7，故该回退实际走不到，仅过编译。
            placeholderTopConstraint?.constant = bodyFont.ascender * ((textView.fixedLineHeightMultiple ?? 1) - 1)
            applyBodyLineHeight()
        }
    }

    // 看门狗修法（2026-10-27，74 包 .ips 定案）：布局轮次里重算 preferred 会与呈现层
    // 容器布局成环——测量值每轮漂移 >0.5pt 时 0.5pt 门限防不住，主线程转圈 10 秒触发
    // 系统 scene-update 看门狗杀进程。故只在宽或滚动区高变化时重算；天气开关/附加栏/图片/
    // 正文/引用等各入口都直接调 updatePreferredContentSize，不走这里，不会丢更新。
    // 首帧：viewDidLoad 已算一次，首个非 0 宽布局再纠正一次（lastLayoutWidth 初值 -1）。
    var lastLayoutWidth: CGFloat = -1
    // 审计 7-9：滚动区高上次值（初值 -1）。键盘升降只动工具栏锚点（keyboardLayoutGuide），
    // view 帧不动、滚动区帧变，故高门跟 scrollView.bounds.height 而非 view 高；
    // 门限 0.5pt，与 updatePreferredContentSize 同款防环口径。
    var lastLayoutHeight: CGFloat = -1

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if DiaryStamp.enabled { stampBoard.layout() }
        if weatherIntro.scene != nil {
            if let scope = weatherIntroContext?.scope, weatherAllowed(in: scope) {
                checkWeatherViewport()
            } else {
                stopWeatherIntro()
            }
        }
        if weatherIntro.pending != nil { playWeatherIntroIfReady() }
        // 草稿 pill 宽度兜底（2026-10-29，同上）：每次布局后按当前标题重算一次宽度
        // 约束常量，约束若在某次布局中被打破也能在下次布局恢复；同值重设不触发重排。
        refreshDraftPillWidth()
        updateToolbarRows(width: toolbarContainer.bounds.width)
        updateToolbarDockHeight()
        let w = view.bounds.width
        // 审计 7-9：视口高也进重算门——键盘升降只动工具栏锚点（keyboardLayoutGuide），
        // view 帧不动、滚动区帧变，旧宽门会把纯高变跳过，正文高滞留旧视口值。
        // 高门限 0.5pt（与 updatePreferredContentSize 同款防环口径）；正文高本身
        // 只改内容高、不改滚动区帧，不成环。
        let h = scrollView.bounds.height
        guard w > 0, w != lastLayoutWidth || abs(h - lastLayoutHeight) > 0.5 else {
            return
        }
        lastLayoutWidth = w
        lastLayoutHeight = h
        updateColumnConstraints()
        // meta 容器按实际宽自排（旋转/分屏/居中列切换后宽度变化，
        // layoutSubviews 按新宽流式重排、高度变化 invalidate），
        // 这里只刷文案终值，不再按行宽手算定宽。
        if metaFlowView.superview != nil { refreshMetaRow() }
        updateHeadlineHeight()
        // P1-18：宽变化时先同步正文区高度再算 sheet 高（updateTextViewHeight 自带
        // 0.5pt 防抖门限，高度不变不赋值，不会与布局轮次成环）。
        updateTextViewHeight()
        updatePreferredContentSize()
        // GIF 覆盖层：宽变（旋转/分屏/居中列切换）后附件位置重算。
        bodyGIFOverlay.update()
        headlineGIFOverlay.update()
        bodyMoodOverlay.update()
        headlineMoodOverlay.update()
        // 引用面板行正文 GIF 跟帧刷新（行宽落位后算附件矩形，签名未变时内部短路）。
        for overlay in quotePanelRowGIFOverlays.values { overlay.update() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshToolbarOrder()
        guard validateInitialHandoffPresentation() else { return }
        metadataRetired = false
        keyboardPageSuspended = false
        // B 修法配套：退场换锚后若页面又出现（仅非交互式退场取消的理论路径），
        // 把底锚换回键盘顶，编辑态布局不受影响；正常首次出现时旗标为 false，无动作。
        if toolbarReanchoredForDismiss {
            toolbarReanchoredForDismiss = false
            toolbarBottomToSafeAreaConstraint?.constant = 0
            toolbarBottomToKeyboardConstraint?.isActive = true
            toolbarBottomToSafeAreaConstraint?.isActive = false
        }
        // GIF 覆盖层：页面回来时恢复播（viewWillDisappear 暂停过才有效）。
        bodyGIFOverlay.setVisible(true)
        headlineGIFOverlay.setVisible(true)
        bodyMoodOverlay.setVisible(true)
        headlineMoodOverlay.setVisible(true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stampBoard.cancel()
        toolbarEditor?.abort()
        songMetaButton.composerVisible = false
        songMetaButton.stopPreview()
        retireRealtimeEditor()
        textView.fusion.cancel()
        handoffVisible = false
        keyboardPageSuspended = true
        invalidateKeyboardTransition()
        invalidateHandoffDonation(clearProof: false)
        weatherIntroVisible = false
        stopWeatherIntro()
        cancelImageReorderPreview()
        if videoPreviewPlayer == nil || videoPreviewOwnerIsClosing() {
            invalidateVideoPreview()
        }
        if isBeingDismissed || isMovingFromParent || parent?.isBeingDismissed == true
            || navigationController?.isBeingDismissed == true {
            attachmentImportBatch = nil
            retireCheckpointPrompt()
        }
        // B 修法：只在真正被 dismiss 时换锚（isBeingDismissed 判定）；
        // 被选图/草稿箱等 modal 盖住时 isBeingDismissed 为 false，不换、不动编辑态布局。
        if isBeingDismissed {
            metadataRetired = true
            invalidateMetadataRequests()
            reanchorToolbarForDismiss()
            // GIF 覆盖层：页面真走时停播（被 modal 盖住时不停）。
            bodyGIFOverlay.setVisible(false)
            headlineGIFOverlay.setVisible(false)
            bodyMoodOverlay.setVisible(false)
            headlineMoodOverlay.setVisible(false)
        }
        // draftTimer 是 0.4s 一次性防抖，到点自释，不在这里失效（否则会丢
        // 一笔待保存的草稿）；deinit 仍保留作兜底。
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || parent?.isBeingDismissed == true || navigationController?.isBeingDismissed == true {
            let callback = onTodayFirstPaperSheetClosed
            onTodayFirstPaperSheetClosed = nil
            callback?(publishedCurrentDraft)
            SceneDelegate.composerClosedForLanguageRefresh()
        }
        if DiaryStamp.enabled, isBeingDismissed || isMovingFromParent { stampBoard.reset() }
        // A fullscreen player itself hides the composer. When its actual
        // presentation or owner disappears, revoke saved playback instead of
        // letting the retained AVPlayer outlive the editing context.
        if videoPreviewUsesSavedMedia {
            if videoPreviewOwnerIsClosing() || videoPreviewPlayer?.presentingViewController == nil
                || videoPreviewPlayer?.isBeingDismissed == true {
                invalidateSavedVideoPreview()
            }
        }
    }

    /// 关闭退场冻结（动效叠加修复 2026-12-21，推荐口径）：退场开始
    /// 把工具栏底锚从键盘顶换成自身 safeArea 底＋当前偏移常量，
    /// 无动画落位——工具栏在页内原位不动、随整页右移，键盘独自
    /// 下滑，不再右滑×下滑走斜线（旧 B 修法 alongside 动画下滑
    /// 正是斜线来源）。正常关页先收键盘再关（dismiss 重写），
    /// 到这里键盘已收、偏移约 0；冻结只兜底不经先收键盘的
    /// 关页路。无键盘时偏移为 0，换锚无可见变化。退场取消回页时
    /// viewWillAppear 换回键盘锚、常量归零。
    func reanchorToolbarForDismiss() {
        guard !toolbarReanchoredForDismiss else { return }
        guard let keyboardConstraint = toolbarBottomToKeyboardConstraint,
              let safeAreaConstraint = toolbarBottomToSafeAreaConstraint else { return }
        toolbarReanchoredForDismiss = true
        // 当前工具栏底边相对 safeArea 底的偏移（键盘立着时为负）。
        safeAreaConstraint.constant =
            toolbarContainer.frame.maxY - (view.bounds.height - view.safeAreaInsets.bottom)
        keyboardConstraint.isActive = false
        safeAreaConstraint.isActive = true
        view.layoutIfNeeded()
    }


    // MARK: - 实时编辑（轻版）
    @objc func retireRealtimeEditor() {
        realtimePresentation = UUID()
        let previous = realtimeSession
        realtimeSession = nil
        pendingRealtime = nil
        deferredRealtimeStart = nil
        previous?.stop()
        realtimeBanner?.isHidden = true
    }

    // Save may assign both id and clientReq, or synchronously begin an
    // exit/switch. Only the final context may start on the next main turn.
    private func realtimeContextChanged() {
        invalidateLightInteractions()
        // 首次保存会分配 id/clientReq，纯自动天气的空篇甚至会当场清回 nil。
        // 这不是换篇。已有草稿的身份变化则立即作废，即使之后又切回同一个 id。
        if let context = weatherIntroContext, context.hadDraft || !acceptsMetadata(context.scope) {
            stopWeatherIntro()
        }
        retireRealtimeEditor()
        let presentation = realtimePresentation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.realtimePresentation == presentation else { return }
            self.startRealtimeEditorIfEligible()
        }
    }

    private var realtimeScope: BearyRealtimeEditorSession.Scope? {
        guard handoffVisible, viewIfLoaded?.window != nil, viewIfLoaded?.isHidden == false,
              UIApplication.shared.applicationState == .active,
              !isBeingDismissed, !closeAfterKeyboardScheduled, !isClosing, !isPublishing,
              !isDraftExitSaving, !publishedCurrentDraft, !initialHandoffRejected,
              realtimeDraftBox == nil, !composerDeviceOnly, editDocumentClearIsCurrent,
              let origin = realtimeOrigin, origin.isCurrent,
              // Blank reset has no stored owner. Its original editor authority
              // still has to match, including generation, even after A→B→A.
              composerOriginAccountId == nil || composerOriginAccountId == origin.accountId,
              currentAccountIdForPublish() == origin.accountId,
              BearyLANSyncEnabled.isEnabled else { return nil }
        let subject: BearyRealtimeEditorSession.Scope.Subject
        if let entry = editingEntry {
            guard entry.isContentVisible, !entry.isDeviceOnly, let id = entry.id, !id.isEmpty else { return nil }
            subject = .entry(id)
        } else {
            guard let id = currentDraftId, !id.isEmpty else { return nil }
            subject = .draft(id, clientReq: draftClientReq)
        }
        return .init(subject: subject, document: draftDocumentIdentity.generation,
                     presentation: realtimePresentation, owner: origin, lanEpoch: BearySyncRouter.lanEpoch)
    }

    func acceptsRealtime(_ session: BearyRealtimeEditorSession) -> Bool {
        realtimeSession === session && session.scope.accepts(realtimeScope,
            subscription: session.subscription, active: realtimeSession?.subscription)
    }

    @objc private func refreshRealtimeEligibility() {
        // 即使从未启动实时编辑，账号代次变化也会撤销天气。
        if let scope = weatherIntroContext?.scope, !acceptsMetadata(scope) { stopWeatherIntro() }
        if let session = realtimeSession, !acceptsRealtime(session) { retireRealtimeEditor() }
        startRealtimeEditorIfEligible()
    }

    func startRealtimeEditorIfEligible() {
        guard realtimeSession == nil, let scope = realtimeScope else { return }
        guard textView.markedTextRange == nil, headlineField.markedTextRange == nil,
              !writingToolsSessionActive else {
            deferredRealtimeStart = realtimePresentation
            return
        }
        deferredRealtimeStart = nil
        let session = BearyRealtimeEditorSession(scope: scope, initialText: committedContent())
        realtimeSession = session
        session.onStateChange = { [weak self, weak session] state in
            guard let self, let session, self.acceptsRealtime(session) else { return }
            self.updateRealtimeBanner(state)
        }
        session.onRemoteOperations = { [weak self, weak session] revision in
            guard let self, let session, self.acceptsRealtime(session), session.accepts(revision) else { return }
            self.pendingRealtime = .init(subscription: session.subscription, revision: revision)
            self.flushRealtimeOperations()
        }
        session.start()
    }

    func updateRealtimeBanner(_ state: BearyRealtimeState) {
        let text: String?
        switch state {
        case .idle, .disconnected:
            text = nil
        case .unpaired:
            text = NSLocalizedString("realtime.unpaired", comment: "")
        case .connecting(let name):
            text = String(format: NSLocalizedString("realtime.connecting", comment: ""), name)
        case .live(let name):
            text = String(format: NSLocalizedString("realtime.live", comment: ""), name)
        }
        guard let text else {
            realtimeBanner?.isHidden = true
            return
        }
        let banner: UILabel
        if let existing = realtimeBanner {
            banner = existing
        } else {
            banner = UILabel()
            banner.font = BearyDynamicType.captionFont()
            banner.textColor = .secondaryLabel
            banner.backgroundColor = .secondarySystemBackground
            banner.layer.cornerRadius = 999
            banner.layer.masksToBounds = true
            banner.textAlignment = .center
            banner.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(banner)
            NSLayoutConstraint.activate([
                banner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
                banner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                banner.heightAnchor.constraint(equalToConstant: 28),
                banner.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
            ])
            realtimeBanner = banner
        }
        banner.text = "  " + text + "  "
        banner.isHidden = false
    }

    @objc private func handleHandoffClear() {
        invalidateHandoffDonation(clearProof: true)
        _ = validateInitialHandoffPresentation()
    }

    @discardableResult
    private func validateInitialHandoffPresentation() -> Bool {
        if let proof = handoffPresentationProof,
           !proof.target.isCurrent || proof.version != BearyDraftStore.currentCommittedVersion()
               || !editDocumentClearIsCurrent {
            initialHandoffRejected = true
        }
        if initialHandoffRejected {
            draftTimer?.invalidate()
            draftTimer = nil
            if isViewLoaded { view.isHidden = true }
            invalidateHandoffDonation(clearProof: true)
            return false
        }
        return true
    }

    func invalidateHandoffDonation(clearProof: Bool) {
        userActivity?.invalidate()
        userActivity = nil
        if clearProof {
            confirmedHandoffProof = nil
            handoffProofGeneration &+= 1
        }
    }

    /// Embedded iPad editors may be hidden without appearance callbacks.
    /// Revocation is explicit; restoring reuses only the current proof, with
    /// no new disk lookup merely because the existing pane became visible.
    func setHandoffPaneParked(_ parked: Bool) {
        handoffVisible = !parked
        if parked {
            stopWeatherIntro()
            invalidateKeyboardTransition()
            retireRealtimeEditor()
            invalidateHandoffDonation(clearProof: false)
        } else {
            startRealtimeEditorIfEligible()
            refreshHandoffDonation()
        }
    }

    private var isHandoffActuallyVisible: Bool {
        guard handoffVisible, isViewLoaded, let window = view.window,
              (window.windowScene?.delegate as? SceneDelegate)?.ownsHandoffRoute == true else { return false }
        var ancestor: UIView? = view
        while let node = ancestor {
            if node.isHidden || node.alpha <= 0 { return false }
            ancestor = node.superview
        }
        return true
    }

    /// A matching string ID alone proves nothing about the live editor's
    /// owner, local clear lifetime, document or actual persisted row.
    func satisfiesHandoffTarget(_ target: BearyHandoffDraftTarget) -> Bool {
        guard isHandoffActuallyVisible, editDocumentClearIsCurrent,
              handoffOrigin?.isCurrent == true, target.isCurrent,
              !isEditMode, !composerDeviceOnly, !isClosing, !isPublishing,
              !isDraftExitSaving, !publishedCurrentDraft,
              let proof = confirmedHandoffProof, proof.target == target,
              draftDocumentIdentity.matches(proof.document),
              proof.version == BearyDraftStore.currentCommittedVersion(),
              currentDraftId == target.draftId, draftClientReq == proof.clientReq else { return false }
        return true
    }

    private func refreshHandoffDonation() {
        guard isHandoffActuallyVisible, editDocumentClearIsCurrent, handoffOrigin?.isCurrent == true,
              !isEditMode, !composerDeviceOnly, !isPublishing, !isClosing, !isDraftExitSaving,
              !publishedCurrentDraft, let proof = confirmedHandoffProof, proof.target.isCurrent,
              draftDocumentIdentity.matches(proof.document),
              proof.version == BearyDraftStore.currentCommittedVersion(),
              currentDraftId == proof.target.draftId, draftClientReq == proof.clientReq else {
            invalidateHandoffDonation(clearProof: false)
            return
        }
        if let activity = userActivity, activity.userInfo?["draftId"] as? String == proof.target.draftId {
            // Repeated split layout passes must not re-donate this same activity.
            return
        }
        invalidateHandoffDonation(clearProof: false)
        let activity = NSUserActivity(activityType: BearyHandoffDraftTarget.activityType)
        activity.title = "Beary"
        activity.userInfo = ["draftId": proof.target.draftId]
        activity.isEligibleForHandoff = true
        userActivity = activity
        activity.becomeCurrent()
    }

    @objc private func handleHandoffCommittedWrite() {
        guard validateInitialHandoffPresentation() else { return }
        guard let previous = confirmedHandoffProof,
              previous.version != BearyDraftStore.currentCommittedVersion() else { return }
        invalidateHandoffDonation(clearProof: true)
        // External store changes revoke the old certificate. Re-issue only
        // if the exact previously proven record remains unchanged.
        requestHandoffProof(target: previous.target, document: previous.document,
            clientReq: previous.clientReq, updatedAt: previous.updatedAt,
            requiredFingerprint: previous.fingerprint, expectedDraft: nil)
    }

    /// Prove the actual committed row in the current document generation.
    /// No disk read per keystroke: only successful saves, document restore
    /// or a committed store revision invalidating the previous certificate.
    func proveHandoffDraft(_ draft: BearyDraft, accountId: Int?) {
        guard editDocumentClearIsCurrent, let origin = handoffOrigin, origin.isCurrent,
              !isEditMode, !draft.deviceOnly, draft.hasContent, !draft.sourcePublished,
              draft.committedReceipt == nil, currentDraftId == draft.draftId,
              let target = BearyHandoffDraftTarget.current(draftId: draft.draftId),
              target.accountId == origin.accountId,
              target.accountId == (accountId ?? SessionManager.localAccountId) else { return }
        let document = draftDocumentIdentity.generation
        if let proof = confirmedHandoffProof, proof.target == target,
           proof.document == document, proof.clientReq == draft.clientReq,
           proof.updatedAt == draft.updatedAt,
           proof.version == BearyDraftStore.currentCommittedVersion() { return }
        invalidateHandoffDonation(clearProof: true)
        requestHandoffProof(target: target, document: document, clientReq: draft.clientReq,
                            updatedAt: draft.updatedAt, requiredFingerprint: nil, expectedDraft: draft)
    }

    private func requestHandoffProof(target: BearyHandoffDraftTarget, document: Int,
                                     clientReq: String, updatedAt: TimeInterval,
                                     requiredFingerprint: Data?, expectedDraft: BearyDraft?) {
        guard editDocumentClearIsCurrent, handoffOrigin?.isCurrent == true,
              target.isCurrent, draftDocumentIdentity.matches(document),
              currentDraftId == target.draftId, draftClientReq == clientReq,
              !composerDeviceOnly, !publishedCurrentDraft else { return }
        handoffProofGeneration &+= 1
        let generation = handoffProofGeneration
        BearyDraftStore.ioQueue.async { [weak self] in
            guard target.isRevisionCurrent else { return }
            let before = BearyDraftStore.currentCommittedVersion()
            let rows = BearyDraftStore.completeExportDrafts(forAccount: target.accountId, requireOwnedFile: true)
            let matches = rows?.filter { $0.draftId == target.draftId }
            let version = BearyDraftStore.currentCommittedVersion()
            guard before == version, matches?.count == 1, let exact = matches?.first,
                  exact.clientReq == clientReq, exact.updatedAt == updatedAt,
                  exact.hasContent, !exact.deviceOnly, exact.committedReceipt == nil,
                  !exact.sourcePublished else { return }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let bytes = try? encoder.encode(exact) else { return }
            let fingerprint = Data(SHA256.hash(data: bytes))
            if let expectedDraft {
                // saveAll canonicalizes quote references. Compare the exact
                // expected durable record, not just an ID/timestamp pair.
                guard let expected = try? encoder.encode(expectedDraft.quoteReferenceOnly),
                      Data(SHA256.hash(data: expected)) == fingerprint else { return }
            }
            guard requiredFingerprint == nil || requiredFingerprint == fingerprint else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.handoffProofGeneration, target.isCurrent,
                      self.editDocumentClearIsCurrent, self.handoffOrigin?.isCurrent == true,
                      version == BearyDraftStore.currentCommittedVersion(),
                      self.draftDocumentIdentity.matches(document), self.currentDraftId == target.draftId,
                      self.draftClientReq == clientReq, !self.composerDeviceOnly,
                      !self.publishedCurrentDraft else { return }
                self.confirmedHandoffProof = HandoffProof(target: target, document: document,
                    version: version, clientReq: clientReq, updatedAt: updatedAt, fingerprint: fingerprint)
                self.refreshHandoffDonation()
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if DiaryStamp.enabled { stampBoard.refresh(self) }
        if !editDocumentClearIsCurrent {
            retireClearedEditDocument()
            return
        }
        if videoPreviewPlayer?.presentingViewController == nil { invalidateVideoPreview() }
        if !validateInitialHandoffPresentation() {
            // A changed store between lookup and presentation cannot show
            // a generic blank/latest draft. No content was loaded or saved.
            let window = view.window
            performDismiss(animated: false) {
                if let window { BearyToast.show(in: window, message: NSLocalizedString("draftbox.load_failed_title", comment: "")) }
            }
            return
        }
        handoffPresentationProof = nil
        composerDidAppear = true
        songMetaButton.composerVisible = true
        #if DEBUG && targetEnvironment(simulator)
        installSongPreviewProbeIfRequested()
        #endif
        weatherIntroVisible = true
        handoffVisible = true
        refreshHandoffDonation()
        maybePresentEditCheckpointPrompt()
        startRealtimeEditorIfEligible()
        BearyLog.debug(tag: "Diag", message: "composer-viewDidAppear")
        // 打开即聚焦正文：编辑器唯一目的就是写，首屏就绪后直接可打字；只做一次，
        // 从选图/弹窗回来不抢焦点；有草稿时光标置末尾，接着写。
        // 与草稿恢复/图片续传无冲突：恢复在 viewDidLoad 已完成，续传是后台任务。
        if !didAutoFocus {
            didAutoFocus = true
            if !textView.text.isEmpty {
                // selectedRange 是 UTF-16 单位，String.count 是字素簇数：
                // 含 emoji 时两者不等（"😀a" 计 2 簇、3 个 UTF-16 单位），
                // 用 .count 会把光标落在正文中间；attributedText.length 即 UTF-16 长。
                textView.selectedRange = NSRange(location: textView.attributedText.length, length: 0)
            } else {
                // 任务2：空白草稿打开就有落笔位置——光标定在正文开头首行，
                // 聚焦后即刻可打字，不先点正文。
                textView.selectedRange = NSRange(location: 0, length: 0)
            }
            textView.becomeFirstResponder()
        }
        // Schedule after first focus has kicked off the real keyboard transition.
        playWeatherIntroIfReady()
        // 87 包修法：转场里被跳过的 setNeedsLayout 在此补一次，让高度 settle；
        // 此时转场已完成，单次布局请求不重入，宽门仍兜底。
        view.superview?.setNeedsLayout()
    }

    // 天气只作正文背后的短暂装饰，不加入 arrangedSubviews，不参与排版或触摸。
    private var weatherIntroFrame: CGRect {
        var frame = textView.frame
        let hint = placeholderLabel.frame
        frame.size.height = min(frame.height, BearyComposerWeatherIntro.requiredSceneHeight(
            width: frame.width, hintWidth: hint.maxX, hintBottom: hint.maxY))
        return frame
    }

    private func invalidateLightInteractions() {
        if let drop = imageDrop, drop.scope != currentPickerPreviewScope() { cancelImageReorderPreview() }
        if let camera = presentedViewController as? BearyLightCamera, !camera.valid() { camera.invalidate() }
    }

    @objc private func weatherWindowResigned(_ note: Notification) {
        guard let window = viewIfLoaded?.window else { return }
        if (note.object as? UIScene) === window.windowScene || (note.object as? UIWindow) === window {
            cancelImageReorderPreview()
        }
        if let scene = note.object as? UIScene, scene === window.windowScene { stopWeatherIntro() }
        if let resigned = note.object as? UIWindow, resigned === window { stopWeatherIntro() }
    }

    // 非全屏 sheet 不一定触发 viewWillDisappear。天气选单的新票据在点选时才产生。
    override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool,
                          completion: (() -> Void)? = nil) {
        stopWeatherIntro()
        super.present(viewControllerToPresent, animated: flag, completion: completion)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        stopWeatherIntro()
        super.viewWillTransition(to: size, with: coordinator)
    }

    func stopWeatherForInput() {
        weatherIntro.recordInput(in: draftDocumentIdentity.generation)
        // A late, unmounted request cannot start over typed text. A mounted
        // decoration keeps its original 2.4s clock and normal teardown.
        if weatherIntro.scene == nil { stopWeatherIntro() }
    }

    func stopWeatherIntro() {
        guard weatherIntroContext != nil || weatherIntroDelay != nil || weatherIntro.pending != nil ||
              weatherIntro.scene != nil || weatherPickerTicket != nil else { return }
        weatherPickerTicket = nil
        weatherIntroContext = nil
        weatherIntroDelay?.cancel()
        weatherIntroDelay = nil
        weatherIntro.cancel()
    }

    // 元数据照常立即更新，只有动效等待系统选单真正关闭。
    func applyPickedWeather(_ key: String?, scope: MetadataScope) -> (() -> Void)? {
        stopWeatherIntro()
        let ticket = UUID()
        weatherPickerTicket = ticket
        weatherIntroContext = (scope, currentDraftId != nil || draftClientReq != nil)
        applyingPickedWeather = true
        selectedWeather = key
        applyingPickedWeather = false
        guard key != nil, weatherPaperIsEmpty, acceptsMetadata(scope) else {
            stopWeatherIntro()
            return nil
        }
        return { [weak self] in
            guard let self, self.weatherPickerTicket == ticket else { return }
            self.weatherPickerTicket = nil
            guard self.selectedWeather == key, let artworkKey = self.weatherIntroArtworkKey,
                  self.weatherContextIsCurrent(in: scope),
                  self.weatherPresentationIsClear(allowPickerDismissal: true) else {
                self.stopWeatherIntro()
                return
            }
            self.weatherIntro.request(artworkKey, offscreen: false)
            self.playWeatherIntroIfReady(afterPicker: true)
        }
    }

    // Keep the persisted/provider key separate from the presentation key.
    // The metadata chip and picker already choose the moon for recorded clear nights.
    private var weatherIntroArtworkKey: String? {
        selectedWeather == "sun" ? clearSkyArtwork : selectedWeather
    }

    private func requestWeatherIntro() {
        stopWeatherIntro()
        guard weatherIntro.allowsAutomaticPlayback(in: draftDocumentIdentity.generation),
              let key = weatherIntroArtworkKey, BearyText.isValidWeatherKey(key),
              !composerDidAppear || weatherIntroVisible else { return }
        let scope = currentMetadataScope()
        guard acceptsMetadata(scope), scope.diaryDay == scope.today else { return }
        weatherIntroContext = (scope, currentDraftId != nil || draftClientReq != nil)
        weatherIntro.request(key, offscreen: false)
        playWeatherIntroIfReady()
    }

    private var weatherPaperIsEmpty: Bool {
        textView.textStorage.length == 0 && headlineField.textStorage.length == 0 &&
            textView.markedTextRange == nil && headlineField.markedTextRange == nil
    }

    // Keep lifetime/ownership/privacy cancellation separate from transient layout.
    // A pending, admitted sample may wait briefly for the foreground editor to
    // be ready, but never bypass these gates or be replayed after a real exit.
    private func weatherContextIsCurrent(in scope: MetadataScope) -> Bool {
        weatherIntroContext?.scope == scope && weatherIntroVisible && handoffVisible && toolbarEditor == nil
            && !keyboardPageSuspended && !closeAfterKeyboardScheduled && !publishedCurrentDraft
            && !editDocumentRetiredByClear && !initialHandoffRejected && !isMovingFromParent && realtimeDraftBox == nil
            && UIApplication.shared.applicationState != .background
            && textView.window?.windowScene?.activationState != .background
            && textView.window?.windowScene?.activationState != .unattached
            && (weatherIntro.scene != nil || weatherPaperIsEmpty) && !writingToolsSessionActive
            && !UIAccessibility.isReduceMotionEnabled && !UIAccessibility.isReduceTransparencyEnabled
            && !BearyPowerState.isConstrained && textView.effectiveUserInterfaceLayoutDirection != .rightToLeft
            && scope.diaryDay == scope.today && acceptsMetadata(scope)
    }

    private func weatherPresentationIsClear(allowPickerDismissal: Bool = false) -> Bool {
        var controller: UIViewController? = self
        while let current = controller {
            if current.isBeingDismissed { return false }
            if let presented = current.presentedViewController {
                // Only the explicit picker completion may wait for its sheet
                // to detach. An unrelated presentation is still terminal.
                if !allowPickerDismissal || !presented.isBeingDismissed { return false }
            }
            controller = current.parent
        }
        return true
    }

    private func weatherAllowed(in scope: MetadataScope) -> Bool {
        guard weatherContextIsCurrent(in: scope), weatherPresentationIsClear(),
              let window = textView.window, window.isKeyWindow,
              window.windowScene?.activationState == .foregroundActive,
              UIApplication.shared.applicationState == .active else { return false }
        var ancestor: UIView? = textView
        while let node = ancestor {
            if node.isHidden || node.alpha <= 0 { return false }
            ancestor = node.superview
        }
        return true
    }

    private func playWeatherIntroIfReady(afterPicker: Bool = false) {
        guard weatherIntroDelay == nil, let key = weatherIntro.pending, weatherIntroVisible, didAutoFocus else { return }
        guard let scope = weatherIntroContext?.scope, weatherIntroArtworkKey == key, BearyText.isValidWeatherKey(key),
              weatherContextIsCurrent(in: scope), weatherPresentationIsClear(allowPickerDismissal: afterPicker) else {
            stopWeatherIntro()
            return
        }

        let loader = weatherLoader
        let delay: UInt64 = afterPicker ? 40 : 100
        weatherIntroDelay = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay * 1_000_000)
                // Keep this one-shot wait bounded. The keyboard flag may be
                // clear before the sheet/window and its actual visible rect settle.
                // Every iteration revalidates the admitted key and document.
                for _ in 0..<12 {
                    guard !Task.isCancelled else { return }
                    guard self?.weatherIntro.pending == key, self?.weatherIntroArtworkKey == key,
                          self?.weatherContextIsCurrent(in: scope) == true,
                          self?.weatherPresentationIsClear(allowPickerDismissal: afterPicker) == true else {
                        self?.stopWeatherIntro()
                        return
                    }
                    if self?.weatherAllowed(in: scope) == true, self?.weatherFitsViewport == true { break }
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
            } catch { return }
            guard !Task.isCancelled else { return }
            guard self?.weatherIntro.pending == key, self?.weatherIntroArtworkKey == key,
                  self?.weatherAllowed(in: scope) == true, self?.weatherFitsViewport == true else {
                self?.stopWeatherIntro()
                return
            }
            let prepared = await loader.prepare(key)
            guard !Task.isCancelled else { return }
            var stagedWind: CALayer?
            if let prepared, prepared.key == "wind" {
                guard self?.weatherIntro.pending == key, self?.weatherIntroArtworkKey == key,
                      self?.weatherAllowed(in: scope) == true, self?.weatherFitsViewport == true else {
                    self?.stopWeatherIntro()
                    return
                }
                do {
                    #if DEBUG && targetEnvironment(simulator)
                    stagedWind = try await BearyComposerWeatherIntro.stageWind(prepared, afterBatch: self?.weatherBatchProbe)
                    #else
                    stagedWind = try await BearyComposerWeatherIntro.stageWind(prepared)
                    #endif
                } catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            self.weatherIntroDelay = nil
            guard let prepared, self.weatherIntro.pending == key, self.weatherIntroArtworkKey == key,
                  self.weatherAllowed(in: scope), self.weatherFitsViewport else {
                self.stopWeatherIntro()
                return
            }
            self.beginWeatherIntro(prepared, stagedWind: stagedWind)
            #if DEBUG && targetEnvironment(simulator)
            if let stagedWind { self.weatherMountProbe?(stagedWind) }
            #endif
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    // 只在离线种子编辑器运行。用现有控件的测试标识报告结果，不增加无障碍元素。
    private var weatherBatchProbe: ((CALayer, CFTimeInterval) -> Void)?
    private var weatherMountProbe: ((CALayer) -> Void)?

    private func installWeatherInputProbeIfRequested() -> Bool {
        guard BearyScreenshotSeed.isSeedEnabled, BearyScreenshotSeed.requestedPage == .composer,
              SessionManager.shared.currentUser?.id == BearyScreenshotSeed.seedUserId,
              let mode = ProcessInfo.processInfo.arguments.first(where: {
                  ["-WeatherClearTitle", "-WeatherMidBatch", "-WeatherMounted"].contains($0)
              }), weatherPaperIsEmpty, weatherIntro.allowsAutomaticPlayback(in: draftDocumentIdentity.generation)
        else { return false }
        if mode == "-WeatherClearTitle" {
            setHeadlineText("73192")
            headlineClearHitButton.addAction(UIAction { [weak self] _ in
                // 等同一按钮的原有清除动作完成后，模拟地点天气回填，不发起定位或请求。
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.weatherPaperIsEmpty, self.weatherIntroContext == nil,
                          self.weatherPickerTicket == nil else { return }
                    self.selectedWeather = self.selectedWeather == "rain" ? "snow" : "rain"
                    guard self.selectedWeather != nil,
                          !self.weatherIntro.allowsAutomaticPlayback(in: self.draftDocumentIdentity.generation),
                          self.weatherIntro.pending == nil, self.weatherIntroDelay == nil,
                          self.weatherIntro.scene == nil else { return }
                    self.textView.accessibilityIdentifier = "weather.silent"
                }
            }, for: .touchUpInside)
        }
        if mode == "-WeatherMidBatch" {
            weatherBatchProbe = { [weak self] paper, _ in
                guard let self, paper.sublayers?.count == 11, paper.superlayer == nil,
                      let work = self.weatherIntroDelay else { return }
                self.textView.insertText("7")
                guard work.isCancelled else { return }
                Task { @MainActor [weak self] in
                    await work.value
                    guard paper.superlayer == nil, paper.sublayers?.count == 11 else { return }
                    self?.verifyWeatherInputProbe()
                }
            }
        } else {
            weatherMountProbe = { [weak self] paper in
                DispatchQueue.main.async { [weak self] in
                    guard let self, let scene = self.weatherIntro.scene, paper.superlayer === scene,
                          scene.superlayer === self.contentStack.layer, paper.sublayers?.count == 43 else { return }
                    if mode == "-WeatherClearTitle" {
                        self.textView.accessibilityIdentifier = "weather.manual"
                    } else {
                        self.textView.insertText("7")
                        guard scene.superlayer === self.contentStack.layer else { return }
                        Task { @MainActor [weak self, weak scene] in
                            try? await Task.sleep(nanoseconds: 150_000_000)
                            guard let self, let scene, self.weatherIntro.scene === scene,
                                  scene.superlayer === self.contentStack.layer else { return }
                            try? await Task.sleep(nanoseconds: 1_950_000_000)
                            guard self.weatherIntro.scene === scene, scene.superlayer === self.contentStack.layer else { return }
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            guard self.weatherIntro.scene == nil, scene.superlayer == nil else { return }
                            self.stopWeatherIntro()
                            self.verifyWeatherInputProbe()
                        }
                    }
                }
            }
        }
        // 回填本身不能被当成编辑，否则清除用例会误通过。
        if weatherIntro.allowsAutomaticPlayback(in: draftDocumentIdentity.generation) {
            weatherChipButton.accessibilityIdentifier = "weather.pick"
        }
        return true
    }

    private func verifyWeatherInputProbe() {
        guard selectedWeather == "wind", textView.text == "7", textView.selectedRange == NSRange(location: 1, length: 0),
              weatherIntroContext == nil, weatherPickerTicket == nil,
              weatherIntro.scene == nil, weatherIntro.pending == nil, weatherIntroDelay == nil,
              !weatherIntro.allowsAutomaticPlayback(in: draftDocumentIdentity.generation) else { return }
        textView.deleteBackward()
        guard weatherPaperIsEmpty else { return }
        selectedWeather = "snow"
        guard weatherIntro.pending == nil, weatherIntroDelay == nil, weatherIntro.scene == nil else { return }
        textView.accessibilityIdentifier = "weather.interrupted"
    }
    #endif

    private func weatherRectsMatch(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        // Auto Layout may settle a fractional physical pixel after mounting.
        let tolerance = 0.5 / max(1, textView.window?.screen.scale ?? traitCollection.displayScale)
        return abs(lhs.minX - rhs.minX) <= tolerance && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance && abs(lhs.height - rhs.height) <= tolerance
    }

    private var weatherFitsViewport: Bool {
        let rect: CGRect
        if let scene = weatherIntro.scene {
            // Keep the admitted weather clock running when ordinary text
            // changes move the body. Do not reshape or restart its paper.
            let body = textView.frame
            let reference = CGRect(origin: scene.frame.origin,
                                   size: CGSize(width: body.width, height: scene.frame.height))
            guard let mountedPaper = scene.sublayers?.first, scene.superlayer === contentStack.layer,
                  weatherRectsMatch(scene.frame, reference) else { return false }
            let next = CGRect(origin: body.origin, size: scene.frame.size)
            rect = mountedPaper.frame.offsetBy(dx: next.minX, dy: next.minY)
            guard body.contains(rect) else { return false }
            if !weatherRectsMatch(scene.frame, next) {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                scene.frame = next
                CATransaction.commit()
            }
        } else {
            let hint = placeholderLabel.frame
            let frame = weatherIntroFrame
            guard !keyboardAnimationInFlight, !hint.isEmpty,
                  let paper = BearyComposerWeatherIntro.paperFrame(in: frame, hintWidth: hint.maxX,
                                                                   hintBottom: hint.maxY) else { return false }
            rect = paper.offsetBy(dx: frame.minX, dy: frame.minY)
        }
        guard let window = textView.window, !scrollView.isDragging, !scrollView.isDecelerating,
              scrollView.bounds.contains(contentStack.convert(rect, to: scrollView)) else { return false }
        let visibleRect = contentStack.convert(rect, to: window)
        if let keyboard = weatherKeyboardScreenFrame,
           window.screen.coordinateSpace.convert(keyboard, to: window).intersects(visibleRect) { return false }
        return window.bounds.contains(visibleRect)
    }

    // 滚动回调仅在动画存在时做几何检查，不读取账号或重排文本。
    func checkWeatherViewport() {
        if weatherIntro.scene != nil, !weatherFitsViewport { stopWeatherIntro() }
    }

    private func beginWeatherIntro(_ prepared: BearyComposerWeatherIntro.Prepared, stagedWind: CALayer?) {
        let hint = placeholderLabel.frame
        let frame = weatherIntroFrame
        weatherIntro.play(prepared, stagedWind: stagedWind, in: contentStack.layer, below: textView.layer, frame: frame,
                          hintWidth: hint.maxX, hintBottom: hint.maxY,
                          empty: weatherPaperIsEmpty, today: currentDiaryDateKey() == diaryTodayKey(),
                          active: weatherIntroVisible, reduceMotion: UIAccessibility.isReduceMotionEnabled ||
                              UIAccessibility.isReduceTransparencyEnabled,
                          constrained: BearyPowerState.isConstrained,
                          rightToLeft: textView.effectiveUserInterfaceLayoutDirection == .rightToLeft,
                          dark: traitCollection.userInterfaceStyle == .dark)
    }

    deinit {
        weatherIntroDelay?.cancel()
        realtimeSession?.stop()
        videoPreviewStatusObservation?.invalidate()
        videoPreviewPlayer?.player?.pause()
        videoPreviewPlayer?.player = nil
        draftTimer?.invalidate()
        pendingUndoTimer?.invalidate()
        for token in weatherIntroObservers { NotificationCenter.default.removeObserver(token) }
        NotificationCenter.default.removeObserver(self)
        BearyOneShotLocation.onReducedAccuracy = nil
    }

    // MARK: - 引用面板 qp-mode（网页 qpEnterMode/qpExitMode 同款整编形态：

    /// 面板行与日记的并行映射（行按钮按顺序与 entries 对应，渲染时同步重建）。
    var quotePanelRowEntries: [Entry] = []
    var quotePanelRowButtons: [UIButton] = []
    /// 引用面板行正文内联 GIF 覆盖层（卡片同款）：按行按钮登记，行摘掉时清理。
    var quotePanelRowGIFOverlays: [ObjectIdentifier: BearyInlineGIFOverlay] = [:]
    /// 审计 P2-24：引用面板已播入场行的键集（搜索页 lastResultRowKeys 同口径）——
    /// 换 tab 重建时只播新 key 行，已播行不重播；面板每次打开时清空（见 setQuotePanelOpen）。
    var quotePanelAnimatedRowKeys: Set<String> = []
    /// 动效叠加修复（2026-12-21）：引用 sheet 进场转场落定标记——
    /// 转场期间渲染的行只落终值不播错峰（sheet 上滑即入场），
    /// present 完成回调置真后新行（搜索/加载更多）才错峰。
    var quoteSheetEntranceSettled = false

    // MARK: - 底部元信息行与选地点面板（2026-11-18 定位重做，预览 v2）

    /// 引用面板行天气图标覆盖层（BearyEmoteView，底层静态图作 fallback）。
    var quoteWeatherEmoteViews: [BearyEmoteView] = []

    // MARK: - 裁剪调整（C11：点缩略图主体进页；确认替换、取消不动）


    /// Mantis 裁剪回调转接的持有：delegate 是 weak，须强持有直到回调跑完，
    /// 回调结束由 onFinished 清掉（见下方 presentCropEditor）。
    var mantisCropHandler: BearyMantisCropHandler?
}


// 注：
// 1. 天气（weather）：图标 + 名 chip，首项“无”，选中墨色边框（无底，与网页 wx-chip.on 同款），
//    再点已选项不取消；publish 传 weather；不选不传（服务端 validWeather 对缺失值置 null，
//    与网页同口径）。publishEntry 同步补齐 quote_id/published/mentioned_user_id
//    （默认参数，旧调用点不受影响）。天气图标见 icon_wx_<key>（与网页 WX_ICON 同款）。
// 2. @：新建模式只选一人（搜索接口 users 组），仅已选 chip（空态虚线钮已删）；
//    @ 提醒无按篇开关；编辑模式可改选可清除（PUT 带 mentioned_user_id，清除发 clearMentioned）。
//    引用：qp-mode 面板三 tab（我的日记 timeline / 赞过的 liked / 收藏的 saved），行是完整
//    lite 卡（头像 40 + 名 + 日期 + 全文 + 118 图片条；Plus 皇冠已取消显示）；服务端
//    validQuoteId 只接受本人日记，非本人 picks 仍会被服务端静默丢弃（与网页行为一致）；
//    编辑模式引用可改可删（PUT 带新 quote_id，删为空时服务端按 null 写）；内容为空的引用
//    视为已删，不回填、保存时即丢弃（与网页编辑同款）。
// 3. 编辑模式：init(entry:) 进入；正文/心情/天气/图片/引用/@ 可改；不读不写 beary_draft_v3（
//    scheduleDraftSave/saveDraftNow 在编辑模式直接 return）；取消时不删原日记，直接关（决议第 4 项 B）；
//    保存走 PUT，编辑不限时（2026-12-08 Li 定去掉发布后 1 小时限制，
//    服务端 PUT 亦无时限校验），与可见性无关；
//    成功后删本轮新选图的本地文件（原日记的图 localFile 为 nil，不受影响），失败不删、留着重试。
// 4. 草稿 v3 多槽：正文/心情/图片/天气/@/引用全部进草稿，杀 App 后原样恢复；
//    发布成功与丢弃只清本篇（currentDraftId），不碰其他篇。
// 5. 发布/保存无确认弹框（决议第 3 项 B）：点发布/保存直接发；有失败图时 toast 拦截不发（决议第 5 项 A）。
// 6. 超 2000 字红字提示用 BearyColors.destructiveText，字数圆环仍走 BearyColors.red 同步变红；
//    图片 × 衬底用 BearyColors.imageScrim（固定深色半透明，深色下 ink 是近白、白字会看不清）；
//    上传失败图为行内红底块（红 10% 底 + “上传失败，点按重试”），发布时有失败图 toast 拦截不发。
//    其余白字只出现在恒定橙底上（心情 chip 回退名）与墨底上（发布 pill），浅深皆可读。
// 8. C1：段落顺序改为正文 → 已选 Chip 行 → 图片 → 状态行 → 引用 → 规则框；
//    工具栏贴键盘上方，心情/天气/@ 为工具栏上方单行选择条（旧附加选项栏已删）；
//    草稿 pill 计数按 v3 多槽篇数，0 篇时只留“草稿”二字、计数段隐藏；
//    引用面板为网页 qp-mode 整编形态（打开只留面板、发布钮隐藏、取消变“返回”只退面板、
//    进出保存/恢复滚动位置、每 tab 缓存 + 序号守卫、选篇立即落盘）。
//    草稿箱弹层 BearyDraftBoxViewController 与熊图 BearyEmoteImages 均由其他代理新建文件提供，
//    本文件只调用、不定义；两者未落地前本文件单独编译会缺符号，待齐套后由 CI 验证。
// 3. 图片 × 只移除本地与 key 列表，不调服务端；未发布的孤 key 残留是已知可接受项；
//    C11：× 改为删后 10 秒撤销（单槽缓冲，到期/顶替/发布/取消/切草稿时提交删除）。
// 4. 草稿 v3（BearyDraftFiles.swift）：v2 字段 + 天气 + 写给 + 引用快照，每篇独立 draftId，
//    多篇存一个 v3 数组文件（updatedAt 倒序），JSON 文件原子写；
//    旧 v2 单槽首次读取迁入 v3（有内容才迁），成功后删旧 v2 文件；
//    v1 草稿首次读取迁移为无本地文件的 key 项，走远程图显示。
// 5. 丢弃草稿 / 发布成功会删本地图片文件；服务端孤 key 无删除接口，残留是已知可接受项。
// 6. 发布时有上传失败的图片 toast 拦截不发（防静默丢图）；离线/网络错误文案为“网络不可用，
//    已保存为草稿，联网后可重试”，失败一律保留草稿。
// 7. 第四项：键盘跟随 WillChangeFrame（旋转/表情键盘/悬浮键盘拖动）；打开编辑器自动聚焦一次，
//    有草稿时光标置末尾；选图按选择顺序占位插入（.ordered + 先建项后填图），读图失败直接移除占位项。
