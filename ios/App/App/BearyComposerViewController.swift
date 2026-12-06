import UIKit
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// ===== beary 原生编辑器（第二阶段 + 主线闭环第一块 + 网页对齐批）=====
// 只负责写日记：正文 + 心情 + 天气 + @ + 引用 + 图片（上限 9 张）。
// 编辑模式复用同一界面：正文/心情/天气/图片/引用/@ 可改，
// 不走新日记草稿流（不读不写 beary_draft_v3、不复用新篇 client_req）。
// iCity：新建默认私密（顶栏可见性钮点开菜单直选：私密/仅好友/公开/限时，编辑模式隐藏）；
// 限时行已删（2026-10-31）：限时态即公开语义，ephemeral=1 发出后服务端 24 小时后转私密，无日期行。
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
private final class BearyBodyTextView: UITextView {
    /// 正文编辑器恒定的行高倍数，由 Composer 在 buildTextArea 里与 typingAttributes
    /// 用同一个 bodyParagraph 一并设定；本类只用于正文编辑器，倍数恒定。
    var fixedLineHeightMultiple: CGFloat?

    /// 粘贴拦截（规范 v15 §三）：无记号的图片附件不插入，
    /// 不留到保存时再丢。默认粘贴会把照片／截图当附件插进正文，保存时
    /// inlinePlainText 又把无记号附件直接丢掉（见 BearyText.inlinePlainText），
    /// 用户写完才发现图没了。带 [mood:]/[gif:] 记号的附件
    /// （inlineMoodKeyAttribute／inlineGifKeyAttribute）按原记号还原，不动；
    /// 纯文本粘贴不动。
    /// 做法：先让系统完成粘贴，再扫描本次插入区间，把无记号附件删掉
    /// （同一 undo 组内，撤销即回到粘贴前，不会把图“撤销回来”）。
    override func paste(_ sender: Any?) {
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

/// U3：编辑器工具栏六钮专用热区钮（图片／定位／表情／@／引用／标签）。
/// 根因：七钮视觉帧 24pt，父类 BearyHit44Button 对称各扩 10pt 至 44pt；
/// 工具行间距 16 时中心距 24+16=40 < 44，相邻热区重叠 4pt，窄屏间距压到 8 时
/// 中心距 32、重叠 12pt，交界处点按落到后加的右钮。
/// 修法：横向扩量改由工具行间距实时给定（maxSideExpansion = 间距 / 2），
/// 相邻热区宽 = 24 + 间距 = 中心距，恰好相接、不互叠；纵向仍扩满 44
/// （工具行高 ≥44，纵向无相邻钮可叠）。视觉帧、图标、顺序、目标动作一律不动；
/// 仅七个工具钮用本类，顶栏／重试等其余 Hit44 钮不受影响。
/// 按压反馈仍走原 bearyAddPressFeedback（只走 transform／opacity），
/// 本类不新增交互面，不涉及 tap 高亮与焦点描边。
/// D6：向外（朝屏幕边缘）的扩量钳制在工具行边界内，不超出屏幕边缘；
/// 向内（朝工具行中心）的扩量不变；cap（间距/2）不动。首钮左侧、末钮右侧
/// 贴行边时该侧扩量收为行边到钮边的距离（首钮为 0），其余钮不受影响。
private final class BearyComposerToolButton: BearyHit44Button {
    /// 横向单侧最大扩量，由 setToolbarToolRowSpacing 随工具行间距同步；
    /// 默认 8 = 默认间距 16 的一半。
    var maxSideExpansion: CGFloat = 8
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx: CGFloat = bounds.width < 44 ? min((44 - bounds.width) / 2, maxSideExpansion) : 0
        let dy: CGFloat = bounds.height < 44 ? (44 - bounds.height) / 2 : 0
        if dx == 0 && dy == 0 { return super.point(inside: point, with: event) }
        var leftDx = dx
        var rightDx = dx
        if let row = superview {
            leftDx = min(dx, max(0, frame.minX - row.bounds.minX))
            rightDx = min(dx, max(0, row.bounds.maxX - frame.maxX))
        }
        return bounds.inset(by: UIEdgeInsets(top: -dy, left: -leftDx, bottom: -dy, right: -rightDx)).contains(point)
    }
}

final class BearyComposerViewController: UIViewController, UITextViewDelegate, PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate, UIGestureRecognizerDelegate {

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

    // MARK: - 编辑模式

    /// 非 nil 即编辑模式：回填正文/心情/天气/图片/@；引用可改可删。
    private var editingEntry: Entry?
    /// 编辑冲突基线：打开编辑器时服务端返回的 updated_at（毫秒）；保存时原样带上，
    /// 服务端比对不上即回 409。补拉／看另一版后以新版值刷新；缺值（旧数据无值）即不比对。
    private var editBaselineUpdatedAt: Int?
    /// 冲突后已把当前版存进编辑检查点：回填后防抖／退出无改动时须留住它（不清检查点），
    /// 下次打开才能经恢复提示找回；成功保存／明确丢弃时复位。
    private var editConflictCheckpointKept = false
    private var isEditMode: Bool { editingEntry != nil }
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
    private let weatherOrder: [String] = [
        "sun", "cloud", "cloudy", "rain", "snow", "fog", "thunder", "wind", "night",
    ]

    /// 引用 lite 卡状态：展示用字段（作者/头像/图片/是否公开供 lite 卡用），不存整条 Entry。
    /// imgDims 只供 lite 卡图片条按原图比例定宽（面板选篇时取 Entry.imgDims；编辑锁定
    /// 的 Quote 结构本身无尺寸字段，故为 nil，走 118 兜底宽，不另发明尺寸来源）。
    private struct SelectedQuote {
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
        /// 补缺 P3-41：此处存“上次已知有效可见性”（过期即私密），非服务端 is_public 原值；
        /// 新选与恢复校验以 BearyEphemeral.isEffectivelyPublic 写入；编辑态锁定同样
        /// 走有效态（审计 2026-11-02 第十节：Quote 已补 ephemeral_until 字段）。
        let isPublic: Bool?
        /// 审计 2026-11-02 第十节：来源可见性三档与限时到期戳（草稿往返保留，
        /// 还原时据此重算有效态，不再只凭原始 isPublic）。
        let visibility: String?
        let ephemeralUntil: Int?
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
        /// 不含带默认值的 visibility/ephemeralUntil/isUnavailable，故 #632 新增的
        /// 5 处 15 参构造编译不过；此处显式 init 把三字段放末尾并给默认值，新旧
        /// 6 处构造全兼容。
        init(entryId: String, content: String, createdAt: Int?, authorName: String?, authorAvatar: String?, authorId: Int?, isMine: Bool?, authorHandle: String?, images: [String], isPublic: Bool?, publishAt: Int?, imgDims: [String: [Int]]?, isDeleted: Bool, visibility: String? = nil, ephemeralUntil: Int? = nil, isUnavailable: Bool = false, isPendingVerification: Bool = false) {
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
            self.ephemeralUntil = ephemeralUntil
            self.publishAt = publishAt
            self.imgDims = imgDims
            self.isDeleted = isDeleted
            self.isUnavailable = isUnavailable
            self.isPendingVerification = isPendingVerification
        }
    }

    private static let bodyLimit = BearyCharLimit(5000)
    private static let maxImages = 9

    // MARK: - 状态

    /// 标签完整版（2026-11-18）：本篇选中的标签列（原序保留）；编辑回填、
    /// 草稿保存/恢复、检查点保存/恢复、发布快照均走本字段。
    private var selectedTags: [String] = [] {
        didSet { editorEditVersion += 1 }
    }
    /// 编辑原篇的标签列（首次回填时拍定；PUT 只在 selectedTags 与它不同时发 tags）。
    private var originalTags: [String] = []
    /// 插入式图片的上次焦点框：点选表情钮/弹出框选项时焦点可能已被
    /// 拾取动作带走，单靠 isFirstResponder 会误判；本字段记最后一次
    /// 获焦的框（标题/正文），兜底时仍插到上次光标所在的框。
    private enum ComposerInput { case headline, body }
    private var lastFocusedComposerInput: ComposerInput?
    private var selectedWeather: String? {
        didSet { editorEditVersion += 1 }
    }
    /// 天气气温（摄氏度整数）：自动填后才有值；无天气类型时为空。
    private var selectedTemperature: Int? {
        didSet { editorEditVersion += 1 }
    }
    /// 当地天气取数代次：选新地点/切草稿/重置空白时旧回包过期作废，不覆盖
    /// 新一次的结果；再选地点会重新取数（代次再 +1）。
    private var weatherFetchGeneration = 0
    /// 批 E 编辑器位置：已确认的位置（两段文本＋经纬度，2026-11-14 Li 定改存经纬度）。
    /// nil = 未定位；选地点面板里点 × 清除，失败不改本值（已确认过的位置
    /// 不被失败清掉；从未确认过时底部元信息行即隐藏 = 未定位态）。
    private var selectedLocation: DiaryLocation? {
        didSet { editorEditVersion += 1 }
    }
    /// 批 E 编辑态原位置快照（setupEditContent 首次回填时记下）：PUT 时与终态比对，
    /// 未动省略、改选发新值、清除发显式 null；新建模式恒为 nil。
    private var originalLocation: DiaryLocation?
    /// 新建模式的 @ 对象（编辑模式经 selectedRecipient 改选，见 refreshRecipientRow 编辑分支）。
    private var selectedRecipient: SearchUser? {
        didSet { editorEditVersion += 1 }
    }
    /// 新建模式的引用（编辑模式不用它，引用锁定，见 lockedQuote）。
    private var selectedQuote: SelectedQuote? {
        didSet { editorEditVersion += 1 }
    }
    /// 编辑模式原 @ 展示名（未动时回填展示；改选/清除后以 selectedRecipient/editMentionCleared 为准）。
    private var lockedRecipientName: String?
    /// 编辑模式原 @ 用户 id（未动时 PUT 省略 mentioned_user_id，服务端保留原值）。
    private var lockedMentionedUserId: Int?
    /// 编辑模式已清除 @（且未重新选人）：PUT 显式清 mentioned_user_id。
    private var editMentionCleared = false
    /// iCity：新建编辑器可见性初值硬编码私密（false），不读 UserDefaults、不记住上次选择。
    private var selectedVisibilityPublished = false {
        didSet { editorEditVersion += 1 }
    }
    /// 好友第一期：仅好友档（与 published/ephemeral 互斥三态之一；限时恒公开，
    /// 故仅好友与限时互斥：菜单直选任一档即定格该档，不经过中间档）。
    private var selectedVisibilityFriends = false {
        didSet { editorEditVersion += 1 }
    }
    /// 顶栏菜单的限时档：true 恒与 published=true 同行（限时即公开语义）；
    /// 切到私密或普通公开时即清掉，不残留（见 applyVisibilityChoice）。
    private var isEphemeral = false {
        didSet { editorEditVersion += 1 }
    }
    /// 编辑模式的引用：初始为原值，可改可删（网页 PUT 同款：body 带新 quote_id；
    /// 删为空时 updateEntry 省略 quote_id，服务端按 null 写，旧引用即清掉）。
    private var lockedQuote: SelectedQuote?
    /// 引用规则简化存量提示：本编辑器实例内只弹一次；setupEditContent 时若尚未
    /// appear 则先挂起（viewDidAppear 里补弹），补拉回填后已 appear 则当场弹。
    private var storedQuotePromptShown = false
    private var storedQuotePromptPending = false
    private var composerDidAppear = false
    /// 编辑回填补拉单篇只做一次（quote 体缺失时）：避免已删引用（gone 只有 id、无正文）
    /// 补拉后仍无正文时反复请求。
    private var editQuoteFetchAttempted = false
    /// 编辑回填补拉失败态：true 时编辑器留在页上、引用区露“加载失败 + 重试”行，
    /// 保存钮禁用（此时 lockedQuote 与图片条尚未回填，PUT 会误清原引用与原图，
    /// 故禁发）；点重试重新补拉，成功后清掉并走正常回填。失败不再关编辑器。
    private var editQuoteFetchFailed = false
    /// 编辑回填补拉在途态：true 时引用区失败行暂隐（防重复点重试）、保存钮同样
    /// 禁用（回填未完成时 PUT 同样会误清原引用与原图）；成功或失败回落时清掉。
    private var editQuoteFetchInFlight = false
    /// 检查点引用换篇恢复失败后待重试的被引篇 id（restoreCheckpointQuote
    /// 失败时记下，成功时清掉；用户手动改引用时清掉并连同 editQuoteFetchFailed
    /// 一并复位，防重试拉回已放弃的旧篇）。didTapRetryEditQuoteFetch 凭它
    /// 区分两种失败：有值 → 重拉检查点引用；为空 → 重拉被编日记补引用体。
    private var pendingCheckpointQuoteId: String?
    /// C1：工具栏上方选择条：同一时刻最多展开一条（写给），nil=全部收起。
    /// 心情/天气旧条带已删（见下），入口只走天气尖角弹出框（心情入口已删），不再走本值；
    /// 旧附加栏三态随双重入口删除而整组拆除，不再有“附加栏撑着显示天气行”的压制状态机。
    private enum ToolStrip {
        case recipient
    }
    private var activeToolStrip: ToolStrip?
    /// C11：删图撤销缓冲（单槽，只留最近一次删除）：项本身不改字段（key/localFile/
    /// uploading/failed 原样保留），本地文件在提交前不删；10 秒内点撤销即按原位恢复。
    private struct PendingRemovedImage {
        let item: ComposerImageItem
        let index: Int
    }
    private var pendingRemovedImage: PendingRemovedImage?
    private var pendingUndoTimer: Timer?
    /// C11：撤销保留时长（秒）。到期未撤销即彻底删除：本地文件删除、key 丢弃（不调
    /// 服务端，与旧直接删除同款孤 key 口径），撤销入口随之消失。
    private static let imageUndoSeconds: TimeInterval = 10
    /// 草稿 pill / 写给选人钮的 present 在途标记（与 presentedViewController 守卫并用，防连点叠页）。
    private var isDraftBoxPresenting = false
    private var isRecipientPickerPresenting = false
    /// 图片编码走的后台串行队列（主线程只更新 UI）。
    /// 草稿整库读写不另起队列：一律走 BearyDraftStore.ioQueue（与草稿箱的
    /// saveAsync/deleteAsync 同一串行队列），旧读回写不再跨队列交错、不会把已删
    /// 草稿复活；写盘本身已是原子替换。
    private let imagePrepQueue = DispatchQueue(label: "beary.composer.imagePrep", qos: .userInitiated)
    /// R22-#6：上传状态统一同步边界。uploadGeneration / uploadAccountId /
    /// uploadTask 的一切读写都走这把锁：主线程取消与后台队列递增不再各改
    /// 各的；编码完成后的起传门控（校验 + 建任务）在同一把锁内原子完成，
    /// 取消无法插进校验与建任务之间。锁内只做整数校验与任务创建，不调用
    /// 任何会回主线程或重入本锁的代码；authAccountId 的读（authStateQueue
    /// 的 sync）不回调编辑器，无死锁环。
    private let uploadStateLock = NSLock()

    /// 发起一次上传：发新令牌（代次 +1）并绑定当前鉴权账号，返回发起时
    /// 捕获的（代次，账号）。调用方把令牌带进编码闭包，编码完成后传给
    /// uploadPrepared 作起传门控；令牌在编码期间被取消作废即不起传。
    private func issueUploadToken(for item: ComposerImageItem) -> (generation: Int, accountId: Int?) {
        let accountId = BearyAPI.shared.authAccountId
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        item.uploadGeneration += 1
        item.uploadAccountId = accountId
        return (item.uploadGeneration, accountId)
    }

    /// 锁内读当代次（回包认领用）。
    private func lockedUploadGeneration(of item: ComposerImageItem) -> Int {
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        return item.uploadGeneration
    }

    /// 锁内清任务句柄（回包认领后）。
    private func lockedClearUploadTask(of item: ComposerImageItem) {
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        item.uploadTask = nil
    }
    private var draftClientReq: String?
    /// 日记时区（2026-11-21 v21 §二，17:02 Li 改）：创建草稿时的设备时区 IANA 标识，
    /// 草稿创建时取一次、之后全程复用（与 clientReq/draftId 同款“创建时生成”口径）；
    /// 从箱内/恢复打开时取草稿存下的值，无记录的旧草稿为 nil、发布时取设备时区回落。
    private var draftTimeZoneName: String?
    /// 当前正在写的草稿篇 id（v3 多槽键）：恢复/从箱打开时取该篇 draftId，
    /// 首次保存时生成；发布成功与丢弃只删这一篇，不碰其他篇。
    private var currentDraftId: String?
    /// 审计 P1-9：箱内删“正在写”草稿时被清掉的 draftId（onDeleteCurrentDraft 处记下），
    /// 供箱内撤销恢复时比对——只绑回正是这一篇的恢复，防串篇；新篇接管/重开/发布重置时清掉。
    private var clearedCurrentDraftId: String?
    /// 2026-11-14 点仍要关闭后已删草稿复活修：本编辑器打开以来、经草稿箱
    /// 删盘成功的草稿 id 集合（盒子删任何一篇都通知，不只正在写的那篇）。
    /// restoreDraft 落地时若快照里那篇已在集合里，整单跳过——快照是删前
    /// 拍的，不能把它填回来；撤销恢复时再从集合里摘掉。
    private var deletedDraftIdsSinceOpen: Set<String> = []
    /// 审计第 26 项：编辑版本——打开编辑器（restoreDraft 入口）时记下基线，
    /// 此后任何草稿字段变化都 +1（各字段的 didSet、正文/标题变化入口），
    /// 异步恢复回包仅在版本与草稿身份均未变化时才应用；跳过时旧草稿
    /// 仍在草稿箱，不丢数据。恢复自身的回填发生在门通过之后，不影响门。
    /// B2：关闭流程复用本版本绑定当前内容（见 performCloseSave）。
    private var editorEditVersion = 0
    /// 审计二轮 08：组词期间切主题被 refreshInlineMoodImages 跳过时记待刷新，
    /// 组词落字后补执行一次（textViewDidChange 里检测）。
    private var inlineMoodRefreshPending = false
    /// 内联 GIF：已插进正文/标题的完整 key（插入顺序；发布时与 images 合并
    /// 成 entry.images，见 uploadedImageKeys）。首帧缓存供编辑器回填时
    /// 贴静态图；动画由下面两 overlay 贴在正文/标题上播（编辑器主文本
    /// 的 NSTextAttachment 只画首帧）。
    private var inlineGifKeys: [String] = []
    private var gifFirstFrames: [String: UIImage] = [:]
    /// 编辑器 GIF 覆盖层：正文／标题各一，宿主是 UITextView（与卡片
    /// UILabel 宿主同款 overlay，附件矩形用 textView 自身 layoutManager 算；
    /// 覆盖视图不收触摸，点按／选区／滚动全走 textView）。attach 时按
    /// 宿主＋key 签名短路，重复调不重建。
    private var bodyGIFOverlay = BearyInlineGIFOverlay()
    private var headlineGIFOverlay = BearyInlineGIFOverlay()

    /// 正文／标题 GIF 覆盖层刷新：打字、回填、换字号、布局落位后调；
    /// 附件矩形变化时重算、删记号时清掉覆盖视图、滚出屏的切首帧。
    private func refreshEditorGIFOverlays() {
        bodyGIFOverlay.attach(to: textView, gifKeys: inlineGifKeys)
        headlineGIFOverlay.attach(to: headlineField, gifKeys: inlineGifKeys)
    }
    /// 相册 GIF 选择器在途标记：picker 回调到时凭它分流进 GIF 路
    /// （见 picker 代理开头的 gifPickerActive 判断）；置位放在 present
    /// 前一刻、回调里复位，present 未发生时不残留。
    private var gifPickerActive = false
    /// GIF 上传在途标记：一次只传一张，传完才接下一张（上传中再点上传入口
    /// 直接 toast，不并行）。
    private var gifUploadInFlight = false
    /// B2：关闭进行中守卫——didTapCancel（取消钮）与边缘关闭共用同一入口，
    /// 快速连点只接一次关闭流程；在途关闭再次点按直接忽略（返回 false，
    /// 边缘手势把视图滑回原位）。成功关闭时随编辑器一起消失，不复位；
    /// 失败/留页分支须复位（见 performCloseSave），否则再点关闭会被挡住。
    private var isClosing = false
    private var isPublishing = false
    /// P1-4：本篇已发布成功标记——成功回包后待执行的自动保存计时器
    /// 若触发，saveDraftNow 不得把内存里已发布的内容当新草稿落盘。
    /// 只在切篇/重置为空白时清掉（新篇重新计）；用户输入不经过它清，
    /// 发布成功后编辑器即退场，残留输入本就不应再落盘。
    private var publishedCurrentDraft = false
    /// R14 P1-6：退出保存进行态（关闭／保留并新建两路共用）。写盘期间编辑器
    /// 未冻结时用户继续输入会使首拍快照过期（#1002 只修了关闭路径的版本
    /// 复核，未修冻结）；置位期间 refreshPublishingInputFreeze 把正文／标题
    /// 与全部入口钮一并冻住，发布钮亦禁用，状态行显“保存中…”＋转圈（与
    /// scheduleDraftSave 的保存中态同款视觉），输入不再产生新版本；等待
    /// 结束（成功／失败任一终态）即恢复。只由退出保存路径置位，日常防抖
    /// 保存不动它；setDraftExitSaving(false) 只走终态分支，不走 #1002 式
    /// 版本复核的重存中途（重存期间冻结保持，见 saveDraftVersionedForExit）。
    private var isDraftExitSaving = false
    /// 审计四轮增量 09：编辑检查点恢复提示状态（每编辑器实例只弹一次）。
    /// pending 由回填末尾的检查点查到后挂起，viewDidAppear 后才弹
    /// （存量引用提示同款 composerDidAppear 守卫）；弹层挡住时 1 秒
    /// 重试、最多 3 次，仍被挡时留盘、下次进编辑器再问。
    private var editCheckpointPromptShown = false
    private var pendingEditCheckpoint: BearyDraftStore.BearyEditCheckpoint?
    private var editCheckpointPromptRetries = 0
    /// 一并公开引用发布流程代次（quote-freeze）：每次点发布（新建态）即 +1，
    /// 交接给发布中心的回调只认创建时的代次；过期回调直接
    /// 丢弃，不碰 isPublishing、不 toast、不覆盖新一轮流程的状态。
    private var publishGeneration = 0
    /// 发布发起账号（新建发布专用）：首次点发布时捕获，之后本篇的发布重试
    /// 一律认它，不随重登改写。401 后重登成另一账号时，旧账号内容不得
    /// 写进新账号草稿文件、也不得以新账号发出：didTapPublish、saveDraftNow
    /// 与发布中心起飞前校验均以它校验，失配即中止并
    /// 提示回到原账号或重新开始（见 showPublishAccountMismatchAlert）。
    /// 同账号重登 id 不变，校验通过、同一草稿可续写；编辑模式不设它
    /// （saveDraftNow 在编辑态本就是空操作，见 saveDraftNow 首行守卫）。
    private var publishOriginAccountId: Int?
    /// 原日记已公开的引用 id（部分成功后重试用）：从草稿箱打开／恢复草稿时
    /// 认草稿持久标记（draft.sourcePublished），只在引用仍是同一篇原日记
    /// 时有效——换引用／删引用即失效，门禁重走；点发布时据此跳过门禁与
    /// setVisibility，只发新篇（见 didTapPublish 与 handOverToPublishCenter）。
    /// 切篇／清空时随发布绑定一起清掉，下文按新篇草稿重读。
    private var sourceAlreadyPublishedQuoteId: String?
    /// 打开编辑器时绑定的账号（#1009 P0-1 同款绑定，本支扩展到编辑态）：
    /// viewDidLoad 即记下打开时的账号，之后检查点保存／恢复／清除与编辑
    /// PUT 一律认它，不随重登改写。编辑态不写草稿、publishOriginAccountId
    /// 又只在首次点发布时才定，故编辑态另用本绑定；#1009 合入后变基时与
    /// 它统一成同一绑定（见 isEditOriginMismatch 注释）。
    private var composerOriginAccountId: Int?
    /// 发布账号口径：登录态 id 优先，取不到时退回草稿分桶 id（两者正常
    /// 情况下一致，登录切换时由容器 setAccount 同步）。
    private func currentAccountIdForPublish() -> Int? {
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
    private func isPublishOriginMismatch() -> Bool {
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
    private func isEditOriginMismatch() -> Bool {
        guard isEditMode, let origin = composerOriginAccountId,
              let current = currentAccountIdForPublish() else { return false }
        return origin != current
    }
    /// 检查点所属账号：打开编辑器时绑定的原账号优先，未绑定（老路径／游客）
    /// 时退回全局当前账号（与 #1009 的 saveDraftNow 捕获口径一致）。
    private func editCheckpointAccountId() -> Int? {
        composerOriginAccountId ?? BearyDraftStore.currentAccountId
    }
    /// 编辑中切到另一账号时的冻结态（第三轮审计第 5 项）：发布钮与全部输入
    /// 入口随 refreshPublishingInputFreeze 一起禁，内容保留在原账号；切回
    /// 原账号后自动解冻。
    private var editOriginFrozen = false
    private var editOriginMismatchAlertRetries = 0
    /// 账号变化通知处理（.bearyUserDidChange）：只在编辑态响应；失配时冻结、
    /// 切回时解冻，冻结态变化才调 updatePublishState（其内一并刷新输入冻结）。
    @objc private func handleEditOriginAccountChanged() {
        guard isEditMode else { return }
        refreshEditOriginFreeze()
    }

    private func refreshEditOriginFreeze() {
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
    private func presentEditOriginMismatchAlert() {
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
    private func showPublishAccountMismatchAlert() {
        showAlert(message: NSLocalizedString("account.changed_publish", comment: ""))
    }
    /// 新建发布快照（quote-freeze）：在 didTapPublish 校验通过后、门禁弹出
    /// 前调用。clientReq 在此创建，调用方随后等
    /// saveDraftNow 落盘成功才发首个会改变服务端状态的请求（P1-5），
    /// 保证服务端幂等键在任何请求发出前已持久化（不只是入队）。
    private func makePublishSnapshot(trimmed: String) -> PublishSnapshot? {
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
        return PublishSnapshot(
            content: trimmed,
            weather: selectedWeather,
            temperature: selectedTemperature,
            quoteId: (selectedQuote?.isDeleted == true) ? nil : selectedQuote?.entryId,
            published: selectedVisibilityPublished ? 1 : 0,
            visibility: isEphemeral || selectedVisibilityPublished ? "public" : (selectedVisibilityFriends ? "friends" : "private"),
            mentionedUserId: selectedRecipient?.id,
            title: headlineForCreate,
            tags: selectedTags,
            ephemeral: isEphemeral ? 1 : nil,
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
            originAccountId: currentAccountIdForPublish(),
            draftId: currentDraftId,
            accountId: currentAccountIdForPublish(),
            imageLocalFiles: imageItems.compactMap { $0.localFile },
            images: imageItems.map { BearyPublishImage(localFile: $0.localFile, serverKey: $0.key, liveVideoKey: $0.liveVideoKey, liveVideoFile: $0.liveVideoFile, liveVideoData: $0.liveVideoData, uploadMode: $0.uploadMode, originalFile: $0.originalFile) },
            // 视频日记：点按时刻已上传完的视频才进快照（上传中／失败已被
            // didTapPublish 的视频门拦住，到不了这里）；本地文件随成功清理。
            video: uploadedVideo(),
            videoLocalFiles: videoLocalFiles())
    }
    private var didAutoFocus = false
    // 标题行已去掉：进页拉回旗标与 ensureTitleRowVisibleOnEntry 已整段删除
    //（#219 只覆盖打字时、长草稿光标在末尾进页拉回故意不执行那 case 本就未解决；
    // 本批不修可见性、直接去掉标题行根除该问题，进页聚焦默认只走正文）。
    private var draftTimer: Timer?
    /// 审计四轮 07：切后台冲刷用的后台任务句柄；.invalid = 未持有任务。
    private var backgroundDraftTask: UIBackgroundTaskIdentifier = .invalid
    /// 审计四轮 07：上次后台冲刷时成功持久化的编辑版本——只在保存成功后
    /// 推进；版本未变说明冲刷后无新输入，willResignActive 与 didEnterBackground
    /// 两次触发只存一次，不重复写盘。失败时标记不动，下次切后台再冲刷同一版本。
    private var lastBackgroundFlushVersion = -1
    /// R14 P1-7：在途草稿写盘计数（save/delete 两路入队时 +1，主线程回包时 −1；
    /// 只在主线程读写，与 saveDraftNow 的调用方同线程）。退后台补存时若
    /// 计时器已空、但仍有写盘在途，补存完成回调排进 draftSaveDrainCompletions，
    /// 等计数归零再回（调用方据此持后台任务，不让写盘在后台被挂起）。
    private var draftSaveInFlightCount = 0
    private var draftSaveDrainCompletions: [() -> Void] = []
    /// 后台冲刷在途：willResignActive 与 didEnterBackground 会连续触发两次，
    /// 标记只在保存成功后推进，保存进行中第二次调用不再重复写盘；后台任务
    /// 到期也会清掉（保存回调若随后才到，仍按其成败推进标记）。
    private var backgroundFlushInFlight = false
    /// 后台冲刷失败待提示：保存回调在后台触发时 toast 用户看不到，记下来
    /// 回前台时再提示；只记编辑模式——新建态失败已有失败红字状态行，不重复提示。
    private var backgroundFlushFailed = false
    private var imageItems: [ComposerImageItem] = [] {
        didSet { editorEditVersion += 1 }
    }
    /// 视频日记（单段，最长 60 秒）：nil=无视频；非 nil 即视频行在位。
    /// 上传走编辑器即时上传（仿图片 startUpload/uploadPrepared 的
    /// 令牌代次门控，见 startVideoUpload）；发布时上传中/失败的视频
    /// 拦截发布（见 didTapPublish），不进发布中心后台上传。
    private var videoItem: ComposerVideoItem?
    /// 编辑态用户已移除原篇视频（setupEditContent 二次回填时不再把原视频加回来）。
    private var editVideoRemoved = false
    /// 视频行容器（contentStack 内、图片条之后）：无视频时隐藏、不占位。
    private let videoRowView = UIStackView()
    /// 视频相册选择器在途标记（picker 回调分流用，与 gifPickerActive 同款）。
    private var videoPickerActive = false
    /// 上传画质（2026-11-29 Li 定）：一次选图（一个 picker 回调）内新选
    /// 的图先只显示本地图、不上传，准备全部 settled 后按设置里的上传画质
    /// 定方式再传；原图档的 Plus 门在起传时把关（见 startUpload）。
    /// pendingChoiceAwaiting：准备未完成（压缩落盘＋原图取文件未都 settled）
    /// 的项；pendingChoiceBatchItems：本批全部新选图（收尾时起传用）。
    /// 两批先后选图时合并为一批处理（后一批 settled 前不收尾）。
    private static let maxOriginalBytes = 5 * 1024 * 1024
    private var pendingChoiceAwaiting: [ComposerImageItem] = []
    private var pendingChoiceBatchItems: [ComposerImageItem] = []
    private var plusPageEdgeDismiss: BearyEdgeDismissController?
    /// 草稿保存级别：nil=未显示；2=草稿已保存；1=文字已保存，图片未保存；0=保存失败（红字）。
    private var draftStatusLevel: Int?
    /// 引用选择底 sheet 状态：当前 tab（timeline/liked/saved）与每 tab 缓存、加载序号。
    /// 面板现为通顶底 sheet（2026-11-17 Li 定），quotePanelOpen = sheet 已打开。
    private var quotePanelOpen = false
    private var quotePanelTab = "timeline"
    private var quotePanelCache: [String: [Entry]] = [:]
    private var quotePanelSeq = 0
    private var quotePanelLoading = false
    private var quotePanelFailed = false
    /// 引用 sheet 呈现态：通顶底 sheet 实例（每次打开新建，关闭完成置 nil）。
    private var quoteSheet: BearyQuoteSheetViewController?
    /// 引用 sheet 转场进行中（present/dismiss 动画 0.26s 内忽略重复开关，避免 present/dismiss 打架）。
    private var quoteSheetTransitioning = false
    /// quoteTabStack 在编辑器内的原约束（打开时停用、装进 sheet；关闭时恢复）。
    private var quoteTabStackHomeConstraints: [NSLayoutConstraint] = []
    /// quoteTabStack 在 sheet 内的约束（关闭时停用）。
    private var quoteTabStackSheetConstraints: [NSLayoutConstraint] = []
    /// quotePanel 在 sheet 滚动区内的约束（关闭时停用）。
    private var quotePanelSheetConstraints: [NSLayoutConstraint] = []
    /// quotePanel 在内容栈里的原位置（关闭时插回此处）。
    private var quotePanelStackIndex = 0

    // MARK: - 视图（段落顺序即网页版顺序，见文件头注释）

    private let topBar = UIView()
    private let cancelButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    /// 限时态副标题：新建＋限时档时显在主标题下方，文案「24 小时后自动私密」；
    /// 小字弱色（captionFont 12 regular、BearyColors.gray），其余态隐藏。
    /// 顶栏高 44（与共享件同高；限时两行塞进现有高度，主标题上移量见 titleLabelCenterYConstraint）。
    private let limitedSubtitleLabel = UILabel()
    /// 顶栏主标题垂直居中约束：限时态上移 9pt 给副标题留位，其余态回 0。
    private var titleLabelCenterYConstraint: NSLayoutConstraint?
    // 109：发布 pill 改 BearyHit44Button——视觉高仍钉死 36、圆角 18 与文案不动，
    // 仅 point(inside:) 把热区扩到 44（同栏其余三钮均为 44；此前普通钮高 36，
    // 上下各缺 4pt 可点区）。不要把视觉高改成 44。
    private let publishButton = BearyHit44Button(type: .system)
    private let publishRingView = UIImageView()
    private let topSeparator = UIView()
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let contentStack = UIStackView()
    // MARK: - 109 标题重写（从零新写，不复用 #244 前的旧标题实现）
    /// 设计（先写清再施工）：
    /// - 输入位置：内容栈首项、正文 textView 上方，一行独立输入区
    ///   （headlineWrap：单行输入框 + 底部 0.5pt 细线），不进顶栏、不叠正文。
    /// - 长度上限：30 字——与服务端 normalizeEntryTitle 口径一致
    ///   （>30 字服务端 400），前端输入时即截断到 30 字，不靠服务端报错。
    /// - 显示位置与样式：卡片与详情已有标题行（16.5 粗体，空标题整行
    ///   隐藏、不占位），本支不改其样式；编辑器输入框 17 粗体、占位灰字
    ///   “给这篇日记起个标题”，空 = 无标题。
    /// - 空态：字段留空即无标题；卡片/详情空标题不占位、不显“日记”占位；
    ///   列表行（那年今日/对话原篇、地图列表）的“无标题又无
    ///   正文显日记”回退一并去掉，改为空串（只剩日期/副文案可读）。
    /// - 数据口径：只复用现行数据字段（Entry.title、BearyDraft.title、
    ///   publish/update API 的 title 参数），不复用旧前端代码；编辑时限按
    ///   2026-11-18 定版（非 Plus 发布后 1 小时内可改，超过 1 小时只能 Plus 改），
    ///   标题改动与正文同窗口，无需另设标题门控。
    /// - 清空语义：编辑时字段清空 → PUT 发显式空串，服务端归一化为空
    ///   标题 NULL（即清掉旧标题）；新建时空字段按省略不传（同为无标题）。
    private let headlineWrap = UIView()
    /// 标题输入：单行 UITextView（UITextField 放不下图片附件；熊脸图必须
    /// 直接显示在标题里，故换成能放附件的 UITextView，再以单行口径约束：
    /// 不换行、横向滚动、高度钉死一行，视觉与原单行框一致）。用 TextKit 1
    /// 容器创建（与正文 textView 同款）：GIF 覆盖层要走 layoutManager 算
    /// 附件矩形，默认 TextKit 2 的 layoutManager 不可用；单行横向滚动
    /// 行为与 TextKit 1 无差别。显式建栈：裸 NSTextContainer() 无
    /// layoutManager，iOS 27.3 上 UITextView 隐式接 TextKit 1 栈时断言
    /// 崩溃（137 实证：点“+”即崩，见 init 内属性初始化）。
    private let headlineField: UITextView = {
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(size: .zero)
        layoutManager.addTextContainer(textContainer)
        return UITextView(frame: .zero, textContainer: textContainer)
    }()
    private let headlinePlaceholderLabel = UILabel()
    private let headlineClearButton = UIButton(type: .system)
    /// 审计三轮第 2 项：清除钮 44pt 透明命中容器——视觉钮仍 22pt 不动，
    /// 命中钮浮在内容栈上层、右缘与视觉钮对齐（不超出内容右缘），读屏只认命中钮。
    private let headlineClearHitButton = UIButton(type: .custom)
    private var headlineHeightConstraint: NSLayoutConstraint?
    private let headlineRule = UIView()
    private static let headlineMaxLength = 30
    /// 112：标题超 30 字截断提示的“本轮已弹”标记。截断落到正好 30 字不算
    /// 回落（仍属同一轮超限），只有删回 30 字以下才重置，下一轮超限可再弹；
    /// 这样连按超限键只弹一次，又不会一次弹完后续轮次再也不弹。
    private var headlineLimitToastShown = false
    /// 编辑器标题当前值（去首尾空白；空串 = 无标题，供各发送点按需取用）。
    private var headlineText: String {
        BearyText.inlinePlainText(from: headlineField.attributedText).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var headlineFont: UIFont {
        BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 17, weight: .bold))
    }
    /// 任务2：空标题视觉分量轻一点——占位文案与已填标题同字号、
    /// 但只走常规字重（已填标题仍 17 bold）；字号档变化时同款跟随。
    private var headlinePlaceholderFont: UIFont {
        BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 17, weight: .regular))
    }
    /// 正文动态字号（标题 headlineFont 同款口径）：正文、占位、输入属性、
    /// 回填属性统一走这里，不再各写固定 16pt。
    private var bodyFont: UIFont {
        BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 16))
    }
    /// 正文仅表情放大倍数：参考图实测放大后约 2.2 倍，取 2 倍。
    private static let emojiOnlyFontScale: CGFloat = 2
    /// 当前正文是否处于“仅表情放大”态（textViewDidChange / 回填时更新）。
    private var bodyEmojiOnlyEnlarged = false
    /// 正文当前生效字号：仅表情（≤3 个、无其他文字、无无记号附件）时 2 倍，否则 bodyFont。
    private var effectiveBodyFont: UIFont {
        bodyEmojiOnlyEnlarged ? bodyFont.withSize(bodyFont.pointSize * Self.emojiOnlyFontScale) : bodyFont
    }
    private var headlineIsDark: Bool { traitCollection.userInterfaceStyle == .dark }
    /// 新建/草稿用：无标题按 nil（省略不传，服务端即 NULL）。
    private var headlineForCreate: String? {
        headlineText.isEmpty ? nil : headlineText
    }
    /// 正文显式走 TextKit 1 栈：132 真机实证——默认 TextKit 2 下 caretRect
    /// 覆盖未决定实际光标（渲染值与系统居中光标逐像素吻合，#853 公式值
    /// 对不上）；本编辑器自 iOS 15 起即按 TextKit 1 语义编写（layoutManager
    /// / selectionRects 探针均以其为准），显式建栈恢复该语义，使 caretRect
    /// 覆盖成为实际光标来源；附件、typingAttributes、输入法行为与原默认
    /// 栈一致，buildTextArea 里 textContainer 的 padding/inset 设定不动。
    private let textView: BearyBodyTextView = {
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(size: .zero)
        layoutManager.addTextContainer(textContainer)
        return BearyBodyTextView(frame: .zero, textContainer: textContainer)
    }()
    /// 正文区高度约束（2026-11-01 撑满口径：区高 = 滚动区可用高 − 其他区高，
    /// 下限 140；内容短时撑满、内容长时内层滚动，旧 sheet 封顶已废）。
    private var textViewHeightConstraint: NSLayoutConstraint?
    /// 占位顶约束（字号档位变化时跟 bodyFont 重算基线偏移，见 trait 回调）。
    private var placeholderTopConstraint: NSLayoutConstraint?
    /// 当前键盘高度（applyKeyboard 算出，编辑器批第 5 项）：updateTextViewHeight 的封顶
    /// 须再减它，否则正文帧底伸到键盘下方、末行被盖且内层滚到头也露不出来；
    /// 键盘收起/移出屏时为 0，WillChangeFrame 路径同值幂等。
    private var currentKeyboardHeight: CGFloat = 0
    /// 2026-10-29 第 28 项：键盘弹出前保存的滚动位置（收起时恢复原位）与
    /// 键盘可见跟踪（帧变化通知不重复保存，避免覆盖弹出时刻的原位）。
    private var keyboardSavedContentOffset: CGPoint?
    private var keyboardVisible = false
    /// 2026-10-31 上滑闪回修：键盘动画在途标志与已落定高度。
    /// WillShow 与 WillChangeFrame 会对同一次键盘出现各发一次，若两次都跑
    /// applyKeyboard＋完成回调的瞬时修正，就会先滑后闪回；同一高度重复到
    /// 达时直接跳过（见 applyKeyboard），动画在途中的焦点滚动只记 pending、
    /// 由完成回调统一做一次带键盘曲线的动效修正，不多路抢偏移。
    private var keyboardAnimationInFlight = false
    private var lastAppliedKeyboardHeight: CGFloat = -1
    private var pendingFocusScrollAfterKeyboard = false
    // 2026-11-01：标题聚焦快照/守卫/代次已随标题滚动链整段删除
    // （点标题只聚焦、不滚动，见 headlineDidBeginEditing）。
    /// S10：textViewDidChange 高度缓存（contentSize 高度作判据）；高度不变时跳过
    /// updateTextViewHeight + updatePreferredContentSize 的重算。注意不用换行符
    /// 计行：长段落视觉折行不产生换行符，用换行符判会漏掉折行导致编辑器不跟长。
    private var lastTextViewContentHeight: CGFloat?
    private let placeholderLabel = UILabel()
    // 图片预览（无标题、无 + 块；空时整条隐藏，添加走工具栏图片钮）
    private let imageScrollView = UIScrollView()
    private let imageStackView = UIStackView()
    /// 浮条容器：撤销条的浮层（2026-11-27 Li 定：不占内容栈，浮在工具栏上方）。
    /// 底边与工具栏顶边之间留 12pt（Li 定：跟工具栏图标顶到分割线的 toolRowTopToSeparator 12pt 一致；约束定死；键盘升起时随工具栏一起抬，间隙不变）。
    private let transientBarContainer = UIView()
    private let transientBarStack = UIStackView()
    // C1：工具栏贴键盘上方（见 buildLayout：底锚 keyboardLayoutGuide.topAnchor），
    // 不随正文滚动；选择条（toolStripStack）贴在它上方，引用面板打开时两者同藏，
    // scrollView 底锚随之在准备发布行/选择条/整页三档切换（见 updateScrollBottomAnchoring）。
    private let toolbarContainer = UIView()
    private let toolStripStack = UIStackView()
    /// 2026-10-31：工具栏上方限时行已整组删除（行、开关、文案、约束全清），
    /// 限时并进顶栏可见性钮菜单（12b 前为点按循环）；滚动区底锚直接走准备发布行档
    /// （见 updateScrollBottomAnchoring；行高 0 时即工具栏顶，2026-11-22 行由顶栏下方移到底部）。
    private var scrollBottomToPublishRowConstraint: NSLayoutConstraint?
    private var scrollBottomToStripConstraint: NSLayoutConstraint?
    private var scrollBottomToViewConstraint: NSLayoutConstraint?
    /// 2026-10-29 第 27 项：回应面板（心情条）改锚小熊按钮本体——条底贴工具栏顶
    /// （触发按钮行正上方），不再随 toolStripStack 锚在限时行上方。
    /// 关闭退场 B 修法：工具栏底锚两档——编辑态钉键盘顶（默认激活），
    /// 真正被 dismiss 时换钉自身 safeArea 底（初始不激活），簇随页滑走；
    /// 被其他 modal 盖住时的 viewWillDisappear 不换（见 viewWillDisappear 的 isBeingDismissed 判定）。
    private var toolbarBottomToKeyboardConstraint: NSLayoutConstraint?
    private var toolbarBottomToSafeAreaConstraint: NSLayoutConstraint?
    private var toolbarReanchoredForDismiss = false
    /// 补缺 P2-20（天气条独立锚点）：天气条底贴工具栏顶（2026-10-31 随限时行删除，天气档约束一并清掉）。
    /// 92 包整页列宽：窄屏贴边、宽 ≥821 时三件居中（顶栏/滚动区 640、工具栏 608，
    /// 与旧居中卡几何一致：卡 640、工具栏卡内边距 16）。只换外层水平约束，
    /// 不碰内容栈/心情/天气/引用/草稿/键盘逻辑；状态变化时才切换，避免每轮布局重算。
    private var topBarLeadingConstraint: NSLayoutConstraint?
    private var topBarTrailingConstraint: NSLayoutConstraint?
    private var toolbarLeadingConstraint: NSLayoutConstraint?
    private var toolbarTrailingConstraint: NSLayoutConstraint?
    private var scrollLeadingConstraint: NSLayoutConstraint?
    private var scrollTrailingConstraint: NSLayoutConstraint?
    private var topBarCenterXConstraint: NSLayoutConstraint?
    private var topBarWidthConstraint: NSLayoutConstraint?
    private var toolbarCenterXConstraint: NSLayoutConstraint?
    private var toolbarWidthConstraint: NSLayoutConstraint?
    private var scrollCenterXConstraint: NSLayoutConstraint?
    private var scrollWidthConstraint: NSLayoutConstraint?
    private var isColumnCentered = false
    /// 清单第 15 项：发布钮 / 草稿 pill 的显式宽度约束（点赞钮同款修法，见各自刷新函数）。
    private var publishWidthConstraint: NSLayoutConstraint?
    /// 5-21：发布中 spinner 位宽（发布中态 title 左边距）：spinner 图 18 + 与标题间隙 6。
    /// 赋值点（refreshPublishBusyState）与宽度重算注释（refreshPublishButtonWidth）两处同引本常量，
    /// 不再各自写死 24；宽度重算本身仍读 live 的 titleEdgeInsets（常态 6 / 发布中态本常量）。
    private static let publishSpinnerTitleInset: CGFloat = 24
    private var draftPillWidthConstraint: NSLayoutConstraint?
    private let toolbarSeparator = UIView()
    /// 窄屏 5 项之 3：草稿状态独立行（工具栏上方、工具行之上），任务2 改为
    /// 补位行：文案常驻工具行右端固定位（见 applyDraftStatusToolbarFit），
    /// 本行只在文案放不下（窄屏）时补全文案、level 0 时另带重试钮；
    /// level 2 已保存一般走工具行右端原口径，只留对勾在最小间距下
    /// 仍装不下时才改走本行（完整文案、不带重试钮）。
    private let draftStatusBanner = UIStackView()
    private let draftStatusBannerLabel = UILabel()
    private let draftStatusRetryButton = BearyHit44Button(type: .system)
    private var toolbarToolRow: UIStackView?
    private var toolbarToolRowTopToSeparatorConstraint: NSLayoutConstraint?
    private var toolbarToolRowTopToBannerConstraint: NSLayoutConstraint?
    /// 窄屏 5 项之 3：独立行隐藏时的 0 高约束。隐藏态只靠 isHidden 不够——
    /// 行高仍由子项固有高撑着、会把工具行顶下去；隐藏时钉 0、显示时停用。
    private var draftStatusBannerHeightConstraint: NSLayoutConstraint?
    private let imageToolButton = BearyComposerToolButton(type: .system)
    /// 视频日记钮：工具栏左组第 2 位（图片右边，见 buildToolbarRow）；
    /// 单段最长 60 秒，Plus 权益（非 Plus 点按进 Plus 页）。
    private let videoToolButton = BearyComposerToolButton(type: .system)
    /// 批 E 定位钮：工具栏左组第 2 位（图片右边、表情之前，预览 v2 定版；v1 的心情/天气并列位置已作废）。
    private let locationToolButton = BearyComposerToolButton(type: .system)
    private let emoteToolButton = BearyComposerToolButton(type: .system)
    /// 表情入口钮（点开统一表情选择器，见 presentEmotePickerSheet）。
    /// 2026-11-20 Li 定：工具栏“自定义”钮换成表情钮，选择器里内置表情
    /// 与自定义表情都有，都可插进正文；旧自定义图片选择器
    /// BearyMoodPickerSheet 不再从这里打开。
    private weak var emotePickerSheet: BearyEmotePickerSheetViewController?
    /// 表情选择器是否正开着：弹窗下键盘回来会盖住弹窗下半与正文，
    /// 插图后键盘保持收起、表情直接落在可见的正文区；关弹窗后再点正文继续输。
    private var isEmotePickerOpen: Bool { emotePickerSheet?.view.window != nil }
    private let recipientToolButton = BearyComposerToolButton(type: .system)
    private let quoteToolButton = BearyComposerToolButton(type: .system)
    /// 标签完整版（2026-11-18）：工具栏 # 钮（文字 #，无官方 hashtag 图标资产）；
    /// 点按弹标签选择器（见 didTapTagTool）。
    private let tagToolButton = BearyComposerToolButton(type: .system)
    private let draftPillButton = UIButton(type: .system)
    /// 顶栏可见性钮（2026-10-30 建、2026-10-31 改三态、12b 改点开菜单）：锁＝私密、地球＝公开、
    /// 时钟＝限时，点开系统 UIMenu 直选四档；取代正文区分段，为唯一可见性入口；
    /// 编辑模式隐藏（编辑不改可见性）；限时态即公开语义，不再另设锁定开关。
    private let visibilityButton = UIButton(type: .system)
    /// 任务2：准备发布行——工具栏正上方固定行，正文非空的
    /// “准备发布”态才显；四档直接平铺点选（不再只藏进顶栏可见性菜单）。
    /// 2026-11-22 纵向位置修：此前在顶栏正下方，行一出现即把滚动区顶顶下 42pt、
    /// 标题上方空出一大段（134 实测）；改到底部后只收滚动区底，标题不动。
    private let publishVisibilityRow = UIStackView()
    private let publishVisibilityChipRow = UIStackView()
    private var publishVisibilityRowHeightConstraint: NSLayoutConstraint?
    private var publishVisibilityButtons: [VisibilityChoice: BearyHit44Button] = [:]
    /// 准备发布行高：chip 行 30 ＋上下边距各 6。
    private static let publishVisibilityRowHeight: CGFloat = 42
    /// 底部元信息行（2026-11-18 定位重做，预览 v2）：引用卡下方、@ chips 行与
    /// 标签行上方（2026-11-27 起 @ 与标签行挪到内容栈最末）：定位钮（图钉＋地名，点按重开选地点面板）＋天气 chip
    /// （图标＋天气名＋气温，仅展示、不可点）。无地点时天气 chip 在左下角；
    /// 有地点时天气 chip 在定位右边（见 refreshMetaRow）。
    private let metaRowStack = UIStackView()
    private let locationMetaButton = BearyHit44Button(type: .system)
    private let metaRowSpacer = UIView()
    // C1：已选中项轻量 Chip 行（内容栈底部，定位行下方）：写给一枚，点 chip 打开对应选择条；
    // 天气已移到底部元信息行（见 buildMetaRow），只展示、不可点。
    private let selectedChipsRow = UIStackView()
    /// 标签完整版（2026-11-18）：标签 chips 横向滚动行（selectedChipsRow 下方），
    /// 无标签时隐藏、不占位；chip 点 × 移除该标签（见 refreshTagsRow）。
    private let tagsScrollView = UIScrollView()
    private let tagsStackView = UIStackView()
    /// Chip 行首行（只剩写给一枚；天气已移到底部元信息行）。
    private let selectedChipsFirstRow = UIStackView()
    /// 审计 P1-8：选择条转场代次——每次 refreshToolStrip 显隐变化即 +1；旧转场
    /// 的 completion 凭代次过期作废，不再碰视图，快速连点只收敛到最后状态。
    private var toolStripTransitionGeneration = 0
    private let weatherChipButton = BearyHit44Button(type: .system)
    private let recipientChipButton = BearyHit44Button(type: .system)
    // C11：删图撤销条（浮在工具栏上方，2026-11-27 改）：文案 + 撤销钮，10 秒到期自动消失并提交删除。
    private let imageUndoBar = UIView()
    private let imageUndoLabel = UILabel()
    private let imageUndoButton = BearyHit44Button(type: .system)
    // 状态行：草稿状态 + 字数圆环
    private let statusRow = UIStackView()
    /// 窄屏 5 项之 4：状态行内的弹性 spacer（无内容、无高度，只占剩余宽）——
    /// refreshStatusRowVisibility 判“有无实际内容”时须排除它，否则 spacer 永真、
    /// 空行永远判为有内容。buildStatusRow 里用本项，不再另建局部 spacer。
    private let statusRowSpacer = UIView()
    /// 窄屏 5 项之 4：状态行最低高约束（≥18）。无内容隐藏整行时须停用它，
    /// 否则隐藏的 arranged 子项仍被自身 ≥18 约束撑住、塌不掉。
    private var statusRowMinHeightConstraint: NSLayoutConstraint?
    /// 第二轮增量审计第 6 项：图片条固定高约束（96）。无图隐藏整条时须停用它，
    /// 否则隐藏的 arranged 子项仍被自身 96 必需高撑住、与 stack 的隐藏折叠冲突。
    private var imageStripHeightConstraint: NSLayoutConstraint?
    private let draftStatusGroup = UIStackView()
    private let draftStatusIcon = UIImageView()
    private let draftStatusLabel = UILabel()
    private let charRingView = UIView()
    private let charCountLabel = UILabel()
    /// C1：字数圆环组（数字已隐藏，只留圆环；见 buildToolbarRow）。
    private let charGroupStack = UIStackView()
    private var charTrackLayer: CAShapeLayer?
    private var charProgressLayer: CAShapeLayer?
    // @（写给区：仅已选 chip；无按篇通知行）
    private let recipientSection = UIStackView()
    private let recipientLine = UIStackView()
    private let recipientChipView = UIView()
    private let recipientChipAvatar = UIImageView()
    private let recipientChipFallback = UILabel()
    private let recipientChipName = UILabel()
    private let recipientClearButton = BearyHit44Button(type: .system)
    // 顶部 @ 提示行（顶栏下方固定行，写字时始终可见；点按同底部 chip，走 openToolStrip(.recipient)）。
    private let mentionTopRow = UIView()
    private let mentionTopPill = BearyHit44Button(type: .system)
    private var mentionTopRowHeightConstraint: NSLayoutConstraint?
    private var mentionTopName: String?
    private static let mentionTopRowHeight: CGFloat = 44
    // 引用（lite 卡）+ 内嵌展开面板
    // C1：正文中部“引用一篇日记”全宽大按钮已删，引用唯一入口改工具栏引用钮；
    // 无引用时 quoteSection 只剩隐藏的 lite 卡与已删行，栈自动塌掉不留空位。
    private let quoteSection = UIStackView()
    /// 2-4+8-10（fixall-composer）：引用区复用共享 BearyQuoteCardView，自绘卡已删；
    /// 字号 13.5 / 图高 42 / 圆角 8 / 左 3pt 线随共享卡走。移除钮不进卡内，叠加在外层 wrap 上，
    /// 故卡本身点按不进详情（onTapped/onRetryTapped 均不接，见 buildQuoteSection）。
    private let quoteCardWrap = UIView()
    private let quoteCard = BearyQuoteCardView()
    private let quoteCardRemoveButton = BearyHit44Button(type: .system)
    /// 引用已删态行：灰字“引用的日记已删除”+ 右端“移除”钮（lite 卡隐藏时仍可清除引用，
    /// 否则已删引用会堵住引用入口，用户无法再选引用）。
    /// “移除”钮走 BearyHit44Button：13pt 文字视觉帧不动，热区由 point(inside:) 扩至 44；
    /// 引用卡右上角 ×（quoteCardRemoveButton）本身已是 Hit44，本支不动它。
    private let quoteDeletedRow = UIStackView()
    private let quoteDeletedLabel = UILabel()
    private let quoteDeletedRemoveButton = BearyHit44Button(type: .system)
    /// B6 暂时看不到态行：灰字“引用的日记暂时看不到”+ 右端“移除”钮（已删行同款布局，
    /// 见 buildQuoteSection）；回包占位/明确无权限时露，旧预览正文/缩略图已清。
    private let quoteUnavailableRow = UIStackView()
    private let quoteUnavailableLabel = UILabel()
    private let quoteUnavailableRemoveButton = BearyHit44Button(type: .system)
    /// 编辑回填补拉失败行：灰字“引用的日记加载失败”+ 右端“重试”钮（已删行同款
    /// 布局，见 buildQuoteSection）；失败态才露，在途时暂隐防重复点按。
    private let quoteFetchFailedRow = UIStackView()
    private let quoteFetchFailedLabel = UILabel()
    // 审计：引用加载失败「重试」钮用 BearyHit44Button，视觉不变、命中扩到 44pt
    //（行上下 16/14pt 边距内，扩区不越出父行）。
    private let quoteFetchFailedRetryButton = BearyHit44Button(type: .system)
    private let quotePanel = UIView()
    // 选择引用置顶 tab 条（预览 preview-quote-select-redesign-20261031.html）：
    // 直接挂在根视图、锚顶栏底，不随滚动区滚动；旧的面板内 tab 条已废除
    // （截图实测：面板内 tab 条在真机上整段不可见，改置顶后不再依赖面板内布局）。
    private let quoteTabStack = UIStackView()
    private var quoteTabButtons: [UIButton] = []
    private let quotePanelSpinner = BearyRefreshIconView()
    /// 录屏批 (f)：加载态光转圈太空，加一句说明（与转圈同显同隐，见 loadQuotePanelTab）。
    private let quotePanelLoadingLabel = UILabel()
    private let quotePanelEmptyLabel = UILabel()
    private let quotePanelRetryButton = BearyHit44Button(type: .system)
    private let quotePanelRows = UIStackView()
    /// 审计 R9 A：三态（加载／空／失败）互斥状态容器——有数据时行栈撑高，
    /// 三态时状态容器撑高；失败区与消息同处一区、有缓存行时落到行下方，
    /// 不再绝对定位覆盖行。
    private let quotePanelStateStack = UIStackView()
    private let quotePanelSpinnerWrap = UIView()
    private var quotePanelRowsBottomConstraint: NSLayoutConstraint?
    private var quotePanelStateTopToPanelConstraint: NSLayoutConstraint?
    private var quotePanelStateTopToRowsConstraint: NSLayoutConstraint?
    private var quotePanelStateBottomConstraint: NSLayoutConstraint?

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        BearyLog.debug(tag: "Diag", message: "composer-viewDidLoad-enter")
        // 编辑器页底改与首页（广场）同色：玻璃背板已撤，实色 bg 底（浅白／深纯黑）；
        // 顶栏／标题／正文／工具栏均为 clear，自动跟页底走；后续 build* 加的
        // 子视图自然在其上；呈现层文件不动，卡片内按钮点亮色与功能全不动。
        view.backgroundColor = BearyColors.bg
        buildLayout()
        buildTopBar()
        buildPublishVisibilityRow()
        buildMentionTopRow()
        // 109：内容栈首项为新标题输入区（见 buildHeadlineField），其下为正文。
        buildTextArea()
        buildImageRow()
        buildVideoRow()
        buildImageUndoBar()
        buildToolbarRow()
        buildStatusRow()
        buildRecipientRow()
        buildQuoteSection()
        buildQuotePanel()
        // 底部元信息行（定位＋天气）见 buildMetaRow，须在 buildQuotePanel 之后建；
        // @ chips 行与标签行（见 buildSelectedChipsRow）最后建，进内容栈最末
        // （定位行下方），顺序即栈顺序（2026-11-27 Li 定：与发布后卡片顺序一致）。
        buildMetaRow()
        buildSelectedChipsRow()
        // 第三轮审计第 5 项：打开编辑器即绑定原账号（先于 setupEditContent /
        // restoreDraft 记下，检查点读写与编辑 PUT 都认它，不随重登改写；
        // 见 composerOriginAccountId，与 #1009 P0-1 同一绑定）。
        composerOriginAccountId = currentAccountIdForPublish()
        if isEditMode {
            setupEditContent()
        } else {
            restoreDraft()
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
        NotificationCenter.default.addObserver(self, selector: #selector(flushDraftBeforeBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(presentBackgroundFlushFailureIfNeeded), name: UIApplication.willEnterForegroundNotification, object: nil)
        // 第三轮审计第 5 项：编辑中切号立即冻结（见 handleEditOriginAccountChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleEditOriginAccountChanged), name: .bearyUserDidChange, object: nil)
        BearyLog.debug(tag: "Diag", message: "composer-viewDidLoad-exit")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 深浅切换时 CGColor 只在赋值时解析一次，必须重赋：
        // 天气 chip 描边、草稿 pill 描边、字数圆环轨道色
        // 全走已有刷新函数重算。
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            refreshSelectedChips()
            refreshMetaRow()
            // 审计 15 项第 5 项：此前此处紧接着又调一次 refreshSelectedChips
            // （补丁叠加留下的重复调用），已删——一次刷新即含图标与换行重算。
            refreshInlineMoodImages()
            headlineHeightConstraint?.constant = max(28, ceil(headlineFont.lineHeight) + 2)
            draftPillButton.layer.bearyDynamicBorderColor = BearyColors.line
            charTrackLayer?.strokeColor = BearyColors.line.cgColor
            updateCountLabel()
        }
        // 审计补漏：字号档变化时发布钮宽度重算（此前只在搭建与忙态切换时算，
        // 编辑器开着时改系统字号，pill 宽度直接过期、大字号下裁标题）。
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            refreshPublishButtonWidth()
            updatePreferredContentSize()
        }
        // 动态字号变化时标题字号跟随（原 UITextField 靠
        // adjustsFontForContentSizeCategory 自动跟，UITextView 没有该属性，
        // 故手动重建标题 attributed；字号没变时不动，不打断正在输入的标题）。
        if headlineField.font?.pointSize != headlineFont.pointSize {
            headlineField.font = headlineFont
            headlinePlaceholderLabel.font = headlinePlaceholderFont
            setHeadlineText(headlineText)
            headlineHeightConstraint?.constant = max(28, ceil(headlineFont.lineHeight) + 2)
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
    private var lastLayoutWidth: CGFloat = -1
    // 审计 7-9：滚动区高上次值（初值 -1）。键盘升降只动工具栏锚点（keyboardLayoutGuide），
    // view 帧不动、滚动区帧变，故高门跟 scrollView.bounds.height 而非 view 高；
    // 门限 0.5pt，与 updatePreferredContentSize 同款防环口径。
    private var lastLayoutHeight: CGFloat = -1

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 草稿 pill 宽度兜底（2026-10-29，同上）：每次布局后按当前标题重算一次宽度
        // 约束常量，约束若在某次布局中被打破也能在下次布局恢复；同值重设不触发重排。
        refreshDraftPillWidth()
        // 109：工具栏宽变化（旋转/分屏/居中列切换）时重算草稿状态适配，320 宽下只留对勾、宽回升恢复文案。
        applyDraftStatusToolbarFit()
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
        // P1-18：宽变化时先同步正文区高度再算 sheet 高（updateTextViewHeight 自带
        // 0.5pt 防抖门限，高度不变不赋值，不会与布局轮次成环）。
        updateTextViewHeight()
        updatePreferredContentSize()
        // GIF 覆盖层：宽变（旋转/分屏/居中列切换）后附件位置重算。
        bodyGIFOverlay.update()
        headlineGIFOverlay.update()
        // 引用面板行正文 GIF 跟帧刷新（行宽落位后算附件矩形，签名未变时内部短路）。
        for overlay in quotePanelRowGIFOverlays.values { overlay.update() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // B 修法配套：退场换锚后若页面又出现（仅非交互式退场取消的理论路径），
        // 把底锚换回键盘顶，编辑态布局不受影响；正常首次出现时旗标为 false，无动作。
        if toolbarReanchoredForDismiss {
            toolbarReanchoredForDismiss = false
            toolbarBottomToKeyboardConstraint?.isActive = true
            toolbarBottomToSafeAreaConstraint?.isActive = false
        }
        // 编辑模式回到页面时重调刷新状态行，从选图/弹窗回来后状态行显隐不错位。
        if isEditMode {
            refreshStatusRowVisibility()
        }
        // GIF 覆盖层：页面回来时恢复播（viewWillDisappear 暂停过才有效）。
        bodyGIFOverlay.setVisible(true)
        headlineGIFOverlay.setVisible(true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // B 修法：只在真正被 dismiss 时换锚（isBeingDismissed 判定）；
        // 被选图/草稿箱等 modal 盖住时 isBeingDismissed 为 false，不换、不动编辑态布局。
        if isBeingDismissed {
            reanchorToolbarForDismiss()
            // GIF 覆盖层：页面真走时停播（被 modal 盖住时不停）。
            bodyGIFOverlay.setVisible(false)
            headlineGIFOverlay.setVisible(false)
        }
        // draftTimer 是 0.4s 一次性防抖，到点自释，不在这里失效（否则会丢
        // 一笔待保存的草稿）；deinit 仍保留作兜底。
    }

    /// 关闭退场 B 修法：退场开始时把工具栏底锚从键盘顶换成自身 safeArea 底，
    /// 整簇（工具栏行、限时行、展开的写给行、弹出框均锚在工具栏上）
    /// 钉回视图自身、随页滑走，不再被键盘 0.25s 收 vs 页面 0.5s 滑的时钟差落在屏底。
    /// 无跳变口径：换锚后的布局沿退场转场协调器同步播（与页面滑走同一时钟），
    /// 工具栏在视图内平滑滑到底边、随页出屏；无协调器（非动画退场，含减动效路径）
    /// 则立即落终值，视图本就瞬时消失，无可见跳变。编辑态（键盘立着时）仍钉键盘顶，本函数只在 dismiss 时跑。
    private func reanchorToolbarForDismiss() {
        guard !toolbarReanchoredForDismiss else { return }
        guard let keyboardConstraint = toolbarBottomToKeyboardConstraint,
              let safeAreaConstraint = toolbarBottomToSafeAreaConstraint else { return }
        toolbarReanchoredForDismiss = true
        keyboardConstraint.isActive = false
        safeAreaConstraint.isActive = true
        if let coordinator = transitionCoordinator {
            coordinator.animate(alongsideTransition: { _ in self.view.layoutIfNeeded() }, completion: nil)
        } else {
            view.layoutIfNeeded()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        composerDidAppear = true
        maybePresentStoredQuotePrompt()
        maybePresentEditCheckpointPrompt()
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
        // 87 包修法：转场里被跳过的 setNeedsLayout 在此补一次，让高度 settle；
        // 此时转场已完成，单次布局请求不重入，宽门仍兜底。
        view.superview?.setNeedsLayout()
    }

    deinit {
        draftTimer?.invalidate()
        pendingUndoTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - 布局（内容栈顺序即 E6 网页顺序；隐藏的 arranged 子项自动塌掉）

    private func buildLayout() {
        topBar.translatesAutoresizingMaskIntoConstraints = false
        toolbarContainer.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        // 52 批收键盘：滚动拖动即收（keyboardDismissMode）+ 点空白处收（下方 tap 手势，cancelsTouchesInView=false
        // 不吞控件点按；正文区点按由手势代理放行给 textView 聚焦，不走收键盘）。打开即自动聚焦（viewDidAppear）不动。
        // 焦点滚动口径钉死：滚动区可视区顶的计算口径钉死——默认 .automatic 会随
        // 呈现/安全区再补一份顶 inset，scrollFocusedFieldIntoView 按 contentInset.top
        // 算可视区顶就会错位；本页滚动区顶已锚顶栏底、不贴安全区，.never 让数学精确。
        scrollView.contentInsetAdjustmentBehavior = .never
        // 2026-11-16 跳动审计第三批第 3 条：外层滚动区设 delegate，只为
        // 键盘快照服务——键盘显示期间用户主动拖动（scrollViewWillBeginDragging）
        // 即作废弹出前存的旧位置，收起时不再滚回；类已随 UITextViewDelegate
        // 间接遵循 UIScrollViewDelegate，不再另声明。
        scrollView.delegate = self
        scrollView.delaysContentTouches = false
        scrollView.keyboardDismissMode = .onDrag
        let dismissTap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboardTap))
        dismissTap.cancelsTouchesInView = false
        dismissTap.delegate = self
        scrollView.addGestureRecognizer(dismissTap)
        contentView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 0
        contentStack.alignment = .fill
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.layoutMargins = UIEdgeInsets(top: BearySpace.lg, left: BearySpace.lg, bottom: BearySpace.md, right: BearySpace.lg)
        view.addSubview(topBar)
        view.addSubview(publishVisibilityRow)
        view.addSubview(toolbarContainer)
        view.addSubview(toolStripStack)
        view.addSubview(mentionTopRow)
        view.addSubview(scrollView)
        view.addSubview(transientBarContainer)
        scrollView.addSubview(contentView)
        contentView.addSubview(contentStack)
        // C1：正文从顶栏下方直接开始（scrollView 顶锚顶栏）；工具栏贴键盘上方，
        // 选择条贴工具栏上方；scrollView 底锚三档切换（见 updateScrollBottomAnchoring），初始锚准备发布行顶（行高 0 时即工具栏顶）。
        scrollBottomToPublishRowConstraint = scrollView.bottomAnchor.constraint(equalTo: publishVisibilityRow.topAnchor)
        scrollBottomToStripConstraint = scrollView.bottomAnchor.constraint(equalTo: toolStripStack.topAnchor)
        scrollBottomToViewConstraint = scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        // B 修法：工具栏底锚两档在此建好（键盘档激活、自身档待命），见声明注释。
        toolbarBottomToKeyboardConstraint = toolbarContainer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        toolbarBottomToSafeAreaConstraint = toolbarContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        toolbarBottomToKeyboardConstraint?.isActive = true
        toolbarBottomToSafeAreaConstraint?.isActive = false
        // 2026-10-31：限时行已删，滚动区底锚初始即准备发布行档（新建/编辑同值，
        // 后续由 updateScrollBottomAnchoring 按选择条/引用面板切换；原 48pt 限时行空间收回）。
        scrollBottomToPublishRowConstraint?.isActive = true
        // 选择条：竖栈，现只剩写给区（心情条第 27 项、天气条补缺 P2-20 已先后脱离栈）；
        // 全藏时栈高为 0，不占位。左右与工具栏同宽（跟随居中 608）。
        toolStripStack.axis = .vertical
        toolStripStack.spacing = 0
        toolStripStack.alignment = .fill
        toolStripStack.translatesAutoresizingMaskIntoConstraints = false
        // 浮条容器：竖栈装两条，间距 8；初始全藏、不占位。
        transientBarContainer.translatesAutoresizingMaskIntoConstraints = false
        transientBarStack.axis = .vertical
        transientBarStack.spacing = BearySpace.sm
        transientBarStack.alignment = .fill
        transientBarStack.translatesAutoresizingMaskIntoConstraints = false
        transientBarContainer.addSubview(transientBarStack)
        transientBarContainer.isHidden = true
        // 92 包整页列宽：贴边约束与居中约束二选一，由 updateColumnConstraints 按宽切换
        //（个人主页同款：lazy 式成对约束、状态变化时才切换）。居中约束初始不激活。
        // 窄屏分支：左右锚横向安全区（非 view 边缘）——竖屏安全区左右 inset 为 0，
        // 故竖屏几何不变；横屏（刘海/主屏幕指示器侧边 inset）与 iPad 窄分屏时，
        // 顶栏按钮、滚动内容、工具栏不再贴到安全区外。宽 ≥821 的居中约束不动。
        topBarLeadingConstraint = topBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor)
        topBarTrailingConstraint = topBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
        toolbarLeadingConstraint = toolbarContainer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16)
        toolbarTrailingConstraint = toolbarContainer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16)
        scrollLeadingConstraint = scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor)
        scrollTrailingConstraint = scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
        topBarCenterXConstraint = topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        topBarWidthConstraint = topBar.widthAnchor.constraint(equalToConstant: 600)
        toolbarCenterXConstraint = toolbarContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        toolbarWidthConstraint = toolbarContainer.widthAnchor.constraint(equalToConstant: 568)
        scrollCenterXConstraint = scrollView.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        scrollWidthConstraint = scrollView.widthAnchor.constraint(equalToConstant: 600)
        // 任务2：准备发布行高约束先建好（初值 0、不占位），显隐由
        // refreshPublishVisibilityRow 改它；约束在 buildLayout 建、样式在
        // buildPublishVisibilityRow 建，首帧布局前两者都已就位。
        publishVisibilityRowHeightConstraint = publishVisibilityRow.heightAnchor.constraint(equalToConstant: 0)
        // 顶部 @ 行高约束先建好（初值 0、不占位），显隐由 refreshMentionTopRow 改它；
        // 约束在 buildLayout 建、样式在 buildMentionTopRow 建，首帧布局前两者都已就位。
        mentionTopRowHeightConstraint = mentionTopRow.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBarLeadingConstraint!,
            topBarTrailingConstraint!,
            // v6：顶栏高 44，发布钮 36 居中后底部到分界线净留白 4（见 buildTopBar）。
            topBar.heightAnchor.constraint(equalToConstant: 44),
            // 任务2：准备发布行——工具栏正上方固定行（无内容时高 0、不占位），
            // 2026-11-22 纵向位置修：此前锚顶栏下方、滚动区顶锚它，正文非空行一出现
            // 即把整块内容顶下 42pt（标题上方空出一大段，134 实测）；改到底部后
            // 行出现只收滚动区底，标题与正文首行不动。左右跟滚动区走（居中 640 列下自动跟随），不另建列约束。
            publishVisibilityRow.bottomAnchor.constraint(equalTo: toolbarContainer.topAnchor),
            publishVisibilityRow.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            publishVisibilityRow.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            publishVisibilityRowHeightConstraint!,
            // 顶部 @ 行：顶栏正下方固定行（无收件人时高 0、不占位），滚动区顶锚它；
            // 左右跟滚动区走（居中 640 列下自动跟随），不另建列约束。
            mentionTopRow.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            mentionTopRow.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            mentionTopRow.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            mentionTopRowHeightConstraint!,
            scrollView.topAnchor.constraint(equalTo: mentionTopRow.bottomAnchor),
            toolbarBottomToKeyboardConstraint!,
            toolStripStack.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            toolStripStack.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            // 选择条底贴准备发布行顶（行高 0 时即工具栏顶；2026-11-22 随行移到底部改锚，原直接贴工具栏顶）。
            toolStripStack.bottomAnchor.constraint(equalTo: publishVisibilityRow.topAnchor),
            // 浮条容器：左右跟工具栏同宽；底边与工具栏顶边留 12pt
            //（2026-11-27 Li 定：跟 toolRowTopToSeparator 的 12pt 一致，约束定死；工具栏底锚键盘顶，键盘升起时浮条一起抬，间隙不变）。
            transientBarContainer.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            transientBarContainer.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            transientBarContainer.bottomAnchor.constraint(equalTo: toolbarContainer.topAnchor, constant: -BearySpace.md),
            transientBarStack.topAnchor.constraint(equalTo: transientBarContainer.topAnchor),
            transientBarStack.leadingAnchor.constraint(equalTo: transientBarContainer.leadingAnchor),
            transientBarStack.trailingAnchor.constraint(equalTo: transientBarContainer.trailingAnchor),
            transientBarStack.bottomAnchor.constraint(equalTo: transientBarContainer.bottomAnchor),
            toolbarLeadingConstraint!,
            toolbarTrailingConstraint!,
            scrollLeadingConstraint!,
            scrollTrailingConstraint!,
            contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            contentStack.topAnchor.constraint(equalTo: contentView.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    /// 92 包整页列宽：仅 iPad 且宽 ≥821 时顶栏/滚动区 640 居中、工具栏 608 居中（与旧居中卡几何一致），
    /// 窄屏恢复贴边；只在跨阈值时切换一次，分屏/旋转由 viewDidLayoutSubviews 的宽门驱动。
    private func updateColumnConstraints() {
        let centered = BearyDesktop.isWide(view.bounds.width)
        guard centered != isColumnCentered else { return }
        isColumnCentered = centered
        topBarLeadingConstraint?.isActive = !centered
        topBarTrailingConstraint?.isActive = !centered
        toolbarLeadingConstraint?.isActive = !centered
        toolbarTrailingConstraint?.isActive = !centered
        scrollLeadingConstraint?.isActive = !centered
        scrollTrailingConstraint?.isActive = !centered
        topBarCenterXConstraint?.isActive = centered
        topBarWidthConstraint?.isActive = centered
        toolbarCenterXConstraint?.isActive = centered
        toolbarWidthConstraint?.isActive = centered
        scrollCenterXConstraint?.isActive = centered
        scrollWidthConstraint?.isActive = centered
    }

    /// 92 包注：编辑器已改整页，下述“呈现层取宽/取高”不再适用于编辑器（仅邀请弹窗仍走
    /// 旧呈现层）；iPad 列宽现由本文件 updateColumnConstraints 定，preferredContentSize
    /// 不再决定外框尺寸，仅保留计算。
    /// L9 已确认：iPad 640 宽不在 preferredContentSize 里定——呈现层 BearyCenteredModal 的
    /// frameOfPresentedViewInContainerView 已写死 min(640, 容器宽 - 80) 居中，preferredContentSize
    /// 只被呈现层取高（宽由呈现层框定）；故本文件不另在呈现层定宽，宽口径以呈现层为准。
    /// Sheet 高跟随内容：preferredContentSize.height = 顶栏 44 + 内容栈 fitting 高。
    /// 呈现层（SceneDelegate 的底 sheet / 居中卡片，本文件不动它）把 preferred 当整页高、
    /// 再与 88%/80% 封顶取小，故只给栈高会少 44（顶栏高）、短内容仍需内滚 44；顶栏必须计入。
    /// 量取口径：contentStack.systemLayoutSizeFitting（给定当前宽、纵向压缩），
    /// 栈内隐藏的 arranged 子项自动塌掉，正文/已选 Chip 行/图片/状态行/
    /// 引用（lite 卡）/引用面板各区当前可见高度全计入；栈边距由 fitting 自带。
    /// A3：规则框已移出内容栈、浮在工具栏上方，不再计入栈高（它盖在滚动区
    /// 底部，不另占 sheet 高）。
    /// 变化小于 0.5pt 不赋值，避免改 preferred → 容器重布局 → viewDidLayoutSubviews 的循环。
    private func updatePreferredContentSize() {
        guard isViewLoaded else { return }
        // 首帧前 view.bounds 可能仍为 0：按窗口宽估算呈现宽（居中卡 min(640, 窗口宽-80)、
        // 底 sheet 即窗口宽），先算出非 0 的首帧高，不以占位满高上屏；布局落定后再纠正。
        let fittingWidth: CGFloat
        if view.bounds.width > 0 {
            fittingWidth = view.bounds.width
        } else {
            // S8：本分支 view.bounds 已知为 0，故不以它作中间回退；窗口宽为准，
            // 未挂窗时回退 trait 默认列宽。阈值 821 / 居中 640 不动。
            let screenWidth = view.window?.bounds.width ?? bearyFallbackWidth(for: view)
            fittingWidth = screenWidth >= 821 ? min(640, screenWidth - 80) : screenWidth
        }
        guard fittingWidth > 0 else { return }
        // 钉住的工具栏不在内容栈里：sheet 高须另加它（面板打开时它隐藏，计 0）。
        // 高度取容器 fitting（内容驱动：分隔线 1 + 间距 12 + 工具行 + 底 6），不硬编码；
        // 容器本身无高度约束，fitting 不会被自身约束带偏。
        let toolbarHeight: CGFloat
        if toolbarContainer.isHidden {
            toolbarHeight = 0
        } else {
            toolbarHeight = toolbarContainer.systemLayoutSizeFitting(
                CGSize(width: max(fittingWidth - 32, 0), height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
        }
        let targetSize = CGSize(width: fittingWidth, height: UIView.layoutFittingCompressedSize.height)
        let fitted = contentStack.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        // 顶部 @ 行不在内容栈里：出现时 sheet 高另加它。
        let mentionTopHeight = mentionTopRow.isHidden ? 0 : Self.mentionTopRowHeight
        // 任务2：准备发布行同样不在内容栈里：出现时 sheet 高另加它。
        let publishVisibilityHeight = publishVisibilityRow.isHidden ? 0 : (publishVisibilityRowHeightConstraint?.constant ?? 0)
        let total = fitted.height + 44 + toolbarHeight + mentionTopHeight + publishVisibilityHeight
        guard abs(preferredContentSize.height - total) > 0.5 else {
            return
        }
        preferredContentSize = CGSize(width: fittingWidth, height: total)
        setNeedsLayoutUnlessPresenting()
    }

    /// 87 包修法：转场进行中只改 preferredContentSize，不同步触发 superview 布局。
    /// 转场里 setNeedsLayout 会重入呈现层布局（天气看门狗事故同源）；且此时 sheet
    /// 容器布局本就从 preferredContentSize 读高，不会丢高度；转场结束后 viewDidAppear
    /// 补一次 setNeedsLayout 让高度 settle。判定用 UIKit 现成的 isBeingPresented，
    /// 不新增状态（呈现控制器类是 SceneDelegate.swift 文件私有的，跨文件读 flag
    /// 要改可见性，反而更重）。
    private func setNeedsLayoutUnlessPresenting() {
        if !isBeingPresented {
            view.superview?.setNeedsLayout()
        }
    }

    private func buildTopBar() {
        // 玻璃批：顶栏实色 surface 底会盖住 view 的玻璃背板，改 clear 让玻璃透出来；分隔线不动。
        topBar.backgroundColor = UIColor.clear
        topSeparator.backgroundColor = BearyColors.line
        // 全屏页左上角统一左箭头：此前是 plain X 叉叉，现改 icon_back 24pt
        // 墨色（深色反白走 ink 动态色）、44pt 热区；VoiceOver 读“返回”。
        // 行为不变：引用面板打开时本钮只退面板（面板现为通顶底 sheet，退面板即
        // 关 sheet，见 didTapCancel 的 quotePanelOpen 分支）；面板关着时点按
        // 仍走 didTapCancel 原取消流程（存草稿/清临时文件）。
        cancelButton.setTitle(nil, for: .normal)
        cancelButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        cancelButton.tintColor = BearyColors.ink
        cancelButton.accessibilityLabel = "返回"
        cancelButton.contentEdgeInsets = .zero
        cancelButton.addTarget(self, action: #selector(didTapCancel), for: .touchUpInside)
        cancelButton.bearyAddPressFeedback()
        titleLabel.text = isEditMode ? "编辑日记" : "新日记"
        // 审计-编辑器详情：顶栏标题走 Dynamic Type（正文标题输入框此前已
        // 走 scaledFont，此处补顶栏标题一处；窄屏压缩优先级 749 不动）。
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        // 返回按钮统一（第 3 组）：标题居中——钉顶栏中心线（defaultHigh，见下方
        // 约束注释：新建态右组宽、撞上时左移避让），左右各留 8pt 不等式不与
        // 左右钮重叠；窄屏先截断标题，抗压 749 不动。
        titleLabel.textAlignment = .center
        // L10：标题允许截断（单行尾部省略），不与左右钮重叠见下方不等式。
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        // 窄屏 5 项之 2：顶栏标题是明确的压缩项（749，低于按钮组）。
        // 旧口径把标题抗压钉死 required：320pt 下标题＋固定宽按钮组＋发布显式宽
        // 已超宽，required 对 required 成约束冲突、系统任意破一条，按钮会被
        // 截断或横向跳动。标题降到 749 后窄屏只压标题（单行尾截断、不断到
        // 看不见），草稿 pill（required）与可见性钮（下文 required）与发布显式宽
        // 全数保全；常态宽度够用时标题完整显示，布局语义不变。
        titleLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        // 限时态副标题：只在新建＋限时档时显（见 refreshTopTitle），小字弱色、
        // 与主标题同居中；默认隐藏，不占布局（无底锚，隐藏即不影响顶栏高）。
        limitedSubtitleLabel.text = "24 小时后自动私密"
        limitedSubtitleLabel.font = BearyDynamicType.captionFont()
        limitedSubtitleLabel.adjustsFontForContentSizeCategory = true
        limitedSubtitleLabel.textColor = BearyColors.gray
        limitedSubtitleLabel.textAlignment = .center
        limitedSubtitleLabel.numberOfLines = 1
        limitedSubtitleLabel.lineBreakMode = .byTruncatingTail
        limitedSubtitleLabel.isHidden = true
        limitedSubtitleLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        // 发布：墨底白字 pill + 发送图标（网页 obtn p）；禁用时按网页口径：无底灰字。
        publishButton.setTitle(isEditMode ? "保存" : "发布", for: .normal)
        // 按钮普查：36 高固定容器，标题走 cappedFont（上限 20，工厂紧凑款同款口径），
        // 默认字号下与原 14 一致，超大字号档不再被固定高度裁剪。
        publishButton.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 14, weight: .semibold))
        publishButton.titleLabel?.adjustsFontForContentSizeCategory = true
        publishButton.setImage(BearyIconImages.image(named: "icon_send", pointSize: 24), for: .normal)
        // 顶栏右上角三钮收紧（2026-10-31 真机报间距偏大）：发布 pill 左右内边距 12 → 10，
        // 宽度重算读 live 边距（refreshPublishButtonWidth），spinner 前沿同步 12 → 10，见下。
        publishButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        publishButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 0)
        // v6-4：发布钮高 44 → 36、pill 圆角随高取半 18；顶栏高 44 居中后底部到分界线净留白 4。其余样式与行为不动。
        publishButton.layer.cornerRadius = BearyCorners.single
        publishButton.layer.masksToBounds = true
        publishButton.addTarget(self, action: #selector(didTapPublish), for: .touchUpInside)
        // 发布中 spinner：平时停在发送图标位，发布/保存中时替下发送图标转圈（E3-4）。
        publishRingView.translatesAutoresizingMaskIntoConstraints = false
        publishRingView.image = BearyIconImages.image(named: "icon_refresh", pointSize: 18)
        publishRingView.tintColor = BearyColors.gray
        publishRingView.contentMode = .scaleAspectFit
        publishRingView.isHidden = true
        publishRingView.isUserInteractionEnabled = false
        publishButton.addSubview(publishRingView)
        NSLayoutConstraint.activate([
            publishRingView.leadingAnchor.constraint(equalTo: publishButton.leadingAnchor, constant: 10),
            publishRingView.centerYAnchor.constraint(equalTo: publishButton.centerYAnchor),
            publishRingView.widthAnchor.constraint(equalToConstant: 18),
            publishRingView.heightAnchor.constraint(equalToConstant: 18),
        ])
        for v in [cancelButton, titleLabel, limitedSubtitleLabel, publishButton, topSeparator] {
            v.translatesAutoresizingMaskIntoConstraints = false
            topBar.addSubview(v)
        }
        // v6-3：草稿 pill 文字 → 纯图标：官方 icon_diary 书本形 24pt 墨色（深色反白），
        // 无文字、无数量角标、44pt 热区，位置仍在发布钮左边；行为全保留（点开草稿箱、
        // 编辑态点它 toast 拦截、引用面板打开时随发布钮同藏、iPad 动作表单锚点仍为本钮，
        // 见 didTapDraftBox 与 setQuotePanelOpen）；数量只在草稿箱内可见，不再画在钮上。
        draftPillButton.setTitle(nil, for: .normal)
        draftPillButton.setAttributedTitle(nil, for: .normal)
        draftPillButton.setImage(BearyIconImages.image(named: "icon_diary", pointSize: 24), for: .normal)
        draftPillButton.tintColor = BearyColors.ink
        draftPillButton.accessibilityLabel = "草稿"
        draftPillButton.titleEdgeInsets = .zero
        draftPillButton.contentEdgeInsets = .zero
        draftPillButton.layer.cornerRadius = 0
        draftPillButton.layer.masksToBounds = false
        draftPillButton.layer.borderWidth = 0
        draftPillButton.addTarget(self, action: #selector(didTapDraftBox), for: .touchUpInside)
        draftPillButton.bearyAddPressFeedback()
        draftPillButton.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(draftPillButton)
        // 顶栏可见性钮：纯图标 24pt 墨色、44pt 热区，紧贴发布钮左侧（间距 8，与现行顶栏钮间距一致）；
        // 编辑模式隐藏（编辑不改可见性），图标随 selectedVisibilityPublished 走（见 refreshVisibilityButton）。
        visibilityButton.setImage(BearyIconImages.image(named: "icon_lock", pointSize: 24), for: .normal)
        visibilityButton.tintColor = BearyColors.ink
        visibilityButton.accessibilityLabel = "可见性"
        visibilityButton.accessibilityHint = "点开菜单选择私密、仅好友、公开、限时"
        // 12b：点开菜单直选，取代 #596 的点按四态循环（循环入口整段删除，不留两套入口）。
        // 系统 UIMenu（不自绘）：菜单内容由 refreshVisibilityButton 按当前档重建，当前档打勾。
        visibilityButton.menu = makeVisibilityMenu()
        visibilityButton.showsMenuAsPrimaryAction = true
        visibilityButton.bearyAddPressFeedback()
        visibilityButton.translatesAutoresizingMaskIntoConstraints = false
        visibilityButton.isHidden = isEditMode
        topBar.addSubview(visibilityButton)
        // 主标题垂直居中约束单独存：限时态上移 9pt（见 refreshTopTitle），其余态回 0。
        let titleCenterY = titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor)
        titleCenterY.isActive = true
        titleLabelCenterYConstraint = titleCenterY
        // 返回按钮统一（第 3 组）：标题按顶栏中心线居中，左右不等式防重叠、
        // 窄屏先截断标题；副标题与主标题同居中。
        // 几何注：新建态右组（草稿 44＋可见性 44＋发布约 100，含间距约 204）
        // 远宽于左侧返回钮 44，标题真居中会压住草稿钮；故居中约束只取
        // defaultHigh——能居中时居中（编辑态无可见性钮，完全居中），撞上时
        // 左移避让、不重叠、不断约束；两侧不等式仍为 required。
        // （本文件不用 withPriority：那是新手引导页的 private 扩展。）
        let titleCenterX = titleLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor)
        titleCenterX.priority = .defaultHigh
        let subtitleCenterX = limitedSubtitleLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor)
        subtitleCenterX.priority = .defaultHigh
        NSLayoutConstraint.activate([
            cancelButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 16),
            cancelButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            cancelButton.widthAnchor.constraint(equalToConstant: 44),
            cancelButton.heightAnchor.constraint(equalToConstant: 44),
            titleCenterX,
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: cancelButton.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: draftPillButton.leadingAnchor, constant: -8),
            // 限时态副标题：与主标题同居中、钉在主标题下方 2pt，右缘同主标题；
            // 隐藏时无底锚，不撑顶栏高。
            subtitleCenterX,
            limitedSubtitleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: cancelButton.trailingAnchor, constant: 8),
            limitedSubtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            limitedSubtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: draftPillButton.leadingAnchor, constant: -8),
            // 顶栏右上角三钮间距（样式规格定版）：钮间 gap 统一 8（草稿—可见性、可见性—发布、
            // 编辑态草稿—发布同口径）；右沿留白仍 16，与左沿关闭钮对称口径不变。
            visibilityButton.trailingAnchor.constraint(equalTo: publishButton.leadingAnchor, constant: -8),
            visibilityButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            visibilityButton.widthAnchor.constraint(equalToConstant: 44),
            visibilityButton.heightAnchor.constraint(equalToConstant: 44),
            draftPillButton.trailingAnchor.constraint(equalTo: isEditMode ? publishButton.leadingAnchor : visibilityButton.leadingAnchor, constant: -8),
            draftPillButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            draftPillButton.heightAnchor.constraint(equalToConstant: 44),
            publishButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -16),
            publishButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            publishButton.heightAnchor.constraint(equalToConstant: 36),
            topSeparator.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            topSeparator.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            // 全站分隔线统一 0.5pt（2026-11-21 Li 定），顶栏线与行间线同档。
            topSeparator.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        // 清单第 15 项：发布钮显式宽度约束（初值由 refreshPublishButtonWidth 按当前标题算出，
        // 此后标题/图标/边距每次变化都经 refreshPublishBusyState 重算，见该函数末尾）。
        let publishWidth = publishButton.widthAnchor.constraint(equalToConstant: 0)
        publishWidth.isActive = true
        publishWidthConstraint = publishWidth
        refreshPublishButtonWidth()
        refreshPublishAppearance()
        // 清单第 15 项：草稿 pill 显式宽度约束（随 pill 从工具栏搬到顶栏，口径不变；
        // 纯图标固定 44，宽度由 refreshDraftPillWidth 钉死，不再按标题/计数重算（审计第 25 项）。
        let draftPillWidth = draftPillButton.widthAnchor.constraint(equalToConstant: 0)
        draftPillWidth.isActive = true
        draftPillWidthConstraint = draftPillWidth
        refreshDraftPillWidth()
        refreshVisibilityButton()
        // 草稿 pill 抗压钉死（2026-10-29）：99 包真机上 pill 在工具栏右端完全不渲染，
        // 静态排查已排除隐藏/移除/宽度为 0/溢出；剩余疑似布局引擎在某次布局中压没了它，
        // 故把水平抗压提到 required，让标题先截断而不是 pill 被压没。
        draftPillButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        // 窄屏 5 项之 2：可见性钮同为固定 44 图标钮，抗压亦钉死，与草稿 pill
        // 同口径——窄屏先压的只能是已降到 749 的标题，不是图标钮。
        visibilityButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    /// 发布钮显式宽度（点赞钮同款修法）：UIButton 固有宽不含 titleEdgeInsets，
    /// 前沿自由的按钮按固有宽给帧时，标题会被左边距吃掉尾部（常态 6pt、发布中态 24pt，
    /// 后者会把“发布中…”裁成残字）。宽度按实测字宽重算：左右 content 边距 +
    /// 图宽 + 左右 title 边距 + 字宽；发布中态图为 nil、title 左边距取 publishSpinnerTitleInset 已含 spinner 位。
    /// 窄屏 5 项之 2：预留稳定宽度＝常态宽与忙态宽取大（与当前态无关重算，
    /// 不读 live 标题／图标，忙态切换时宽约束常量不再变、顶栏不再横向跳动；
    /// 代价是常态 pill 比文字宽约一格忙态增量，内容居中、仍是同一 pill，不改常态语义）。
    private func refreshPublishButtonWidth() {
        // 审计补漏：宽度按标题实际字体算（标题走 cappedFont 上限 20pt，
        // 原写死 14pt 量出的“发布中…”比大字号下实际窄约三分之一，pill 会裁标题）。
        let font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 14, weight: .semibold))
        func textWidth(_ text: String) -> CGFloat {
            return ceil((text as NSString).size(withAttributes: [NSAttributedString.Key.font: font]).width)
        }
        let contentLeft = publishButton.contentEdgeInsets.left
        let contentRight = publishButton.contentEdgeInsets.right
        let titleRight = publishButton.titleEdgeInsets.right
        let normalTitle = isEditMode ? "保存" : "发布"
        let busyTitle = isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing
        let sendImageWidth = BearyIconImages.image(named: "icon_send", pointSize: 24)?.size.width ?? 24
        let normalWidth = contentLeft + sendImageWidth + 6 + textWidth(normalTitle) + titleRight + contentRight
        let busyWidth = contentLeft + Self.publishSpinnerTitleInset + textWidth(busyTitle) + titleRight + contentRight
        publishWidthConstraint?.constant = max(normalWidth, busyWidth)
    }

    /// 发布钮外观跟随启用态（updatePublishState 只改 isEnabled，这里同步颜色/底色）。
    private func refreshPublishAppearance() {
        // 审计-编辑器详情：视觉禁用态与 VoiceOver 同步——只按 isEnabled
        // 挂/摘 .notEnabled，不按外观。空正文现为真禁用（见 updatePublishState），
        // 禁用态带 .notEnabled 与事实一致（旧 U13 可点置灰分支已随真禁用删除）。
        if publishButton.isEnabled {
            publishButton.accessibilityTraits.remove(.notEnabled)
        } else {
            publishButton.accessibilityTraits.insert(.notEnabled)
        }
        if publishButton.isEnabled {
            // 2026-11-18 Li 定：亮起态须一眼能点——墨底＋bg 字（登录钮／换一篇／
            // 位置浮层确认钮同款主按钮口径）。旧 surface2 柔和灰底＋墨字与页面白底
            // 几乎没差，看着就像置灰（2026-11-14 的旧口径作废）。
            publishButton.backgroundColor = BearyColors.ink
            publishButton.setTitleColor(BearyColors.bg, for: .normal)
            publishButton.tintColor = BearyColors.bg
        } else {
            publishButton.backgroundColor = BearyColors.surface2
            publishButton.setTitleColor(BearyColors.gray, for: .normal)
            publishButton.tintColor = BearyColors.gray
        }
    }

    // 109：标题输入区见 buildHeadlineField（内容栈首项）；进页聚焦默认
    // 仍只走正文 textView（见 viewDidAppear），标题框点按聚焦、回车跳正文。

    /// 109 标题输入区（新写）：内容栈首项。单行 UITextView + 底部细线，
    /// 回车跳正文；输入变化即走草稿防抖保存（与正文同流），不另起定时器。
    private func buildHeadlineField() {
        headlineWrap.translatesAutoresizingMaskIntoConstraints = false
        headlineField.translatesAutoresizingMaskIntoConstraints = false
        headlinePlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        headlineClearButton.translatesAutoresizingMaskIntoConstraints = false
        headlineRule.translatesAutoresizingMaskIntoConstraints = false
        headlineField.font = headlineFont
        headlineField.textColor = BearyColors.ink
        headlineField.backgroundColor = UIColor.clear
        headlineField.textContainerInset = UIEdgeInsets.zero
        headlineField.textContainer.lineFragmentPadding = 0
        // 单行口径：容器宽钉死为超大值、不跟随视图宽，文字只沿一行横向走，
        // 超长时框内横向滚动（原 UITextField 同款行为）；换行在 delegate 里拦。
        headlineField.textContainer.widthTracksTextView = false
        headlineField.textContainer.size = CGSize(width: 10000, height: 64)
        headlineField.isScrollEnabled = true
        headlineField.showsHorizontalScrollIndicator = false
        headlineField.showsVerticalScrollIndicator = false
        headlineField.returnKeyType = .next
        headlineField.delegate = self
        headlineField.typingAttributes = [.font: headlineFont, .foregroundColor: BearyColors.ink]
        headlinePlaceholderLabel.text = NSLocalizedString("composer.headline.placeholder", comment: "")
        headlinePlaceholderLabel.font = headlinePlaceholderFont
        headlinePlaceholderLabel.textColor = BearyColors.gray
        headlinePlaceholderLabel.isUserInteractionEnabled = false
        // 窄屏 5 项之 5：标题清除钮改官方 beary-ui icon_close（16pt，与位置
        // 清除钮同口径），不再混用 SF Symbol xmark.circle.fill——本文件内
        // 关闭类图标至此一律 icon_close，不补新资产、不自绘。
        headlineClearButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 16), for: .normal)
        headlineClearButton.tintColor = BearyColors.gray
        headlineClearButton.isHidden = true
        headlineClearButton.addTarget(self, action: #selector(clearHeadline), for: .touchUpInside)
        headlineRule.backgroundColor = BearyColors.line
        headlineWrap.addSubview(headlineField)
        headlineWrap.addSubview(headlinePlaceholderLabel)
        headlineWrap.addSubview(headlineClearButton)
        headlineWrap.addSubview(headlineRule)
        contentStack.addArrangedSubview(headlineWrap)
        headlineHeightConstraint = headlineField.heightAnchor.constraint(equalToConstant: max(28, ceil(headlineFont.lineHeight) + 2))
        NSLayoutConstraint.activate([
            headlineField.topAnchor.constraint(equalTo: headlineWrap.topAnchor),
            headlineField.leadingAnchor.constraint(equalTo: headlineWrap.leadingAnchor),
            headlineField.trailingAnchor.constraint(equalTo: headlineWrap.trailingAnchor),
            headlineHeightConstraint!,
            headlinePlaceholderLabel.topAnchor.constraint(equalTo: headlineField.topAnchor),
            headlinePlaceholderLabel.leadingAnchor.constraint(equalTo: headlineField.leadingAnchor),
            headlinePlaceholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: headlineWrap.trailingAnchor),
            headlineClearButton.trailingAnchor.constraint(equalTo: headlineWrap.trailingAnchor),
            headlineClearButton.centerYAnchor.constraint(equalTo: headlineField.centerYAnchor),
            headlineClearButton.widthAnchor.constraint(equalToConstant: 22),
            headlineClearButton.heightAnchor.constraint(equalToConstant: 22),
            headlineRule.topAnchor.constraint(equalTo: headlineField.bottomAnchor, constant: 6),
            headlineRule.leadingAnchor.constraint(equalTo: headlineWrap.leadingAnchor),
            headlineRule.trailingAnchor.constraint(equalTo: headlineWrap.trailingAnchor),
            headlineRule.heightAnchor.constraint(equalToConstant: 0.5),
            headlineRule.bottomAnchor.constraint(equalTo: headlineWrap.bottomAnchor),
        ])
        // 审计三轮第 2 项：命中钮不进 headlineWrap（44 高以标题行为中心会伸出 wrap
        // 上沿、命中又被 wrap 边界裁掉），改浮在内容栈上层，右缘与视觉钮对齐，
        // 全 44×44 都在内容栈内可点；视觉钮只留样子，读屏元素只留命中钮。
        headlineClearHitButton.translatesAutoresizingMaskIntoConstraints = false
        headlineClearHitButton.addTarget(self, action: #selector(clearHeadline), for: .touchUpInside)
        headlineClearHitButton.accessibilityLabel = "清除标题"
        headlineClearButton.isAccessibilityElement = false
        contentStack.addSubview(headlineClearHitButton)
        NSLayoutConstraint.activate([
            headlineClearHitButton.trailingAnchor.constraint(equalTo: headlineClearButton.trailingAnchor),
            headlineClearHitButton.centerYAnchor.constraint(equalTo: headlineClearButton.centerYAnchor),
            headlineClearHitButton.widthAnchor.constraint(equalToConstant: 44),
            headlineClearHitButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        // 2026-11-22 纵向位置修（问题 A）：标题字顶离顶栏分隔线约 19pt，
        // 正文首行字顶离标题分隔线也应约 19pt 才平均；1.7 倍行高使正文首行字顶
        // 本就比标题多低约 13pt（首行基线在片段顶 + ascender×1.7），故标题后
        // 间距取 6（6 + 13 ≈ 19），原 10 会让正文再低 4pt。
        contentStack.setCustomSpacing(6, after: headlineWrap)
    }

    @objc private func clearHeadline() {
        headlineField.attributedText = NSAttributedString()
        headlineField.typingAttributes = [.font: headlineFont, .foregroundColor: BearyColors.ink]
        headlineDidChange()
    }

    /// 标题占位与清除钮：占位只在空标题时显；清除钮只在编辑中且非空时显，
    /// 显时正文右留 44pt 不让末字被 44pt 命中钮盖住（原 28pt 只够 22pt 视觉钮）。
    private func refreshHeadlineChrome() {
        let empty = (headlineField.attributedText?.length ?? 0) == 0
        headlinePlaceholderLabel.isHidden = !empty
        let showClear = headlineField.isFirstResponder && !empty
        headlineClearButton.isHidden = !showClear
        headlineClearHitButton.isHidden = !showClear
        headlineField.textContainerInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: showClear ? 44 : 0)
    }

    /// 标题回填/清空统一入口：纯文本记号转回熊脸附件（换行压成空格保单行），
    /// 之后 typingAttributes 复位，免得附件后的打字跟了附件字体。
    private func setHeadlineText(_ plain: String?) {
        let text = (plain ?? "").replacingOccurrences(of: "\n", with: " ")
        headlineField.attributedText = BearyText.inlineAttributedText(from: text, font: headlineFont, color: BearyColors.ink, paragraphStyle: nil, dark: headlineIsDark, gifImageKeys: inlineGifKeys, gifFirstFrames: gifFirstFrames)
        headlineField.typingAttributes = [.font: headlineFont, .foregroundColor: BearyColors.ink]
        refreshHeadlineChrome()
        // 回填／清空后标题 GIF 覆盖层同步（附件重建过，位置要重算）。
        refreshEditorGIFOverlays()
    }

    /// 标题长度按字素簇计（Li 2026-11-23 定：规范口径就是字素簇，用户数
    /// 的是“字”——一个表情计 1 字；Swift `.count` 即字素簇数）。
    /// 注意：服务端 normalizeEntryTitle 仍用 JS `[...t].length`（码点数）
    /// 校验，30 簇内含多个 ZWJ 组合表情时码点数可能超 30，发布会被服务端
    /// 400 title too long 拒掉——这是字素簇口径留下的已知缺口，服务端
    /// 校验口径另核，本支只改 App 侧计数与截断。截断按簇从尾删，永不拆散
    /// 一个组合表情；若截断点落在末尾心情记号内，整条记号一起删，免得记号
    /// 被截成半截 literal 文本。
    private static func truncatedHeadline(_ text: String) -> String {
        var result = text
        while result.count > headlineMaxLength {
            if let range = result.range(of: #"\[mood:[a-z_]+\]$|\[gif:[a-z0-9]+\]$"#, options: .regularExpression) {
                result.removeSubrange(range)
            } else {
                result = String(result.dropLast())
            }
        }
        return result
    }

    private func headlineDidChange() {
        // GIF 覆盖层先刷新：标题打字走 textViewDidChange 的 headline 分支
        // 进来、清标题等程序化路径直接调这里，附件位置与覆盖视图同步。
        refreshEditorGIFOverlays()
        // 审计第 26 项：标题变化（打字、清标题、图片插入、粘贴改写均走这里）
        // 递增编辑版本，使在途的异步草稿恢复不再覆盖已填的标题。
        editorEditVersion += 1
        refreshHeadlineChrome()
        // 组词中的拼音组合串不截断（marked 时不动，落字后再按 30 字封顶），
        // 否则中文输入法组词会被打断。
        if headlineField.markedTextRange == nil {
            let plain = BearyText.inlinePlainText(from: headlineField.attributedText)
            if plain.count > Self.headlineMaxLength {
                setHeadlineText(Self.truncatedHeadline(plain))
                headlineField.selectedRange = NSRange(location: headlineField.attributedText?.length ?? 0, length: 0)
                // 112：此前超长直接取 prefix(30) 是静默截断；本轮首次截断给一次 toast。
                showHeadlineLimitToastIfNeeded()
            } else if plain.count < Self.headlineMaxLength {
                // 注意是严格 < 30 才重置：截断落点正好 30 不算回落，见标记处注释。
                headlineLimitToastShown = false
            }
        }
        updatePublishState()
        scheduleDraftSave()
    }

    /// 标题聚焦（2026-11-01 Li 定：点标题只聚焦，不做任何页面滚动/跳动）。
    /// 此前“先上滑、0.35 秒后闪回标题行”正是本函数 + 键盘完成回调的
    /// 标题抵消/守卫复查两路打架所致；本支把标题滚动链整段删掉
    /// （快照/代次/延迟复查/抵消/守卫函数/滚动区 delegate 守卫一并清），
    /// 不留半截逻辑。标题本身是单行输入框，聚焦后光标即在可视区内，
    /// 不需要外层滚动兜底；正文聚焦滚动口径一字不动。
    private func headlineDidBeginEditing() {
        lastFocusedComposerInput = .headline
        refreshHeadlineChrome()
    }

    /// 112：标题超限截断提示，本轮只弹一次（见 headlineLimitToastShown 注释）。
    private func showHeadlineLimitToastIfNeeded() {
        guard !headlineLimitToastShown else { return }
        headlineLimitToastShown = true
        showToast(message: "标题最多 30 字")
    }

    private func buildTextArea() {
        buildHeadlineField()
        textView.delegate = self
        textView.font = bodyFont
        textView.textColor = BearyColors.ink
        // 无框正文：透明底。正式修法（2026-10-26，微信输入法×编辑器隔离结论）：
        // 根因是正文区自身滚动关闭——isScrollEnabled=false 时微信输入法打不上字，
        // 改 true 后真机已证实能打，故自身滚动保持开启，绝不能改回去。
        // typingAttributes 恢复段落样式 lineHeightMultiple=1.7（网页版行高）：
        // 之前去掉段落样式只证明了它单独不是根因；段落样式×可滚动这个组合此前
        // 从未在真机验过，组合待真机复验。
        // 已填入的正文行高仍由 applyBodyLineHeight() 套 1.7（见 setupEditContent/restoreDraft）。
        // 编辑器批：倍数抽成局部量，placeholder 基线偏移与 caret 锚定同用它（见下）。
        let bodyLineMultiple: CGFloat = 1.7
        let bodyParagraph = NSMutableParagraphStyle()
        bodyParagraph.lineHeightMultiple = bodyLineMultiple
        textView.typingAttributes = [.font: bodyFont, .foregroundColor: BearyColors.ink, .paragraphStyle: bodyParagraph]
        // caret 锚定同用该倍数（见 BearyBodyTextView.fixedLineHeightMultiple）：光标处
        // 属性 lookup 在输入法提交文本上不可靠，固定倍数优先，防回退居中致光标偏上。
        textView.fixedLineHeightMultiple = bodyLineMultiple
        textView.backgroundColor = UIColor.clear
        textView.layer.cornerRadius = 0
        textView.isScrollEnabled = true
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainerInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        placeholderLabel.text = "写一点，留一点"
        placeholderLabel.font = bodyFont
        placeholderLabel.textColor = BearyColors.alpha(BearyColors.gray, 0.7)
        textView.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(textView)
        textView.addSubview(placeholderLabel)
        let textHeightConstraint = textView.heightAnchor.constraint(equalToConstant: 140)
        textViewHeightConstraint = textHeightConstraint
        let placeholderTop = placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor, constant: bodyFont.ascender * (bodyLineMultiple - 1))
        placeholderTopConstraint = placeholderTop
        NSLayoutConstraint.activate([
            // 自身滚动开启后 textView 无内在高度：先给下限 140（正式修法前原值），
            // 实际高度由 updateTextViewHeight() 随 contentSize 动态更新（下限 140、上限按 sheet 封顶算）。
            textHeightConstraint,
            // 编辑器批同款（基线对齐）：1.7 倍行高把首行基线推到片段顶 + ascender × 倍数，
            // 占位 label 若贴顶 0，其基线会比打出来的字高 ascender × (倍数 − 1)，
            // 空态占位与落字位置对不上；占位顶下移该量，让两者基线重合。
            placeholderTop,
            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: textView.trailingAnchor),
        ])
        contentStack.setCustomSpacing(12, after: textView)
    }

    /// 正文区动态高度：随内容撑高（下限 140），上限按 sheet 可用高度封顶，
    /// 让工具栏始终可见、超长只在区内滚动。
    /// 封顶依据（不拍脑袋）：呈现层封顶见 SceneDelegate.configureComposerPresentation
    /// （宽 ≥821 居中卡）与 BearyCenteredModal.frameOfPresentedViewInContainerView
    /// （卡高 = 容器高 × 0.80）；窄屏底 sheet 为容器高 × 0.88（同函数注释）。
    /// 容器高取 view.window bounds（未挂窗时回退屏高），窗口宽阈值 821 与呈现层分流一致。
    private func updateTextViewHeight() {
        guard isViewLoaded, let heightConstraint = textViewHeightConstraint else { return }
        // 宽度：布局前 bounds 可能为 0，走 updatePreferredContentSize 同款窗口宽估算
        // （未挂窗回退 trait 默认列宽）；前两支已处理 textView/view 的实宽，本支 view 宽已知为 0。
        let width: CGFloat
        if textView.bounds.width > 0 {
            width = textView.bounds.width
        } else if view.bounds.width > 0 {
            width = view.bounds.width
        } else {
            let screenWidth = view.window?.bounds.width ?? bearyFallbackWidth(for: view)
            width = screenWidth >= 821 ? min(640, screenWidth - 80) : screenWidth
        }
        guard width > 0 else { return }
        let contentHeight = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        // 栈内除正文外的高度：当前栈 fitting 高减去当前正文约束高（间距已含在 fitting 内）。
        let fittingWidth = view.bounds.width > 0 ? view.bounds.width : width
        let stackHeight = contentStack.systemLayoutSizeFitting(
            CGSize(width: fittingWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        let othersHeight = stackHeight - heightConstraint.constant
        // 钉住的工具栏不在内容栈里：同 updatePreferredContentSize 口径另加（隐藏计 0）。
        let toolbarHeight: CGFloat
        if toolbarContainer.isHidden {
            toolbarHeight = 0
        } else {
            toolbarHeight = toolbarContainer.systemLayoutSizeFitting(
                CGSize(width: max(fittingWidth - 32, 0), height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
        }
        // 2026-11-01 空白根因修：旧口径按底 sheet 封顶（容器高 ×0.88/0.80）
        // 再减顶栏/工具栏/其他区/键盘高算正文高，但编辑器自 92 包起已是
        // .fullScreen 整页（SceneDelegate.configureComposerPresentation），
        // 0.88 系数本身就是 sheet 时代残留；更关键的是正文高只随内容走，
        // 内容栈顶对齐、短于滚动区时，滚动区剩余高度就成了正文末行与
        // 工具栏之间的死空白——键盘收起实测约 114pt、升起实测约 150pt，
        // 与键盘 inset 无关（收起时 inset 已为 0，升起也有空白）。
        // 新口径：正文区撑满滚动区可用高（滚动区帧底已锚工具栏顶、
        // 工具栏底已锚键盘顶，键盘高不再另减，减了就是 double-count）。
        // 内容短时区高 = 可用高，空白变可点按的正文区（点按落光标到末尾）；
        // 内容长时区高仍 = 可用高，超长走正文内层滚动，工具栏始终可见。
        // 下限仍保 140（可用高不足时外层滚动兜底，口径不变）。
        // 撑满口径下 toolbarHeight 不再参与目标计算（滚动区帧高已含工具栏位置），
        // 仅未布局回退分支仍用它。
        let availableHeight = scrollView.bounds.height
        let target: CGFloat
        if availableHeight > 0 {
            target = max(140, availableHeight - othersHeight)
        } else {
            // 未布局时 bounds 为 0：回退旧封顶口径，布局落定后重算纠正。
            let containerHeight = view.window?.bounds.height ?? view.bounds.height
            let windowWidth = view.window?.bounds.width ?? bearyFallbackWidth(for: view)
            let sheetCap = containerHeight * (windowWidth >= 821 ? 0.80 : 0.88)
            let cap = sheetCap - 44 - toolbarHeight - othersHeight - currentKeyboardHeight
            target = min(max(contentHeight, 140), max(140, cap))
        }
        guard abs(heightConstraint.constant - target) > 0.5 else { return }
        heightConstraint.constant = target
    }

    /// 已填入的正文套 1.7 行高（只换呈现属性，不改文字与光标语义；空文本只留 typingAttributes）。
    private func applyBodyLineHeight() {
        let current = textView.attributedText ?? NSAttributedString()
        guard current.length > 0 else { return }
        let savedRange = textView.selectedRange
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.7
        // 只换呈现属性：附件格原样保留（熊脸图与内联 GIF 不被纯文本重建吃掉），
        // 文字格换正文字体 + 墨色 + 1.7 行高。
        let styled = NSMutableAttributedString()
        let fullString = current.string as NSString
        current.enumerateAttributes(in: NSRange(location: 0, length: current.length), options: []) { attrs, range, _ in
            if attrs[BearyText.inlineMoodKeyAttribute] != nil
                || attrs[BearyText.inlineGifKeyAttribute] != nil {
                styled.append(current.attributedSubstring(from: range))
            } else {
                var newAttrs = attrs
                newAttrs[.font] = effectiveBodyFont
                newAttrs[.foregroundColor] = BearyColors.ink
                newAttrs[.paragraphStyle] = paragraph
                styled.append(NSAttributedString(string: fullString.substring(with: range), attributes: newAttrs))
            }
        }
        textView.attributedText = styled
        let maxLocation = styled.length
        let location = min(savedRange.location, maxLocation)
        let length = min(savedRange.length, maxLocation - location)
        textView.selectedRange = NSRange(location: location, length: length)
    }

    // 顶部 @ 提示行：顶栏下方固定 44 高行，内一条与底部 chip 同款的 surface2 条
    //（13 字、“提到 昵称”、圆角 pill）；有收件人才出现，写字时不随正文滚动；
    //点按同底部 chip，走 openToolStrip(.recipient)，在选人条里清除/重选；
    //引用面板打开时同其他编辑器 chrome 一并隐藏。
    private func buildMentionTopRow() {
        mentionTopRow.translatesAutoresizingMaskIntoConstraints = false
        mentionTopRow.isHidden = true
        mentionTopPill.translatesAutoresizingMaskIntoConstraints = false
        mentionTopPill.titleLabel?.font = BearyDynamicType.secondaryFont()
        mentionTopPill.titleLabel?.numberOfLines = 1
        mentionTopPill.titleLabel?.lineBreakMode = .byTruncatingTail
        mentionTopPill.setTitleColor(BearyColors.ink, for: .normal)
        mentionTopPill.backgroundColor = BearyColors.surface2
        mentionTopPill.layer.cornerRadius = 999
        mentionTopPill.layer.masksToBounds = true
        mentionTopPill.contentHorizontalAlignment = .left
        mentionTopPill.contentEdgeInsets = UIEdgeInsets(top: 7, left: 12, bottom: 7, right: 12)
        mentionTopPill.addTarget(self, action: #selector(didTapMentionTopRow), for: .touchUpInside)
        mentionTopPill.bearyAddPressFeedback()
        mentionTopRow.addSubview(mentionTopPill)
        NSLayoutConstraint.activate([
            mentionTopPill.leadingAnchor.constraint(equalTo: mentionTopRow.leadingAnchor, constant: 16),
            mentionTopPill.trailingAnchor.constraint(equalTo: mentionTopRow.trailingAnchor, constant: -16),
            mentionTopPill.centerYAnchor.constraint(equalTo: mentionTopRow.centerYAnchor),
            mentionTopPill.heightAnchor.constraint(equalToConstant: 30),
        ])
    }

    // MARK: - @（写给区：仅已选 chip；空态虚线“@ 谁”钮已删，未选时本区塌为 0 高；
    // 只选一人、不可 @ 自己；@ 提醒无按篇开关；编辑模式可改选可清除，见 refreshRecipientRow 编辑分支）

    private func buildRecipientRow() {
        recipientSection.axis = .vertical
        recipientSection.spacing = 8
        recipientSection.alignment = .fill
        recipientLine.axis = .horizontal
        recipientLine.spacing = 8
        recipientLine.alignment = .center
        // 已选 chip：黑白灰新标准改灰底（与内容区 chip 同口径）；原橙 13% 混色已删。
        recipientChipView.backgroundColor = BearyColors.surface2
        recipientChipView.layer.cornerRadius = 15
        recipientChipView.layer.masksToBounds = true
        // 胶囊只取内容宽（搜索 pill #1869 同款 bug）：recipientLine 是 .fill
        // 横栈、行内只有这一枚 chip，无贴紧度时剩余宽度全被胶囊吸走、拉满整行。
        recipientChipView.setContentHuggingPriority(.required, for: .horizontal)
        recipientChipView.setContentCompressionResistancePriority(.required, for: .horizontal)
        recipientChipAvatar.contentMode = .scaleAspectFill
        recipientChipAvatar.clipsToBounds = true
        recipientChipAvatar.layer.cornerRadius = 11
        recipientChipAvatar.layer.masksToBounds = true
        recipientChipFallback.font = UIFont.boldSystemFont(ofSize: 12)
        recipientChipFallback.textColor = BearyColors.ink
        // 首字头像占位与页底同色（跟首页 bg 走，深纯黑／浅白），不再铺 surface 灰块。
        recipientChipFallback.backgroundColor = BearyColors.bg
        recipientChipFallback.textAlignment = .center
        recipientChipFallback.layer.cornerRadius = 11
        recipientChipFallback.layer.masksToBounds = true
        recipientChipName.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        recipientChipName.textColor = BearyColors.ink
        // I6：写给 chip 清除改用 icon_close 资产（不再用文字 ×）。
        // D-G8：网页 .addr-x 图标 11px（钮框仍 18），原 12 改 11。
        recipientClearButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 11), for: .normal)
        recipientClearButton.tintColor = BearyColors.gray
        recipientClearButton.backgroundColor = BearyColors.alpha(BearyColors.ink, 0.10)
        recipientClearButton.layer.cornerRadius = 9
        recipientClearButton.layer.masksToBounds = true
        recipientClearButton.addTarget(self, action: #selector(didTapClearRecipient), for: .touchUpInside)
        recipientClearButton.bearyAddPressFeedback()
        recipientSection.translatesAutoresizingMaskIntoConstraints = false
        recipientLine.translatesAutoresizingMaskIntoConstraints = false
        recipientChipView.translatesAutoresizingMaskIntoConstraints = false
        recipientChipAvatar.translatesAutoresizingMaskIntoConstraints = false
        recipientChipFallback.translatesAutoresizingMaskIntoConstraints = false
        recipientChipName.translatesAutoresizingMaskIntoConstraints = false
        recipientClearButton.translatesAutoresizingMaskIntoConstraints = false
        toolStripStack.addArrangedSubview(recipientSection)
        recipientSection.isHidden = true
        recipientSection.addArrangedSubview(recipientLine)
        recipientLine.addArrangedSubview(recipientChipView)
        recipientChipView.addSubview(recipientChipAvatar)
        recipientChipView.addSubview(recipientChipFallback)
        recipientChipView.addSubview(recipientChipName)
        recipientChipView.addSubview(recipientClearButton)
        NSLayoutConstraint.activate([
            recipientChipAvatar.leadingAnchor.constraint(equalTo: recipientChipView.leadingAnchor, constant: 4),
            recipientChipAvatar.centerYAnchor.constraint(equalTo: recipientChipView.centerYAnchor),
            recipientChipAvatar.widthAnchor.constraint(equalToConstant: 22),
            recipientChipAvatar.heightAnchor.constraint(equalToConstant: 22),
            recipientChipFallback.leadingAnchor.constraint(equalTo: recipientChipView.leadingAnchor, constant: 4),
            recipientChipFallback.centerYAnchor.constraint(equalTo: recipientChipView.centerYAnchor),
            recipientChipFallback.widthAnchor.constraint(equalToConstant: 22),
            recipientChipFallback.heightAnchor.constraint(equalToConstant: 22),
            recipientChipName.leadingAnchor.constraint(equalTo: recipientChipView.leadingAnchor, constant: 33),
            recipientChipName.centerYAnchor.constraint(equalTo: recipientChipView.centerYAnchor),
            recipientClearButton.leadingAnchor.constraint(equalTo: recipientChipName.trailingAnchor, constant: 7),
            recipientClearButton.trailingAnchor.constraint(equalTo: recipientChipView.trailingAnchor, constant: -4),
            recipientClearButton.centerYAnchor.constraint(equalTo: recipientChipView.centerYAnchor),
            recipientClearButton.widthAnchor.constraint(equalToConstant: 18),
            recipientClearButton.heightAnchor.constraint(equalToConstant: 18),
            recipientChipView.heightAnchor.constraint(equalToConstant: 30),
        ])
        refreshRecipientRow()
    }

    /// @ 行状态：新建未选 → 区内无内容（高度塌为 0）；新建已选 → chip + ×；
    /// 编辑模式 → 可改选可清除：已清除且未重选 → 区内无内容；已改选 → 新 chip + ×；
    /// 未动 → 原 @ chip + ×；编辑且无 @ → 区内无内容。
    private func refreshRecipientRow() {
        if isEditMode {
            if editMentionCleared, selectedRecipient == nil {
                recipientChipView.isHidden = true
            } else if let user = selectedRecipient {
                let name: String
                if let display = user.displayName {
                    name = display
                } else if let handle = user.handle {
                    name = handle
                } else {
                    name = "用户"
                }
                // handle 自带 @（如 @user11）：显示前去掉开头的 @ 再由胶囊补一个，
                // 否则成 @@；fallback 首字母同理（否则显示 "@"）。只改显示，不动服务端数据。
                let shownName = name.hasPrefix("@") ? String(name.dropFirst()) : name
                recipientChipView.isHidden = false
                if let avatarPath = user.avatarUrl, let url = BearyImageURLs.avatarURL(avatarPath) {
                    recipientChipAvatar.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 22 * UIScreen.main.scale)
                    recipientChipAvatar.isHidden = false
                    recipientChipFallback.isHidden = true
                } else {
                    recipientChipAvatar.isHidden = true
                    recipientChipFallback.isHidden = false
                    recipientChipFallback.text = String(shownName.prefix(1)).uppercased()
                }
                recipientChipName.text = "@" + shownName
                recipientClearButton.isHidden = false
            } else if let name = lockedRecipientName {
                // 同上：locked 名也可能带 @，显示前去掉再补一个。
                let shownName = name.hasPrefix("@") ? String(name.dropFirst()) : name
                recipientChipView.isHidden = false
                recipientChipAvatar.isHidden = true
                recipientChipFallback.isHidden = false
                recipientChipFallback.text = String(shownName.prefix(1)).uppercased()
                recipientChipName.text = "@" + shownName
                recipientClearButton.isHidden = false
            } else {
                recipientChipView.isHidden = true
            }
            refreshSelectedChips()
            return
        }
        if let user = selectedRecipient {
            let name: String
            if let display = user.displayName {
                name = display
            } else if let handle = user.handle {
                name = handle
            } else {
                name = "用户"
            }
            // 同上：handle 自带 @，显示前去掉再补一个，否则成 @@。
            let shownName = name.hasPrefix("@") ? String(name.dropFirst()) : name
            recipientChipView.isHidden = false
            if let avatarPath = user.avatarUrl, let url = BearyImageURLs.avatarURL(avatarPath) {
                recipientChipAvatar.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 22 * UIScreen.main.scale)
                recipientChipAvatar.isHidden = false
                recipientChipFallback.isHidden = true
            } else {
                recipientChipAvatar.isHidden = true
                recipientChipFallback.isHidden = false
                recipientChipFallback.text = String(shownName.prefix(1)).uppercased()
            }
            recipientChipName.text = "@" + shownName
            recipientClearButton.isHidden = false
        } else {
            recipientChipView.isHidden = true
        }
        refreshSelectedChips()
    }

    @objc private func didTapPickRecipient() {
        // iCity：编辑模式也可改选 @（旧“编辑锁定”已废）；不可 @ 自己由选人器自过滤。
        // presented 守卫 + 在途标记（E4-3）：连点不叠开两个选人器。
        if presentedViewController != nil || isRecipientPickerPresenting { return }
        isRecipientPickerPresenting = true
        let picker = BearyRecipientPickerViewController()
        // 键盘已弹起时打开选人器：编辑器键盘高传给选人器做初始抬升——此时切
        // first responder 不发 WillShow，不传则搜索框会被键盘盖住（见选人器
        // applyInitialKeyboardLiftIfNeeded）；键盘没起时传 0，走正常通知路径。
        picker.initialKeyboardHeight = currentKeyboardHeight
        picker.onPick = { [weak self] user in
            guard let self = self else { return }
            self.selectedRecipient = user
            self.editMentionCleared = false
            self.refreshRecipientRow()
            self.updatePublishState()
            // 选完人立即打开写给条：只刷新时 activeToolStrip 仍不是 .recipient，
            // 显隐门控会把整栈藏住、底部 @ 条选完人不出现；openToolStrip 先收框、
            // 置 activeToolStrip = .recipient 再刷新。
            self.openToolStrip(.recipient)
            // 网页选人即 saveDraftQuiet 立即落盘，不走防抖（500ms 内杀 App 会丢改动）。
            self.saveDraftNow()
        }
        // 系统 sheet 呈现（见 BearySystemSheet）：present 即置 presentedViewController，
        // 连点仍由上方守卫挡住，在途标记随即清掉。
        BearySystemSheet.present(picker, from: self)
        isRecipientPickerPresenting = false
    }

    @objc private func didTapClearRecipient() {
        // iCity：编辑模式可清除 @——已改选过则清改选，否则记 editMentionCleared（PUT 显式清）。
        if isEditMode, selectedRecipient == nil {
            editMentionCleared = true
        } else {
            selectedRecipient = nil
        }
        refreshRecipientRow()
        refreshToolStrip()
        saveDraftNow()
        updatePublishState()
    }

    // MARK: - 引用 lite 卡（网页 diaryCardLite：头像 40 + 名 + 正文 + 图片 +
    // 外层 ×（fixall-composer：卡已复用共享卡，× 在 wrap 层）；
    // 编辑模式引用可改可删，× 同样显示）

    private func buildQuoteSection() {
        quoteSection.axis = .vertical
        quoteSection.spacing = 0
        // 2-4+8-10：引用区复用共享 BearyQuoteCardView，自绘卡（圆角 14 单线框、
        // 正文 16.5、日期 14、图条高 118）已删；字号 13.5 / 图高 42 / 圆角 8 /
        // 左 3pt 线 / surface2 底随共享卡走。头像/名不加回（lite 卡去头像名口径不变）。
        // 移除钮作为外层叠加：放在 wrap 层、不进共享卡内部；编辑模式引用仍可删
        // （PUT 清 quote_id，见 didTapRemoveQuote），引用面板入口在编辑态仍锁定
        // （见工具栏守卫），不动。位置注意：共享卡日期在行内右上角，若 × 叠在卡内
        // 右上（原自绘卡 top 8 / right 8）会压住日期尾字，故卡右缩 36（钮宽 28 + 间隙 8），
        // × 落在卡右侧条带、仍顶右对齐，卡内日期/正文/图条零遮挡。
        // 编辑器内引用卡不导航：卡本身交互关闭（onTapped/onRetryTapped 均不接），
        // 移除钮是 wrap 的兄弟视图，故关卡交互不影响移除点按。
        quoteCard.isUserInteractionEnabled = false
        quoteCardRemoveButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 15), for: .normal)
        quoteCardRemoveButton.tintColor = BearyColors.gray
        quoteCardRemoveButton.addTarget(self, action: #selector(didTapRemoveQuote), for: .touchUpInside)
        quoteCardRemoveButton.bearyAddPressFeedback()
        for v in [quoteSection, quoteCardWrap, quoteCard, quoteCardRemoveButton, quoteDeletedRow, quoteDeletedLabel, quoteDeletedRemoveButton, quoteUnavailableRow, quoteUnavailableLabel, quoteUnavailableRemoveButton, quoteFetchFailedRow, quoteFetchFailedLabel, quoteFetchFailedRetryButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        // 已删态行（恢复用）：灰字 + “移除”钮，默认隐藏；见 refreshQuoteSection。
        quoteDeletedRow.axis = .horizontal
        quoteDeletedRow.spacing = 8
        quoteDeletedRow.alignment = .center
        quoteDeletedRow.isLayoutMarginsRelativeArrangement = true
        quoteDeletedRow.layoutMargins = UIEdgeInsets(top: 16, left: 2, bottom: 14, right: 2)
        quoteDeletedLabel.text = BearyRepeatedCopy.quotedEntryDeleted
        quoteDeletedLabel.font = UIFont.systemFont(ofSize: 13)
        quoteDeletedLabel.textColor = BearyColors.gray
        quoteDeletedRemoveButton.setTitle("移除", for: .normal)
        quoteDeletedRemoveButton.setTitleColor(BearyColors.ink, for: .normal)
        // 按钮普查：裸 13pt 改 scaledFont，跟随系统字号。
        quoteDeletedRemoveButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        quoteDeletedRemoveButton.titleLabel?.adjustsFontForContentSizeCategory = true
        quoteDeletedRemoveButton.addTarget(self, action: #selector(didTapRemoveQuote), for: .touchUpInside)
        quoteDeletedRemoveButton.bearyAddPressFeedback()
        quoteDeletedRow.addArrangedSubview(quoteDeletedLabel)
        let deletedSpacer = UIView()
        quoteDeletedRow.addArrangedSubview(deletedSpacer)
        quoteDeletedRow.addArrangedSubview(quoteDeletedRemoveButton)
        quoteDeletedRow.isHidden = true
        // 暂时看不到行（B6，已删行同款布局）：灰字 + “移除”钮，默认隐藏；见 refreshQuoteSection。
        quoteUnavailableRow.axis = .horizontal
        quoteUnavailableRow.spacing = 8
        quoteUnavailableRow.alignment = .center
        quoteUnavailableRow.isLayoutMarginsRelativeArrangement = true
        quoteUnavailableRow.layoutMargins = UIEdgeInsets(top: 16, left: 2, bottom: 14, right: 2)
        quoteUnavailableLabel.text = "引用的日记暂时看不到"
        quoteUnavailableLabel.font = UIFont.systemFont(ofSize: 13)
        quoteUnavailableLabel.textColor = BearyColors.gray
        quoteUnavailableRemoveButton.setTitle("移除", for: .normal)
        quoteUnavailableRemoveButton.setTitleColor(BearyColors.ink, for: .normal)
        quoteUnavailableRemoveButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        quoteUnavailableRemoveButton.titleLabel?.adjustsFontForContentSizeCategory = true
        quoteUnavailableRemoveButton.addTarget(self, action: #selector(didTapRemoveQuote), for: .touchUpInside)
        quoteUnavailableRemoveButton.bearyAddPressFeedback()
        quoteUnavailableRow.addArrangedSubview(quoteUnavailableLabel)
        let unavailableSpacer = UIView()
        quoteUnavailableRow.addArrangedSubview(unavailableSpacer)
        quoteUnavailableRow.addArrangedSubview(quoteUnavailableRemoveButton)
        quoteUnavailableRow.isHidden = true
        // 补拉失败行（已删行同款布局）：灰字 + “重试”钮，默认隐藏；见 refreshQuoteSection。
        quoteFetchFailedRow.axis = .horizontal
        quoteFetchFailedRow.spacing = 8
        quoteFetchFailedRow.alignment = .center
        quoteFetchFailedRow.isLayoutMarginsRelativeArrangement = true
        quoteFetchFailedRow.layoutMargins = UIEdgeInsets(top: 16, left: 2, bottom: 14, right: 2)
        quoteFetchFailedLabel.text = "引用的日记加载失败"
        quoteFetchFailedLabel.font = UIFont.systemFont(ofSize: 13)
        quoteFetchFailedLabel.textColor = BearyColors.gray
        quoteFetchFailedRetryButton.setTitle("重试", for: .normal)
        quoteFetchFailedRetryButton.setTitleColor(BearyColors.ink, for: .normal)
        quoteFetchFailedRetryButton.titleLabel?.font = UIFont.systemFont(ofSize: 13)
        quoteFetchFailedRetryButton.addTarget(self, action: #selector(didTapRetryEditQuoteFetch), for: .touchUpInside)
        quoteFetchFailedRetryButton.bearyAddPressFeedback()
        quoteFetchFailedRow.addArrangedSubview(quoteFetchFailedLabel)
        let fetchFailedSpacer = UIView()
        quoteFetchFailedRow.addArrangedSubview(fetchFailedSpacer)
        quoteFetchFailedRow.addArrangedSubview(quoteFetchFailedRetryButton)
        quoteFetchFailedRow.isHidden = true
        // 引用区放图片块后面（2026-11-27 Li 定：图片是自己的内容在前，引用是外部的在后，
        // 与发布后卡片顺序一致——卡片栈：标题、正文、图片、九宫格、引用卡、定位、标签）。
        // 改以图片块定位插入点，不依赖固定下标；图片块不在栈内时兜底追加。
        if let imageIndex = contentStack.arrangedSubviews.firstIndex(of: imageScrollView) {
            contentStack.insertArrangedSubview(quoteSection, at: imageIndex + 1)
        } else {
            contentStack.addArrangedSubview(quoteSection)
        }
        quoteSection.addArrangedSubview(quoteCardWrap)
        quoteSection.addArrangedSubview(quoteDeletedRow)
        quoteSection.addArrangedSubview(quoteUnavailableRow)
        quoteSection.addArrangedSubview(quoteFetchFailedRow)
        quoteCardWrap.addSubview(quoteCard)
        quoteCardWrap.addSubview(quoteCardRemoveButton)
        NSLayoutConstraint.activate([
            quoteCard.topAnchor.constraint(equalTo: quoteCardWrap.topAnchor),
            quoteCard.leadingAnchor.constraint(equalTo: quoteCardWrap.leadingAnchor),
            // 卡右缩 36 给外层移除钮留条带（见上注：卡内叠 × 会压日期），钮仍顶右。
            quoteCard.trailingAnchor.constraint(equalTo: quoteCardWrap.trailingAnchor, constant: -36),
            quoteCard.bottomAnchor.constraint(equalTo: quoteCardWrap.bottomAnchor),
            quoteCardRemoveButton.topAnchor.constraint(equalTo: quoteCardWrap.topAnchor, constant: 8),
            quoteCardRemoveButton.trailingAnchor.constraint(equalTo: quoteCardWrap.trailingAnchor, constant: -8),
            quoteCardRemoveButton.widthAnchor.constraint(equalToConstant: 28),
            quoteCardRemoveButton.heightAnchor.constraint(equalToConstant: 28),
        ])
        refreshQuoteSection()
        // 卡片在标题与正文之间：卡后留 12pt（与正文后间距同节奏），不贴正文。
        contentStack.setCustomSpacing(12, after: quoteSection)
    }

    /// 引用区状态：stack 内的隐藏项高塌掉，但区后自定义间距不塌（见函数内 defer），
    /// 空区时须把间距归 0，否则正文被多顶下 12pt（2026-11-22 纵向位置修）。
    /// 新建未选 → 挑按钮；新建已选 → 共享卡 + 右上 15px ×（网页 quoteChipX 口径，点即清除引用）；
    /// 编辑 → 锁定的共享卡（面板入口锁定，× 仍可删）或都不显示。
    /// 共享卡口径变化（相对原自绘卡）：正文 13.5 且最多 3 行（原不限行 16.5）、
    /// 图条 42（原 118）、日期走共享卡 feedTimeString（原 BearyText.timeString）。
    private func refreshQuoteSection() {
        // 2026-11-22 纵向位置修（问题 A）：引用区插在图片块后面（见 buildQuoteSection），
        // 无引用时四行全藏、区高塌为 0，但 setCustomSpacing(12, after: quoteSection) 的 12pt
        // 仍照算——UIStackView 里塌掉的 arranged 子项两侧间距照算，下面的内容被多顶下 12pt
        // （旧位置 134 实测：标题分隔线→正文首行 36pt，设计值约 24pt）。
        // 故区空时间距归 0、有内容时才留 12；defer 使四条返回路径都走同一口径。
        defer {
            let sectionVisible = !quoteCardWrap.isHidden || !quoteDeletedRow.isHidden || !quoteUnavailableRow.isHidden || !quoteFetchFailedRow.isHidden
            contentStack.setCustomSpacing(sectionVisible ? 12 : 0, after: quoteSection)
            // 引用卡/状态行显隐改内容栈高（选引用、清引用、删引用、验权回包都走这里）：
            // 正文高按旧 othersHeight 滞留，底部留空；defer 使四条返回路径都重算。
            updateTextViewHeight()
        }
        let quote = isEditMode ? lockedQuote : selectedQuote
        // C6：编辑模式引用可改可删（有引用露共享卡 + ×，无引用则本区塌掉）；
        // 引用改走工具栏引用钮；@ 改走工具栏 @ 钮。
        guard let shown = quote else {
            quoteCardWrap.isHidden = true
            quoteDeletedRow.isHidden = true
            quoteUnavailableRow.isHidden = true
            // 补拉失败态（lockedQuote 尚未回填）才露失败行；在途时暂隐防重复点按，
            // 非失败态（新建未选 / 编辑已删引用已清）本行塌掉不留空位。
            quoteFetchFailedRow.isHidden = !(editQuoteFetchFailed && !editQuoteFetchInFlight)
            updatePreferredContentSize()
            return
        }
        if shown.isDeleted {
            // 已删态：不画共享卡（无作者/正文/图片可信），只留灰字行 + “移除”钮；
            // 已删引用仍占槽位（清除后才可经工具栏引用钮再选）。
            quoteCardWrap.isHidden = true
            quoteDeletedRow.isHidden = false
            quoteFetchFailedRow.isHidden = true
            quoteUnavailableRow.isHidden = true
            updatePreferredContentSize()
            return
        }
        if shown.isUnavailable || shown.isPendingVerification {
            // B6 暂时看不到 / 审计 26-2 未验权占位：不画共享卡（旧预览正文/缩略图
            // 不渲染），只留灰字行 + “移除”钮；isUnavailable 是旧预览已清，
            // isPendingVerification 是快照未验权（旧正文/缩略图在内存里、验权
            // 通过前不显示，验权失败也不误判丢失）；两种态引用 ID 都仍占槽位
            // （清除后才可经工具栏引用钮再选；下次恢复重新校验，可恢复）。
            quoteCardWrap.isHidden = true
            quoteDeletedRow.isHidden = true
            quoteFetchFailedRow.isHidden = true
            quoteUnavailableRow.isHidden = false
            updatePreferredContentSize()
            return
        }
        quoteDeletedRow.isHidden = true
        quoteUnavailableRow.isHidden = true
        quoteFetchFailedRow.isHidden = true
        quoteCardWrap.isHidden = false
        // 审计 26-2：allowThumbs 不再恒 true——与列表/详情同门（D8c）：
        // 只当来源有效公开或本人时出图；已过限时（isPublic 已按过期重算为
        // false）的引用不再出旧缩略图。未验权快照到不了这里（占位分支先返回）。
        quoteCard.configure(authorName: shown.authorName ?? "", authorAvatar: shown.authorAvatar, content: shown.content, images: shown.images, dims: shown.imgDims, createdAt: shown.createdAt, allowThumbs: shown.isPublic == true || shown.isMine == true, authorHandle: shown.authorHandle, sourceTappable: false, quoteId: shown.entryId)
        updatePreferredContentSize()
    }

    /// C1：引用唯一入口为工具栏引用钮（见 didTapQuoteTool）；正文中部挑钮已删。

    /// lite 卡右上 × / 已删行“移除”：清除已选引用（网页 quoteChipX 口径；C6：编辑模式
    /// 同样可删，PUT 时 lockedQuote 为空即清旧引用；新建模式清除后立即落盘）。
    @objc private func didTapRemoveQuote() {
        if isEditMode {
            lockedQuote = nil
            clearPendingCheckpointQuoteRetry()
        } else {
            selectedQuote = nil
            saveDraftNow()
        }
        refreshQuoteSection()
        updatePublishState()
    }

    /// 引用规则简化存量提示：编辑已公开篇且其引用仍私密时，作者打开编辑器即提示
    /// 三选一（自己来源三项、他人来源两项）。一并公开即时发原日记 visibility=1
    /// 并刷新编辑器内引用态；删除引用只清编辑器态、保存后才落库（与 × 口径一致）；
    /// 保持私密不改任何状态（本实例不再重弹，下次打开编辑器仍会再提示）。
    private func maybePresentStoredQuotePrompt() {
        guard isEditMode, storedQuotePromptShown == false, let host = editingEntry, BearyEphemeral.isEffectivelyPublic(host), let locked = lockedQuote, locked.isDeleted == false, locked.isPublic != true else { return }
        if composerDidAppear == false {
            storedQuotePromptPending = true
            return
        }
        storedQuotePromptShown = true
        storedQuotePromptPending = false
        let mine = BearyQuoteGate.sourceIsMine(isMine: locked.isMine, authorId: locked.authorId)
        BearyQuoteGate.promptStoredPrivateQuote(from: self, sourceIsMine: mine, sourceIsFriendsOnly: BearyVisibility.isFriendsOnlyValue(locked.visibility), onPublishTogether: { [weak self] in
            guard let self = self, let current = self.lockedQuote else { return }
            BearyAPI.shared.setVisibility(id: current.entryId, published: 1) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success:
                        if let current = self.lockedQuote {
                            self.lockedQuote = SelectedQuote(entryId: current.entryId, content: current.content, createdAt: current.createdAt, authorName: current.authorName, authorAvatar: current.authorAvatar, authorId: current.authorId, isMine: current.isMine, authorHandle: current.authorHandle, images: current.images, isPublic: true, publishAt: current.publishAt, imgDims: current.imgDims, isDeleted: false, visibility: "public", ephemeralUntil: nil)
                        }
                        self.refreshQuoteSection()
                    case .failure:
                        self.showToast(message: BearyRepeatedCopy.originalPublishFailedRetry)
                    }
                }
            }
        }, onDeleteQuote: { [weak self] in
            guard let self = self else { return }
            self.lockedQuote = nil
            self.clearPendingCheckpointQuoteRetry()
            self.refreshQuoteSection()
            self.updatePublishState()
        }, onKeepPrivate: {})
    }

    // MARK: - 引用面板 qp-mode（网页 qpEnterMode/qpExitMode 同款整编形态：
    // 打开时只留面板、发布钮隐藏、取消变“返回”只退面板、进出保存/恢复滚动位置）

    private func buildQuotePanel() {
        quotePanel.translatesAutoresizingMaskIntoConstraints = false
        // 自定义 tab 条（网页 qp-seg-in）：容器 padding 3、surface2 底、圆角 999；
        // 钮 13.5/600、padding 6/16；选中墨字 + surface 底（网页滑块指示的静态等价），未选灰字无底。
        // R7(a)：tab 条此前无显式高度、高度全靠钮固有高撑开，任一固有高异常即帧
        // 塌陷成 0 高不可见；现给容器显式高度 36（padding 3×2 + 钮高 30，钮上下
        // 内边距 6×2 + 13.5 字高，栈 fill 拉满不裁字）。surface2 为不透明实色
        // （alpha 1），不是透明/玻璃，选中态文字仍为深色 ink，排除渲染不可见。
        // 预览口径：三段等宽 pill（全部 / 赞过 / 收藏），选中墨底白字、未选 surface2 底灰字；
        // 栈直接挂根视图置顶（顶栏底 +10、左右 16、高 36），面板打开时才显示。
        quoteTabStack.translatesAutoresizingMaskIntoConstraints = false
        quoteTabStack.axis = .horizontal
        quoteTabStack.spacing = 8
        quoteTabStack.alignment = .fill
        quoteTabStack.distribution = .fillEqually
        let tabTitles = ["全部", "赞过", "收藏"]
        for title in tabTitles {
            // 2026-11-14 引用页蓝底修：此前的 .system 钮在 isSelected = true 时，
            // 系统会用继承来的 tintColor（#0A84FF）在标题后画一块 tint 胶囊底
            //（截图里“全部”文字外的蓝底；App 代码从未给 tab 钮设过蓝色），
            // 与 refreshQuoteTabs 的墨底选中态叠在一起。改 .custom 后系统不再画
            // 任何选中 chrome，选中态只剩 refreshQuoteTabs 显式设的底色与字色；
            // tintColor 同置 clear 兜底，不让任何 tint 渲染路径再漏进来。
            let tabButton = UIButton(type: .custom)
            tabButton.tintColor = .clear
            tabButton.translatesAutoresizingMaskIntoConstraints = false
            tabButton.setTitle(title, for: .normal)
            // 按钮普查：36 高 tab 条，标题走 cappedFont（上限 20，工厂紧凑款同款口径）。
            tabButton.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 15, weight: .semibold))
            tabButton.titleLabel?.adjustsFontForContentSizeCategory = true
            tabButton.layer.cornerRadius = BearyCorners.single
            tabButton.layer.masksToBounds = true
            tabButton.addTarget(self, action: #selector(didTapQuoteTab(_:)), for: .touchUpInside)
            tabButton.bearyAddPressFeedback()
            quoteTabButtons.append(tabButton)
            quoteTabStack.addArrangedSubview(tabButton)
        }
        refreshQuoteTabs()
        quoteTabStack.isHidden = true
        view.addSubview(quoteTabStack)
        // 通顶底 sheet：tab 条在编辑器内的原约束存下来——打开时停用、装进 sheet
        // tabHost，关闭时恢复（见 install/uninstallQuotePanel）。
        quoteTabStackHomeConstraints = [
            quoteTabStack.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 10),
            quoteTabStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 16),
            quoteTabStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -16),
            quoteTabStack.heightAnchor.constraint(equalToConstant: 36),
        ]
        NSLayoutConstraint.activate(quoteTabStackHomeConstraints)
        refreshQuoteTabs()
        quotePanelSpinner.translatesAutoresizingMaskIntoConstraints = false
        quotePanelLoadingLabel.translatesAutoresizingMaskIntoConstraints = false
        quotePanelLoadingLabel.font = UIFont.systemFont(ofSize: 13)
        quotePanelLoadingLabel.textColor = BearyColors.gray
        quotePanelLoadingLabel.textAlignment = .center
        quotePanelLoadingLabel.numberOfLines = 0
        quotePanelLoadingLabel.text = "正在加载可引用的日记…"
        quotePanelLoadingLabel.isHidden = true
        quotePanelEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        // 第一轮 11：裸 15pt 改 scaledFont，跟随系统字号（重试钮同口径）。
        quotePanelEmptyLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
        quotePanelEmptyLabel.adjustsFontForContentSizeCategory = true
        quotePanelEmptyLabel.textColor = BearyColors.gray
        quotePanelEmptyLabel.textAlignment = .center
        quotePanelEmptyLabel.numberOfLines = 0
        quotePanelEmptyLabel.text = "还没有可引用的日记"
        quotePanelEmptyLabel.isHidden = true
        quotePanelRetryButton.translatesAutoresizingMaskIntoConstraints = false
        quotePanelRetryButton.setTitle(NSLocalizedString("common.load_failed", comment: ""), for: .normal)
        quotePanelRetryButton.setTitleColor(BearyColors.ink, for: .normal)
        // 按钮普查：裸 15pt 改 scaledFont，跟随系统字号。
        quotePanelRetryButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
        quotePanelRetryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        quotePanelRetryButton.isHidden = true
        quotePanelRetryButton.addTarget(self, action: #selector(didTapQuotePanelRetry), for: .touchUpInside)
        quotePanelRetryButton.bearyAddPressFeedback()
        // 审计 R9 A：三态（加载／空／失败）收进互斥状态容器——容器纵向参与
        // 布局，有数据时行栈撑高、三态时状态容器撑高，不再各自绝对定位；
        // 转圈只在加载态出现（stopSpinning 只置 alpha 不藏视图，包一层按
        // 加载文案显隐收起，停转后不占 20pt 高）。
        quotePanelStateStack.translatesAutoresizingMaskIntoConstraints = false
        quotePanelStateStack.axis = .vertical
        quotePanelStateStack.alignment = .fill
        quotePanelStateStack.spacing = 8
        quotePanelStateStack.isHidden = true
        quotePanelSpinnerWrap.translatesAutoresizingMaskIntoConstraints = false
        quotePanelRows.translatesAutoresizingMaskIntoConstraints = false
        quotePanelRows.axis = .vertical
        quotePanelRows.spacing = 0
        // 列表栈与面板同一面背板：面板已搬进系统底 sheet（通顶底 sheet），
        // sheet 按 2026-11-25 Li 定走无色液态玻璃（BearySystemSheet 铺的
        // systemUltraThinMaterial）；列表栈与面板一律透明，整弹只露同一层玻璃，
        // 不再各铺 surface1、与 sheet 顶区拼色。行底同理见 renderQuotePanelRows。
        quotePanelRows.backgroundColor = .clear
        contentStack.addArrangedSubview(quotePanel)
        // 通顶底 sheet：记下面板在内容栈里的原位置，关闭时插回此处。
        quotePanelStackIndex = contentStack.arrangedSubviews.firstIndex(of: quotePanel) ?? 0
        quotePanel.addSubview(quotePanelRows)
        quotePanel.addSubview(quotePanelStateStack)
        quotePanelStateStack.addArrangedSubview(quotePanelSpinnerWrap)
        quotePanelSpinnerWrap.addSubview(quotePanelSpinner)
        quotePanelStateStack.addArrangedSubview(quotePanelLoadingLabel)
        quotePanelStateStack.addArrangedSubview(quotePanelEmptyLabel)
        quotePanelStateStack.addArrangedSubview(quotePanelRetryButton)
        quotePanelRowsBottomConstraint = quotePanelRows.bottomAnchor.constraint(equalTo: quotePanel.bottomAnchor)
        quotePanelStateTopToPanelConstraint = quotePanelStateStack.topAnchor.constraint(equalTo: quotePanel.topAnchor, constant: 16)
        quotePanelStateTopToRowsConstraint = quotePanelStateStack.topAnchor.constraint(equalTo: quotePanelRows.bottomAnchor, constant: 12)
        quotePanelStateBottomConstraint = quotePanelStateStack.bottomAnchor.constraint(equalTo: quotePanel.bottomAnchor, constant: -16)
        NSLayoutConstraint.activate([
            // 2026-10-29 第 26 项：列表顶贴导航栏、无顶隙——tab 条顶距面板顶 0
            //（原 10）、行顶距 tab 条底 0（原 4）；左右 16 仍由 contentStack 边距提供，
            // 容器在面板内居中（网页 qp-seg justify-content:center）。
            quotePanelSpinner.centerXAnchor.constraint(equalTo: quotePanelSpinnerWrap.centerXAnchor),
            quotePanelSpinner.centerYAnchor.constraint(equalTo: quotePanelSpinnerWrap.centerYAnchor),
            quotePanelSpinner.widthAnchor.constraint(equalToConstant: 20),
            quotePanelSpinner.heightAnchor.constraint(equalToConstant: 20),
            quotePanelSpinnerWrap.heightAnchor.constraint(equalToConstant: 20),
            // 审计 R9 A：重试钮实高 44pt——命中区完整落在按钮自身 bounds
            // 内，不靠 point(inside:) 外扩越过面板底。
            quotePanelRetryButton.heightAnchor.constraint(equalToConstant: 44),
            quotePanelRows.topAnchor.constraint(equalTo: quotePanel.topAnchor, constant: 0),
            quotePanelRows.leadingAnchor.constraint(equalTo: quotePanel.leadingAnchor),
            quotePanelRows.trailingAnchor.constraint(equalTo: quotePanel.trailingAnchor),
            quotePanelStateStack.leadingAnchor.constraint(equalTo: quotePanel.leadingAnchor),
            quotePanelStateStack.trailingAnchor.constraint(equalTo: quotePanel.trailingAnchor),
        ])
        quotePanelRowsBottomConstraint?.isActive = true
        quotePanelStateTopToPanelConstraint?.isActive = true
        // 审计 R9 A：面板不再让三态提示画在 0 高容器外——内容全部收进
        // 有高度的容器内，溢出直接裁掉。
        quotePanel.clipsToBounds = true
        // 引用面板背板透明（2026-11-25 Li 定：底部弹窗走无色液态玻璃）：
        // 面板已搬进系统底 sheet，底色由 BearySystemSheet 的无色玻璃背板提供；
        // 2026-11-17 定的 surface1 是面板还在页内时的口径，搬进 sheet 后作废，
        // 再铺实色会把玻璃盖住、与 sheet 顶区拼色。tab 条仍为独立控制行、未动。
        quotePanel.backgroundColor = .clear
        quotePanel.isHidden = true
        // 面板关着（isHidden）时 16pt 间距照算，底部多一段空；藏起来归 0（同 refreshQuoteSection 口径）。
        contentStack.setCustomSpacing(quotePanel.isHidden ? 0 : 16, after: quotePanel)
    }

    /// 审计 R9 A：状态容器与行栈互斥撑高——任一状态可见时状态容器参与
    /// 纵向布局（底锚面板底）；有缓存行又有失败态时状态区落到行下方，
    /// 不覆盖行；无状态时只留行栈撑高。凡改动三态显隐处都要调一次。
    private func refreshQuotePanelStateLayout() {
        let loadingVisible = !quotePanelLoadingLabel.isHidden
        quotePanelSpinnerWrap.isHidden = !loadingVisible
        let stateVisible = loadingVisible || !quotePanelEmptyLabel.isHidden || !quotePanelRetryButton.isHidden
        quotePanelStateStack.isHidden = !stateVisible
        quotePanelStateBottomConstraint?.isActive = stateVisible
        let hasRows = !quotePanelRows.arrangedSubviews.isEmpty
        quotePanelStateTopToPanelConstraint?.isActive = stateVisible && !hasRows
        quotePanelStateTopToRowsConstraint?.isActive = stateVisible && hasRows
        quotePanelRowsBottomConstraint?.isActive = !(stateVisible && hasRows)
    }

    /// 自定义 tab 选中态：选中墨字 + surface 底，未选灰字无底（与旧系统分段控件的
    /// 选中序号语义一一对应，tab 值仍走 quotePanelTab）。
    /// R7(a) 复核：选中态文字为深色 ink（非灰/非透明），在 surface2 实色条上可读。
    /// D-G17：网页选中滑块带阴影（0 1px 6px 黑 12% + 0 0 0 1px 黑 4%）；
    /// App 选中钮补同值阴影（单层 shadow 画不出双层，故 1px 环用同色描边近似，
    /// 描边在内侧 1px）；选中态须关 masksToBounds 否则阴影被裁，未选恢复。
    private func refreshQuoteTabs() {
        for tabIndex in 0..<quoteTabButtons.count {
            let tabButton = quoteTabButtons[tabIndex]
            let isSelected = (tabIndex == 0 && quotePanelTab == "timeline") || (tabIndex == 1 && quotePanelTab == "liked") || (tabIndex == 2 && quotePanelTab == "saved")
            // 预览口径：选中墨底 + 背景色字（深浅模式下自动反色），未选 surface2 底灰字，无阴影无描边。
            tabButton.backgroundColor = isSelected ? BearyColors.ink : BearyColors.surface2
            tabButton.setTitleColor(isSelected ? BearyColors.bg : BearyColors.gray, for: .normal)
            // 审计 R9 ⑥：视觉选中态同步读屏选中态（isSelected + .selected 特征）。
            tabButton.isSelected = isSelected
            if isSelected {
                tabButton.accessibilityTraits.insert(.selected)
            } else {
                tabButton.accessibilityTraits.remove(.selected)
            }
            tabButton.layer.masksToBounds = true
            tabButton.layer.shadowOpacity = 0
            tabButton.layer.borderWidth = 0
        }
    }

    /// 选择引用现为通顶底部弹窗（2026-11-17 Li 定：内嵌面板改底 sheet）：
    /// 内容（tab 条＋行列表＋加载/空态/重试）仍是编辑器自有的 quoteTabStack +
    /// quotePanel 两棵视图，打开时装进 BearyQuoteSheetViewController 呈现，
    /// 关闭时搬回原位；行渲染／加载／选行逻辑全不动。编辑器 chrome 不再因
    /// 面板开关而隐藏／恢复（旧 qp-mode 整编态已删）；标题不再改“选择引用”
    ///（sheet 自带标题）。#1756 的内嵌面板开关动画随呈现方式走 sheet 转场，
    /// 合入变基时再对。编辑模式同样可用（C6），不再早退。
    private func setQuotePanelOpen(_ open: Bool) {
        if open == quotePanelOpen {
            return
        }
        if quoteSheetTransitioning {
            return
        }
        if open {
            guard presentedViewController == nil else { return }
            // 审计 P2-24：面板新开时入场键集清零（本轮打开内换 tab 不重播，关闭重开再播）。
            quotePanelAnimatedRowKeys.removeAll()
            view.endEditing(true)
            // 天气 callout 与定位 popover 在 #1985 已删（天气自动显示、
            // 定位走底 sheet，受 presentedViewController == nil 守卫），无可收。
            let sheet = BearyQuoteSheetViewController()
            sheet.onRequestClose = { [weak self] in self?.setQuotePanelOpen(false) }
            sheet.loadViewIfNeeded()
            installQuotePanel(into: sheet)
            quoteSheet = sheet
            quotePanelOpen = true
            quoteSheetTransitioning = true
            // 系统 sheet 呈现（见 BearySystemSheet）：present 即置 presentedViewController，
            // 重入仍由上方守卫挡住，在途标记随即清掉。
            BearySystemSheet.present(sheet, from: self)
            quoteSheetTransitioning = false
            refreshQuoteTabs()
            loadQuotePanelTab()
        } else {
            quotePanelOpen = false
            // 录屏批 (b/e) 同款：关闭即停转圈、藏加载文案（在途请求的回包另有面板守卫，
            // 不会把转圈顶回已关闭的面板）。
            quotePanelSpinner.stopSpinning()
            quotePanelLoadingLabel.isHidden = true
            refreshQuotePanelStateLayout()
            // 面板关闭：行天气播放器停播摘掉（isHidden 不离窗，播放器自身不停）。
            clearQuoteWeatherEmotes()
            guard let sheet = quoteSheet else {
                quoteSheetTransitioning = false
                return
            }
            quoteSheetTransitioning = true
            if sheet.presentingViewController == nil {
                // 系统手势／点外已关掉 sheet（didDismiss 已回编辑器）：无须再 dismiss，直接卸载。
                uninstallQuotePanelFromSheet()
                quoteSheet = nil
                quoteSheetTransitioning = false
                return
            }
            sheet.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                self?.uninstallQuotePanelFromSheet()
                self?.quoteSheet = nil
                self?.quoteSheetTransitioning = false
            }
        }
    }

    /// 打开：把 quoteTabStack 装进 sheet 的 tabHost、quotePanel 装进 sheet 的
    /// 面板滚动区；两棵视图内部约束不动（tab 条原约束停用、面板在内容栈里的
    /// 位置记下，关闭时原样搬回）。
    private func installQuotePanel(into sheet: BearyQuoteSheetViewController) {
        NSLayoutConstraint.deactivate(quoteTabStackHomeConstraints)
        quoteTabStack.removeFromSuperview()
        quoteTabStack.isHidden = false
        sheet.tabHost.addSubview(quoteTabStack)
        quoteTabStack.translatesAutoresizingMaskIntoConstraints = false
        quoteTabStackSheetConstraints = [
            quoteTabStack.topAnchor.constraint(equalTo: sheet.tabHost.topAnchor),
            quoteTabStack.leadingAnchor.constraint(equalTo: sheet.tabHost.leadingAnchor),
            quoteTabStack.trailingAnchor.constraint(equalTo: sheet.tabHost.trailingAnchor),
            quoteTabStack.bottomAnchor.constraint(equalTo: sheet.tabHost.bottomAnchor),
        ]
        NSLayoutConstraint.activate(quoteTabStackSheetConstraints)
        // 面板：从内容栈摘下，挂进 sheet 滚动区（宽跟滚动区走，高由行／状态内在高定）。
        quotePanelStackIndex = contentStack.arrangedSubviews.firstIndex(of: quotePanel) ?? quotePanelStackIndex
        contentStack.removeArrangedSubview(quotePanel)
        quotePanel.removeFromSuperview()
        quotePanel.isHidden = false
        sheet.panelScrollView.addSubview(quotePanel)
        quotePanel.translatesAutoresizingMaskIntoConstraints = false
        quotePanelSheetConstraints = [
            quotePanel.topAnchor.constraint(equalTo: sheet.panelScrollView.contentLayoutGuide.topAnchor),
            quotePanel.leadingAnchor.constraint(equalTo: sheet.panelScrollView.contentLayoutGuide.leadingAnchor),
            quotePanel.trailingAnchor.constraint(equalTo: sheet.panelScrollView.contentLayoutGuide.trailingAnchor),
            quotePanel.bottomAnchor.constraint(equalTo: sheet.panelScrollView.contentLayoutGuide.bottomAnchor),
            quotePanel.widthAnchor.constraint(equalTo: sheet.panelScrollView.frameLayoutGuide.widthAnchor),
        ]
        NSLayoutConstraint.activate(quotePanelSheetConstraints)
    }

    /// 关闭完成：把两棵视图搬回编辑器原位（tab 条回原约束、面板插回内容栈原位置、
    /// 栈间距补回、双双隐藏），sheet 实例随后丢弃。
    private func uninstallQuotePanelFromSheet() {
        NSLayoutConstraint.deactivate(quoteTabStackSheetConstraints)
        quoteTabStackSheetConstraints = []
        quoteTabStack.removeFromSuperview()
        quoteTabStack.isHidden = true
        view.addSubview(quoteTabStack)
        NSLayoutConstraint.activate(quoteTabStackHomeConstraints)
        NSLayoutConstraint.deactivate(quotePanelSheetConstraints)
        quotePanelSheetConstraints = []
        quotePanel.removeFromSuperview()
        quotePanel.isHidden = true
        contentStack.insertArrangedSubview(quotePanel, at: min(quotePanelStackIndex, contentStack.arrangedSubviews.count))
        // 面板已关回栈里仍是隐藏态，16pt 间距照算即底部多一段空；藏起来归 0（同 buildQuotePanel）。
        contentStack.setCustomSpacing(quotePanel.isHidden ? 0 : 16, after: quotePanel)
    }

    /// C1：scrollView 底锚两档切换——选择条展开时锚选择条顶（条不盖住正文尾部）；
    /// 其余时锚工具栏顶。引用面板现为通顶底 sheet（不在滚动区里），不再占一档；
    /// 改锚只发生在选择条刷新（refreshToolStrip）。
    /// 2026-10-31：限时行已删，原“锚限时行顶”档并入工具栏档（心情/天气旧条带
    /// 已删、入口只走弹出框，不再为其预留行高；新建态滚动区因此下探 48pt）。
    private func updateScrollBottomAnchoring() {
        let otherStripOpen = activeToolStrip != nil
        scrollBottomToPublishRowConstraint?.isActive = !otherStripOpen
        scrollBottomToStripConstraint?.isActive = otherStripOpen
        scrollBottomToViewConstraint?.isActive = false
    }

    /// 12b：编辑器可见性菜单（系统 UIMenu，不自绘新组件；时间线筛子走系统
    /// actionSheet，本处用 UIMenu 因其原生支持当前档打勾，且锚在钮上、iPad 无需另配 popover）。
    /// 四档直选，取代 #596 的点按四态循环；四档文案与图标沿用现行（私密/仅好友/公开/限时，
    /// 锁/双人锁/地球/限时官方图标，不新造样式、不改文案）。
    /// 当前档仍列出，点按即无操作返回（与时间线筛子“当前档点按无操作”口径一致）。
    private func makeVisibilityMenu() -> UIMenu {
        let current = currentVisibilityChoice()
        let items: [(title: String, icon: String, choice: VisibilityChoice)] = [
            ("私密", "icon_lock", .privateTier),
            ("仅好友", "icon_friends_lock", .friendsTier),
            ("公开", "icon_globe", .publicTier),
            ("限时", "icon_limited", .ephemeralTier),
        ]
        let actions = items.map { item in
            UIAction(title: item.title, image: BearyIconImages.image(named: item.icon, pointSize: 24), state: item.choice == current ? .on : .off) { [weak self] _ in
                self?.applyVisibilityChoice(item.choice)
            }
        }
        return UIMenu(title: "可见性", children: actions)
    }


    /// 三旗标折叠成的当前档：限时优先（限时恒公开），其次仅好友，其次公开，其余私密。
    private func currentVisibilityChoice() -> VisibilityChoice {
        if isEphemeral {
            return .ephemeralTier
        } else if selectedVisibilityFriends {
            return .friendsTier
        } else if selectedVisibilityPublished {
            return .publicTier
        } else {
            return .privateTier
        }
    }

    // case 名避开 private/public 关键字（不用反引号转义，省一处解析风险）。
    private enum VisibilityChoice {
        case privateTier, friendsTier, publicTier, ephemeralTier
    }

    /// 菜单选档：只写三旗标，其余逻辑一律不动——发布门禁（didTapPublish 只认
    /// published 档，故仅好友不触发“一并公开”询问）、草稿恢复、快照生成均读旗标；
    /// 限时档 = 公开 + 限时标记（限时开强制公开：published=true、friends=false，
    /// 与仅好友互斥），切他档即清限时标记，不残留到下一篇普通篇。
    /// （“限时开锁定”沿现行语义：限时恒公开、而非钮禁用——现行冻结只看发布在途态，
    /// 限时态本身按钮仍可点开菜单重选，见 refreshPublishingInputFreeze；本支不新增禁用。）
    private func applyVisibilityChoice(_ choice: VisibilityChoice) {
        guard choice != currentVisibilityChoice() else { return }
        switch choice {
        case .privateTier:
            selectedVisibilityPublished = false
            selectedVisibilityFriends = false
            isEphemeral = false
        case .friendsTier:
            selectedVisibilityPublished = false
            selectedVisibilityFriends = true
            isEphemeral = false
        case .publicTier:
            selectedVisibilityPublished = true
            selectedVisibilityFriends = false
            isEphemeral = false
        case .ephemeralTier:
            selectedVisibilityPublished = true
            selectedVisibilityFriends = false
            isEphemeral = true
        }
        refreshVisibilityButton()
        scheduleDraftSave()
        if isEphemeral {
            // 行已删，24 小时规则在编辑器内只剩此处一次提示（恢复草稿进限时态不重复提示）。
            showToast(message: "限时：公开 24 小时后自动转私密")
        }
    }

    /// 顶栏标题随可见性走：新建＋限时态时变两行——主标题「限时日记」上移、
    /// 下方小字副标题「24 小时后自动私密」；切回其他档或编辑模式时恢复单行
    /// 「新日记」／「编辑日记」。顶栏高 44，两行塞进现有高度。
    /// 调用点：refreshVisibilityButton 末尾（一切改旗标的路径都经它：
    /// 菜单选档、草稿恢复、清空重开）。
    private func refreshTopTitle() {
        titleLabel.text = !isEditMode && isEphemeral ? "限时日记" : (isEditMode ? "编辑日记" : "新日记")
        syncLimitedSubtitle()
    }

    /// 副标题显隐与主标题上移量只跟当前可见性走（与标题文本的还原路径无关）：
    /// 限时态显副标题、主标题上移 9pt；其余态藏副标题、主标题回中。
    /// 引用面板关闭时标题文本按打开前存的那句还原，本函数另行同步副标题。
    private func syncLimitedSubtitle() {
        let limited = !isEditMode && isEphemeral
        limitedSubtitleLabel.isHidden = !limited
        titleLabelCenterYConstraint?.constant = limited ? -9 : 0
    }

    /// 顶栏可见性钮图标：锁＝私密、双人锁＝仅好友（官方 icon_friends_lock）、地球＝公开、
    /// 限时＝官方 icon_limited
    /// （熊头 + 外围虚线环，#162 落位的 imageset，#272 删限时行时误删、
    /// 本支从 2bb7df9^ 原样恢复，不自绘、不改图形；纠正：不要 icon_clock）；
    /// 可用态只由发布冻结（refreshPublishingInputFreeze）管，本函数不动 isEnabled。
    /// 菜单随钮状态重建：草稿恢复/清空/门禁回写等一切调本函数的路径都会同步菜单打勾。
    private func refreshVisibilityButton() {
        if isEphemeral {
            visibilityButton.setImage(BearyIconImages.image(named: "icon_limited", pointSize: 24), for: .normal)
            visibilityButton.accessibilityValue = "限时"
        } else if selectedVisibilityFriends {
            visibilityButton.setImage(BearyIconImages.image(named: "icon_friends_lock", pointSize: 24), for: .normal)
            visibilityButton.accessibilityValue = "仅好友"
        } else {
            let published = selectedVisibilityPublished
            visibilityButton.setImage(BearyIconImages.image(named: published ? "icon_globe" : "icon_lock", pointSize: 24), for: .normal)
            visibilityButton.accessibilityValue = published ? "公开" : "私密"
        }
        visibilityButton.menu = makeVisibilityMenu()
        // 任务2：选档变化时准备发布行 chip 选中态同步变。
        refreshPublishVisibilityRow()
        refreshTopTitle()
    }

    @objc private func didTapQuoteTab(_ sender: UIButton) {
        var tappedIndex = 0
        for tabIndex in 0..<quoteTabButtons.count {
            if quoteTabButtons[tabIndex] == sender {
                tappedIndex = tabIndex
            }
        }
        switch tappedIndex {
        case 1: quotePanelTab = "liked"
        case 2: quotePanelTab = "saved"
        default: quotePanelTab = "timeline"
        }
        refreshQuoteTabs()
        loadQuotePanelTab()
    }

    @objc private func didTapQuotePanelRetry() {
        quotePanelCache.removeValue(forKey: quotePanelTab)
        loadQuotePanelTab()
    }

    private func quotePanelScope() -> BearyAPI.Scope {
        switch quotePanelTab {
        case "liked": return .liked
        case "saved": return .saved
        default: return .timeline
        }
    }

    private func loadQuotePanelTab() {
        // 录屏批 (e)：面板已关时不启动加载指示（关闭淡出中误点 tab/重试也不起转圈，
        // 转圈只活在打开的面板里）；缓存分支也要停转圈——旧代码缓存返回时不 stop，
        // 上一次未缓存加载的转圈会残留到缓存行上。
        guard quotePanelOpen else {
            quotePanelSpinner.stopSpinning()
            quotePanelLoadingLabel.isHidden = true
            return
        }
        if let cached = quotePanelCache[quotePanelTab] {
            quotePanelLoading = false
            quotePanelFailed = false
            quotePanelSpinner.stopSpinning()
            quotePanelLoadingLabel.isHidden = true
            renderQuotePanelRows(entries: cached)
            return
        }
        quotePanelLoading = true
        quotePanelFailed = false
        quotePanelSpinner.startSpinning()
        quotePanelLoadingLabel.isHidden = false
        quotePanelEmptyLabel.isHidden = true
        quotePanelRetryButton.isHidden = true
        for arranged in quotePanelRows.arrangedSubviews {
            quotePanelRows.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        refreshQuotePanelStateLayout()
        quotePanelSeq += 1
        let seq = quotePanelSeq
        let tab = quotePanelTab
        // 静态性能修复：引用面板回包补账号代次校验（通知页／#759 同款口径，
        // 只读 BearyAPI.shared.authEpoch／authAccountId，不动 SessionManager 私有成员）。
        // 中央 API 路径只门控 401 通知与重试、不丢弃成功回包，切号后到达的旧回包
        // 原先会进回调写缓存；现先校验代次与账号，失配整单丢弃、不渲染、不写缓存。
        let requestEpoch = BearyAPI.shared.authEpoch
        let requestAccountId = BearyAPI.shared.authAccountId
        // B3：赞过/收藏 tab 先取个人页同范围快照作首批预览（见 loadQuotePanelPreview），
        // 再走网络补齐到 50 条并刷新；本人日记 tab 仍只走 .timeline 网络拉取。
        if tab == "liked" || tab == "saved" {
            loadQuotePanelPreview(tab: tab, seq: seq, requestEpoch: requestEpoch, requestAccountId: requestAccountId)
        }
        BearyAPI.shared.fetchEntries(scope: quotePanelScope(), limit: 50) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 已有新请求在途时转圈归新请求管，旧回包直接丢弃、不抢清。
                guard seq == self.quotePanelSeq, tab == self.quotePanelTab else { return }
                // 账号代次变了、但旧请求仍占着转圈：主动作废并收起加载态，
                // 旧账号缓存一并清掉，不渲染旧账号数据；面板回到当前账号空闲态，
                // 由用户点重试或切 tab 按新账号重拉。
                if requestEpoch != BearyAPI.shared.authEpoch ||
                    requestAccountId != BearyAPI.shared.authAccountId {
                    self.quotePanelSpinner.stopSpinning()
                    self.quotePanelLoadingLabel.isHidden = true
                    self.quotePanelLoading = false
                    self.quotePanelCache.removeAll()
                    self.refreshQuotePanelStateLayout()
                    return
                }
                self.quotePanelSpinner.stopSpinning()
                self.quotePanelLoadingLabel.isHidden = true
                self.quotePanelLoading = false
                switch result {
                case .success(let list):
                    // 网页 qpLoad 同款：排除正在编的那篇自身（编辑模式）；新建模式无自身可排。
                    var entries = list.entries ?? []
                    if let selfId = self.editingEntry?.id, !selfId.isEmpty {
                        entries = entries.filter { $0.id != selfId }
                    }
                    self.quotePanelCache[tab] = entries
                    self.quotePanelFailed = false
                    // 面板已关闭时只缓存不渲染（回包晚到不顶回已关闭的面板）。
                    if self.quotePanelOpen {
                        self.renderQuotePanelRows(entries: entries)
                    }
                case .failure(let error):
                    self.quotePanelFailed = true
                    // 引用面板 401 分流：此前失败分支不分错误，面板内既无登录
                    // 回退、重试也只会再撞 401。401（含 /me 专用的 authFailure）
                    // 走统一登录入口 onRequireLogin（与发布 401 同入口，不另起
                    // 登录 UI）；登录后不自动重拉——由用户点面板重试钮或切 tab
                    // 重试当前面板，避免换号后自动把别号的列表顶进当前面板。
                    // 普通网络/业务错误沿用面板重试钮，不弹登录。
                    let loginExpired: Bool
                    switch error {
                    case .unauthorized, .authFailure:
                        loginExpired = true
                    default:
                        loginExpired = false
                    }
                    if loginExpired {
                        self.quotePanelEmptyLabel.text = "登录已失效，请重新登录后重试"
                        self.quotePanelEmptyLabel.isHidden = false
                        self.quotePanelRetryButton.isHidden = false
                        self.onRequireLogin?()
                    } else {
                        self.quotePanelRetryButton.isHidden = false
                    }
                    self.refreshQuotePanelStateLayout()
                }
            }
        }
    }

    /// B3：引用面板赞过/收藏 tab 的首批预览——读个人页同范围磁盘快照
    /// （BearyProfileCache：本人页 liked/saved 各首屏 20 条，与面板
    /// .liked/.saved 同范围；仅本人页落盘，他人篇不进桶）。有内容即先渲染、
    /// 再等网络补齐到 50 条；快照为空/缺失时不动作，全程走网络。
    /// 预览只渲染、不写 quotePanelCache：网络补齐回包仍是权威，失败时
    /// 预览行保留、重试钮照常出现；网络已回包时预览不再覆盖。
    /// 预览同样排除正在编的自身篇；选中、发布时仍走现有引用可见性检查。
    private func loadQuotePanelPreview(tab: String, seq: Int, requestEpoch: Int, requestAccountId: Int?) {
        guard let uid = SessionManager.shared.currentUser?.id else { return }
        BearyProfileCache.load(bucket: "\(uid)") { [weak self] snap in
            guard let self = self else { return }
            guard seq == self.quotePanelSeq, tab == self.quotePanelTab, self.quotePanelOpen else { return }
            guard requestEpoch == BearyAPI.shared.authEpoch,
                  requestAccountId == BearyAPI.shared.authAccountId else { return }
            // 网络补齐已到（本 tab 缓存已写）时不拿旧快照覆盖新鲜行。
            guard self.quotePanelCache[tab] == nil else { return }
            guard let snap = snap else { return }
            var entries: [Entry] = (tab == "liked") ? snap.liked : snap.saved
            if let selfId = self.editingEntry?.id, !selfId.isEmpty {
                entries = entries.filter { $0.id != selfId }
            }
            guard !entries.isEmpty else { return }
            self.quotePanelSpinner.stopSpinning()
            self.quotePanelLoadingLabel.isHidden = true
            self.renderQuotePanelRows(entries: entries)
        }
    }

    /// 面板行空态文案按 tab 分三句（网页 QP_EMPTY 同款：我的/赞过的/收藏的）。
    private func quotePanelEmptyText() -> String {
        switch quotePanelTab {
        case "liked": return BearyRepeatedCopy.emptyNoLikedEntries
        case "saved": return BearyRepeatedCopy.emptyNoSavedEntries
        default: return "还没有可引用的日记"
        }
    }

    /// 面板行：完整 lite 卡（网页 diaryCardLite 同款：头像 40 + 名 + 日期 + 全文 +
    /// 118 图片条 + 天气图标；名截断优先；Plus 皇冠已按清单取消显示；iCity：无 pill）。
    /// 112：行内无动作行（无赞/收藏/分享入口），唯一点按目标是整行选引用；
    /// 头行 stack 与分隔线设不可交互、图条点按走同一选篇路径，行内不留
    /// 第二触摸目标（看不见又能点的半截热区）。
    private func renderQuotePanelRows(entries: [Entry]) {
        // 第一轮 19：按 ID 复用行——旧行先按 id 建表；新列表同 id 且可见字段、
        // 选中态均未变者复用行视图（不重建、不重载图、不重播入场）；字段变了、
        // 选中态翻了、无 id 者重建；旧列表多余的行在循环后摘掉并停掉它的天气动效。
        // （缓存→网络交接、预览→网络补齐、取消选中重渲染三路都走这里。）
        var oldRowsById: [String: (button: UIButton, entry: Entry)] = [:]
        for (index, button) in quotePanelRowButtons.enumerated() where index < quotePanelRowEntries.count {
            if let id = quotePanelRowEntries[index].id {
                oldRowsById[id] = (button, quotePanelRowEntries[index])
            }
        }
        let previousButtons = quotePanelRowButtons
        quotePanelRowEntries = []
        quotePanelRowButtons = []
        // 录屏批 (e/f)：行渲染即加载结束，转圈与加载文案到此为止，不留残影。
        quotePanelSpinner.stopSpinning()
        quotePanelLoadingLabel.isHidden = true
        quotePanelEmptyLabel.text = quotePanelEmptyText()
        quotePanelEmptyLabel.isHidden = !entries.isEmpty
        quotePanelRetryButton.isHidden = !quotePanelFailed
        // 预览选中态（重进面板时淡橙底 + 右侧对勾；编辑态比 lockedQuote，
        // 新建态比 selectedQuote），循环内共用同一值。
        let currentSelectedQuoteId = isEditMode ? lockedQuote?.entryId : selectedQuote?.entryId
        for entry in entries {
            // 第一轮 19：同 id 行复用——可见字段与选中态均未变者只调换栈内位置，
            // 不重建、不重载图、不重播入场；字段变了、选中态翻了、无 id 者走下建行。
            let isSelectedRow = currentSelectedQuoteId != nil && entry.id == currentSelectedQuoteId
            if let id = entry.id, let old = oldRowsById[id],
               !quotePanelRowNeedsRebuild(old: old.entry, new: entry),
               old.button.isSelected == isSelectedRow {
                oldRowsById.removeValue(forKey: id)
                quotePanelRows.removeArrangedSubview(old.button)
                quotePanelRows.addArrangedSubview(old.button)
                quotePanelRowEntries.append(entry)
                quotePanelRowButtons.append(old.button)
                // 复用行底色同步刷：建行时才设底色，复用不重建；底色口径改后
                // （bg→透明）旧行须跟新口径走，否则黑底残留、与 sheet 拼色。
                old.button.backgroundColor = isSelectedRow ? BearyColors.alpha(BearyColors.ink, 0.08) : .clear
                continue
            }
            // 审计 P0-2：选择引用加卡片同款 viewer 门控——赞过/收藏 tab 里翻回私密的
            // 他人日记不得出全文：只显占位行、不可选（作者本人或有效公开才出全文行）。
            // 审计 26-12：仅好友档例外——先占位、互关确认后补全文行（见
            // requestQuoteFriendsOnlyAccess，与草稿恢复 :8645 同口径），预览与选择
            // 共用同一道门，未确认前一律 fail-closed 留占位。
            // 占位主句与引用卡新口径一致（私密档“该日记已设为私密”；仅好友档走 10a 定版
            // “该日记仅好友可见”；picker 行无 published_at 可靠区分，不挂“已转”提醒句）。
            let viewerId = SessionManager.shared.currentUser?.id
            let quoteIsAuthor = entry.isMine == true || (entry.authorId != nil && viewerId != nil && entry.authorId == viewerId)
            if !quoteIsAuthor && !BearyEphemeral.isEffectivelyPublic(entry) && !quoteFriendsOnlyAllowedEntryIds.contains(entry.id ?? "") {
                if entry.isFriendsOnly {
                    requestQuoteFriendsOnlyAccess(entry: entry)
                }
                let lockedButton = UIButton(type: .custom)
                lockedButton.translatesAutoresizingMaskIntoConstraints = false
                lockedButton.isEnabled = false
                // 占位行底色透明：与可选行一致，整列表只露同一层 sheet 玻璃。
                lockedButton.backgroundColor = .clear
                let lockedLabel = UILabel()
                lockedLabel.translatesAutoresizingMaskIntoConstraints = false
                lockedLabel.font = UIFont.systemFont(ofSize: 15)
                lockedLabel.textColor = BearyColors.gray
                lockedLabel.text = entry.isFriendsOnly ? "该日记仅好友可见" : "该日记已设为私密"
                let lockedSeparator = UIView()
                lockedSeparator.translatesAutoresizingMaskIntoConstraints = false
                lockedSeparator.backgroundColor = BearyColors.line
                lockedButton.addSubview(lockedLabel)
                lockedButton.addSubview(lockedSeparator)
                NSLayoutConstraint.activate([
                    lockedLabel.topAnchor.constraint(equalTo: lockedButton.topAnchor, constant: 16),
                    lockedLabel.leadingAnchor.constraint(equalTo: lockedButton.leadingAnchor, constant: 16),
                    lockedLabel.trailingAnchor.constraint(equalTo: lockedButton.trailingAnchor, constant: -16),
                    lockedSeparator.topAnchor.constraint(equalTo: lockedLabel.bottomAnchor, constant: 16),
                    lockedSeparator.leadingAnchor.constraint(equalTo: lockedButton.leadingAnchor, constant: 16),
                    lockedSeparator.trailingAnchor.constraint(equalTo: lockedButton.trailingAnchor, constant: -16),
                    lockedSeparator.heightAnchor.constraint(equalToConstant: 0.5),
                    lockedSeparator.bottomAnchor.constraint(equalTo: lockedButton.bottomAnchor),
                ])
                quotePanelRows.addArrangedSubview(lockedButton)
                // 平行映射保持对齐（占位行无点按目标，绝不触发选择；入场动画同行）。
                quotePanelRowEntries.append(entry)
                quotePanelRowButtons.append(lockedButton)
                continue
            }
            // 预览选中态见循环顶（isSelectedRow 已算好）：选中行淡橙底 + 右侧对勾，
            // 未选行仍走页面底色。
            let rowButton = UIButton(type: .custom)
            rowButton.translatesAutoresizingMaskIntoConstraints = false
            // 行底色透明：面板已在系统底 sheet 里，整列表只露同一层无色玻璃；
            // 旧口径走页面底色 bg（深色 11,11,13 近纯黑）是面板还在页内时的写法，
            // 搬进 sheet 后每行一块黑、与 sheet 顶区灰底拼色。选中行仍是 8% 墨色半透明，
            // 在玻璃上照常显选中态。作者、时间、正文、行内边距、分割线、点按行为均不动。
            rowButton.backgroundColor = isSelectedRow ? BearyColors.alpha(BearyColors.ink, 0.08) : .clear
            let authorName = entry.authorName ?? "用户"
            let avatarView = UIImageView()
            avatarView.translatesAutoresizingMaskIntoConstraints = false
            avatarView.contentMode = .scaleAspectFill
            avatarView.clipsToBounds = true
            avatarView.layer.cornerRadius = 20
            avatarView.layer.masksToBounds = true
            let avatarFallback = UILabel()
            avatarFallback.translatesAutoresizingMaskIntoConstraints = false
            avatarFallback.font = UIFont.boldSystemFont(ofSize: 16)
            avatarFallback.textColor = BearyColors.gray
            avatarFallback.backgroundColor = BearyColors.surface2
            avatarFallback.textAlignment = .center
            avatarFallback.layer.cornerRadius = 20
            avatarFallback.layer.masksToBounds = true
            if let avatarPath = entry.authorAvatar, let url = BearyImageURLs.avatarURL(avatarPath) {
                avatarView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 40 * UIScreen.main.scale)
                avatarView.isHidden = false
                avatarFallback.isHidden = true
            } else {
                avatarView.isHidden = true
                avatarFallback.isHidden = false
                avatarFallback.text = String(authorName.prefix(1)).uppercased()
            }
            // 头行：名（截断优先）+ 皇冠 + 日期 + 天气，横向 stack（iCity：无 pill）。
            let headerStack = UIStackView()
            headerStack.translatesAutoresizingMaskIntoConstraints = false
            headerStack.axis = .horizontal
            headerStack.spacing = 8
            headerStack.alignment = .center
            // 112：UIStackView 默认可交互，挂在行钮里会截留名/日期区的点按
            // （点按落到 stack 本身、行钮收不到，行内出现点按无反应的半截区）；
            // 行内唯一点按目标是选引用，故头行 stack 本身不可交互，点按透传行钮。
            headerStack.isUserInteractionEnabled = false
            let nameLabel = UILabel()
            nameLabel.translatesAutoresizingMaskIntoConstraints = false
            nameLabel.font = BearyDynamicType.cardTitleFont()
            nameLabel.textColor = BearyColors.ink
            nameLabel.numberOfLines = 1
            nameLabel.lineBreakMode = .byTruncatingTail
            nameLabel.text = authorName
            nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            headerStack.addArrangedSubview(nameLabel)
            // 崩溃 2（21:38 引用面板 mutuallyExclusiveConstraints）：此前这里建一个
            // isHidden=true 的皇冠图，加进横向 headerStack 后再激活 required 宽 19。
            // UIStackView 给隐藏 arranged 子项激活 required 的 'UISV-hiding' 宽 0 约束，
            // 再激活宽 19 即与系统约束互斥抛错（栈帧：直接 activate ← renderQuotePanelRows，
            // 无 UIStackView 帧，因冲突约束在 addArrangedSubview 时已激活）。
            // 皇冠按清单本就一律隐藏（零像素贡献），故直接不建该视图——资产与
            // authorPlus 数据不动，只删这个永不显示的视图；显式尺寸 + 隐藏入栈
            // 的组合今后也不许再出现（要藏就别入栈，要入栈就别给 required 尺寸）。
            // 22:44 订正：皇冠删后 71 包仍同栈崩，证实真因不在皇冠——是下方
            // separator 只创建未挂载（见 rowButton.addSubview(separator) 处注释）。
            let dateLabel = UILabel()
            dateLabel.translatesAutoresizingMaskIntoConstraints = false
            // 第一轮 11：裸 13pt 改 scaledFont，跟随系统字号。
            dateLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
            dateLabel.adjustsFontForContentSizeCategory = true
            dateLabel.textColor = BearyColors.gray
            dateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            if let ms = entry.createdAt {
                dateLabel.text = quoteRowDate(ms: ms, timeZone: entry.diaryTimeZone)
            } else {
                dateLabel.text = nil
            }
            headerStack.addArrangedSubview(dateLabel)
            // 112 引用列表 v2：状态 pill 放在作者名与时间之后、同一头行；
            // 四态按真实可见性实时取（不写死）：存活期限时 → 虚线边蓝字“限时”，
            // 有效公开 → 实线边橙字“公开”，仅好友 → 墨字灰底“仅好友”
            // （与搜索页同口径，黑白灰新标准），其余 → 实线边蓝字“私密”。
            // 颜色口径走现行三色制（公开橙 #ff9500、私密蓝 #007aff/#0a84ff），不自创新色；
            // 天气图标仍在 pill 之后，名截断优先、pill 不让步。
            let statusPill = BearyQuoteStatusPillView()
            statusPill.translatesAutoresizingMaskIntoConstraints = false
            if BearyEphemeral.isLive(entry) {
                statusPill.configure(text: "限时", style: .limited)
            } else if BearyEphemeral.isEffectivelyPublic(entry) {
                statusPill.configure(text: "公开", style: .public)
            } else if entry.isFriendsOnly {
                statusPill.configure(text: "仅好友", style: .friends)
            } else {
                statusPill.configure(text: "私密", style: .private)
            }
            statusPill.setContentHuggingPriority(.required, for: .horizontal)
            statusPill.setContentCompressionResistancePriority(.required, for: .horizontal)
            headerStack.addArrangedSubview(statusPill)
            if let weather = entry.weather {
                let weatherView = UIImageView()
                weatherView.translatesAutoresizingMaskIntoConstraints = false
                weatherView.image = BearyIconImages.image(named: "icon_wx_\(BearyText.weatherStaticKey(for: weather))", pointSize: 15)
                weatherView.tintColor = BearyColors.gray
                weatherView.contentMode = .scaleAspectFit
                weatherView.setContentCompressionResistancePriority(.required, for: .horizontal)
                headerStack.addArrangedSubview(weatherView)
                NSLayoutConstraint.activate([
                    weatherView.widthAnchor.constraint(equalToConstant: 15),
                    weatherView.heightAnchor.constraint(equalToConstant: 15),
                ])
                // 引用行天气图标贴动态 Lottie（底层静态图作 fallback；面板关闭／
                // 行重渲染时由 clearQuoteWeatherEmotes 统一停播摘掉）。
                if let staticImage = weatherView.image {
                    let overlay = BearyEmoteView(key: BearyText.weatherLottieKey(for: weather), animated: true, fallbackImage: staticImage)
                    overlay.translatesAutoresizingMaskIntoConstraints = false
                    weatherView.addSubview(overlay)
                    NSLayoutConstraint.activate([
                        overlay.topAnchor.constraint(equalTo: weatherView.topAnchor),
                        overlay.leadingAnchor.constraint(equalTo: weatherView.leadingAnchor),
                        overlay.trailingAnchor.constraint(equalTo: weatherView.trailingAnchor),
                        overlay.bottomAnchor.constraint(equalTo: weatherView.bottomAnchor),
                    ])
                    quoteWeatherEmoteViews.append(overlay)
                }
            }
            // iCity 倒计时 pill 已废，但 112 v2 起选篇行挂状态 pill（见头行 statusPill，
            // 非倒计时）；私密与公开行此前无 pill，现按真实可见性补齐三态。
            let contentLabel = UILabel()
            contentLabel.translatesAutoresizingMaskIntoConstraints = false
            contentLabel.numberOfLines = 0
            contentLabel.font = BearyDynamicType.diaryBodyFont()
            contentLabel.textColor = BearyColors.ink
            let panelParagraph = NSMutableParagraphStyle()
            panelParagraph.lineHeightMultiple = 1.75
            // 2026-11-14 引用行表情修：此前纯文本 NSAttributedString 不解析
            // [mood:xxx] 记号，行里直接露出原文；改走卡片／详情同款共享解析器
            // BearyText.inlineAttributedText，记号转回小熊表情（节日款走 Lottie
            // 静态帧，GIF 记号按本篇 images 找回 key、首帧占位由覆盖层播动画）。
            contentLabel.attributedText = BearyText.inlineAttributedText(from: entry.content ?? "", font: BearyDynamicType.diaryBodyFont(), color: BearyColors.ink, paragraphStyle: panelParagraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
            // 引用行正文内联 GIF 覆盖层（卡片同款）：无本层时 [gif:] 只显首帧静图。
            let quoteRowGIFOverlay = BearyInlineGIFOverlay()
            quoteRowGIFOverlay.attach(to: contentLabel, gifKeys: entry.images ?? [])
            quotePanelRowGIFOverlays[ObjectIdentifier(rowButton)] = quoteRowGIFOverlay
            let separator = UIView()
            separator.translatesAutoresizingMaskIntoConstraints = false
            separator.backgroundColor = BearyColors.line
            // 112：同头行 stack——普通 UIView 默认可交互，2pt 分隔线带会截留点按；
            // 行内唯一点按目标是选引用，分隔线不可交互，点按透传行钮。
            separator.isUserInteractionEnabled = false
            rowButton.addSubview(avatarView)
            rowButton.addSubview(avatarFallback)
            rowButton.addSubview(headerStack)
            rowButton.addSubview(contentLabel)
            // 22:44 引用闪退真因：separator 此前只创建未挂载，约束却锚向 rowButton 子树，
            // 无公共祖先致 activate 在首行当场抛错（与条目内容、Plus、天气、图片全无关）；
            // 必须先挂载再激活，否则每渲染必崩。
            rowButton.addSubview(separator)
            if isSelectedRow {
                let checkView = UIView()
                checkView.translatesAutoresizingMaskIntoConstraints = false
                checkView.backgroundColor = BearyColors.ink
                checkView.layer.cornerRadius = 12
                checkView.layer.masksToBounds = true
                checkView.isUserInteractionEnabled = false
                // r21-A13 跟进：引用行选中徽标改官方 icon_check，不再用文字“✓”
                //（与通知复选同口径：底是 ink、对勾取反色 bg）。
                let checkImageView = UIImageView()
                checkImageView.translatesAutoresizingMaskIntoConstraints = false
                checkImageView.contentMode = .scaleAspectFit
                checkImageView.tintColor = BearyColors.bg
                checkImageView.image = BearyIconImages.image(named: "icon_check", pointSize: 14)
                checkView.addSubview(checkImageView)
                rowButton.addSubview(checkView)
                NSLayoutConstraint.activate([
                    checkView.topAnchor.constraint(equalTo: rowButton.topAnchor, constant: 16),
                    checkView.trailingAnchor.constraint(equalTo: rowButton.trailingAnchor, constant: -2),
                    checkView.widthAnchor.constraint(equalToConstant: 24),
                    checkView.heightAnchor.constraint(equalToConstant: 24),
                    checkImageView.centerXAnchor.constraint(equalTo: checkView.centerXAnchor),
                    checkImageView.centerYAnchor.constraint(equalTo: checkView.centerYAnchor),
                ])
            }
            var lastBottomAnchor: NSLayoutYAxisAnchor = contentLabel.bottomAnchor
            var lastBottomConstant: CGFloat = 14
            let entryImages = entry.images ?? []
            if !entryImages.isEmpty {
                let imagesScrollView = UIScrollView()
                imagesScrollView.translatesAutoresizingMaskIntoConstraints = false
                imagesScrollView.showsHorizontalScrollIndicator = false
                // 112：图条是行钮的子视图 UIScrollView，点按默认被滑条截留、
                // 落不到行钮（图区点按无反应）；补点按手势走同一选篇路径，
                // 横滑仍由 pan 手势接管，点按与滑动不冲突——行内从此只有
                // 一个点按结果：选引用，不存在第二触摸目标。
                let stripTap = UITapGestureRecognizer(target: self, action: #selector(didTapQuotePanelImageStrip(_:)))
                imagesScrollView.addGestureRecognizer(stripTap)
                let imagesStack = UIStackView()
                imagesStack.translatesAutoresizingMaskIntoConstraints = false
                imagesStack.axis = .horizontal
                imagesStack.spacing = 8
                imagesStack.alignment = .center
                rowButton.addSubview(imagesScrollView)
                imagesScrollView.addSubview(imagesStack)
                for key in entryImages {
                    let imageView = UIImageView()
                    imageView.translatesAutoresizingMaskIntoConstraints = false
                    imageView.contentMode = .scaleAspectFill
                    imageView.clipsToBounds = true
                    imageView.layer.cornerRadius = BearyCorners.single
                    imageView.layer.masksToBounds = true
                    if let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                        // B3-2：面板行图与引用条同规格（高 118、宽 65–262），取上限 262。
                        imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 262 * UIScreen.main.scale)
                    }
                    imagesStack.addArrangedSubview(imageView)
                    // 高 118、宽按原图比例（网页 stripW 口径：65–262 夹取）；无尺寸时兜底 153。
                    var thumbWidth: CGFloat = 153
                    if let dims = entry.imgDims, let pair = dims[key], pair.count >= 2, pair[0] > 0, pair[1] > 0 {
                        thumbWidth = min(262, max(65, round(118 * CGFloat(pair[0]) / CGFloat(pair[1]))))
                    }
                    imageView.widthAnchor.constraint(equalToConstant: thumbWidth).isActive = true
                    imageView.heightAnchor.constraint(equalToConstant: 118).isActive = true
                }
                NSLayoutConstraint.activate([
                    imagesScrollView.topAnchor.constraint(equalTo: contentLabel.bottomAnchor, constant: 10),
                    imagesScrollView.leadingAnchor.constraint(equalTo: rowButton.leadingAnchor, constant: 54),
                    imagesScrollView.trailingAnchor.constraint(equalTo: rowButton.trailingAnchor, constant: -2),
                    imagesScrollView.heightAnchor.constraint(equalToConstant: 118),
                    imagesStack.topAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.topAnchor),
                    imagesStack.bottomAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.bottomAnchor),
                    imagesStack.leadingAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.leadingAnchor),
                    imagesStack.trailingAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.trailingAnchor),
                    imagesStack.heightAnchor.constraint(equalTo: imagesScrollView.frameLayoutGuide.heightAnchor),
                ])
                lastBottomAnchor = imagesScrollView.bottomAnchor
                lastBottomConstant = 14
            }
            NSLayoutConstraint.activate([
                avatarView.topAnchor.constraint(equalTo: rowButton.topAnchor, constant: 16),
                avatarView.leadingAnchor.constraint(equalTo: rowButton.leadingAnchor, constant: 2),
                avatarView.widthAnchor.constraint(equalToConstant: 40),
                avatarView.heightAnchor.constraint(equalToConstant: 40),
                avatarFallback.topAnchor.constraint(equalTo: rowButton.topAnchor, constant: 16),
                avatarFallback.leadingAnchor.constraint(equalTo: rowButton.leadingAnchor, constant: 2),
                avatarFallback.widthAnchor.constraint(equalToConstant: 40),
                avatarFallback.heightAnchor.constraint(equalToConstant: 40),
                headerStack.topAnchor.constraint(equalTo: rowButton.topAnchor, constant: 16),
                headerStack.leadingAnchor.constraint(equalTo: rowButton.leadingAnchor, constant: 54),
                headerStack.trailingAnchor.constraint(lessThanOrEqualTo: rowButton.trailingAnchor, constant: isSelectedRow ? -34 : -2),
                contentLabel.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 4),
                contentLabel.leadingAnchor.constraint(equalTo: rowButton.leadingAnchor, constant: 54),
                contentLabel.trailingAnchor.constraint(equalTo: rowButton.trailingAnchor, constant: isSelectedRow ? -34 : -2),
                separator.topAnchor.constraint(equalTo: lastBottomAnchor, constant: lastBottomConstant),
                // R7(c)：分隔线 leading 与正文左边缘对齐：正文/头行 leading 均为 54
                //（头像 40 + 左距 2 + 间距 12），此前分隔线从头像左边缘（2）起。
                separator.leadingAnchor.constraint(equalTo: rowButton.leadingAnchor, constant: 54),
                separator.trailingAnchor.constraint(equalTo: rowButton.trailingAnchor, constant: -2),
                // 2026-10-29 第 26 项：行间分隔线按详情页口径用 2pt（原 1pt）；
                // leading/trailing 不动（行内内容：头像、名字、时间、正文一字不动）。
                // 第二轮增量审计第 10 项：统一为 1pt（Li 点选）；只改高度，其余不动。
                // 2026-11-21 全站分隔线统一 0.5pt（Li 定），此行随之改 0.5。
                separator.heightAnchor.constraint(equalToConstant: 0.5),
                separator.bottomAnchor.constraint(equalTo: rowButton.bottomAnchor),
            ])
            rowButton.addTarget(self, action: #selector(didTapQuotePanelRow(_:)), for: .touchUpInside)
            // 审计 R9 ⑤：候选行无障碍名按「作者、标题、正文摘要、图片数量」组成，
            // 纯图片无正文的日记也不再是空名；选中态同步读屏（isSelected + .selected 特征）。
            rowButton.isSelected = isSelectedRow
            if isSelectedRow {
                rowButton.accessibilityTraits.insert(.selected)
            } else {
                rowButton.accessibilityTraits.remove(.selected)
            }
            rowButton.accessibilityLabel = quoteRowAccessibilityLabel(entry: entry, authorName: authorName, imageCount: entryImages.count)
            rowButton.accessibilityHint = "选择这篇日记作为引用"
            quotePanelRows.addArrangedSubview(rowButton)
            // 行与日记的并行映射：渲染时同步重建，点行时按按钮身份取对应日记。
            quotePanelRowEntries.append(entry)
            quotePanelRowButtons.append(rowButton)
        }
        // 第一轮 19：摘掉旧列表里多余的行（无新 id、字段变了重建、选中态翻了
        // 重建所产生的旧钮），只停掉这些行的天气动效，复用行的动效不动。
        for oldButton in previousButtons where !quotePanelRowButtons.contains(where: { $0 === oldButton }) {
            quotePanelRows.removeArrangedSubview(oldButton)
            oldButton.removeFromSuperview()
            clearQuoteWeatherEmotes(in: oldButton)
            quotePanelRowGIFOverlays[ObjectIdentifier(oldButton)]?.clear()
            quotePanelRowGIFOverlays[ObjectIdentifier(oldButton)] = nil
        }
        // M6：行入场错峰淡入＋8pt 上滑（减动效跳过；审计 P2-24：只播新 key 行——换 tab
        // 重建时已播过的行不重播，错峰序号按本轮新行动，不按绝对行号）。
        if UIAccessibility.isReduceMotionEnabled == false {
            var animIndex = 0
            for (index, button) in quotePanelRowButtons.enumerated() {
                let key = index < quotePanelRowEntries.count ? (quotePanelRowEntries[index].id ?? "row-\(index)") : "row-\(index)"
                guard !quotePanelAnimatedRowKeys.contains(key) else { continue }
                quotePanelAnimatedRowKeys.insert(key)
                button.alpha = 0
                button.transform = CGAffineTransform(translationX: 0, y: 8)
                UIView.animate(withDuration: BearyMotion.normal, delay: min(Double(animIndex) * 0.03, 0.24), options: [], animations: {
                    button.alpha = 1
                    button.transform = .identity
                }, completion: nil)
                animIndex += 1
            }
        }
        // 审计 R9 A：行全部落栈后再定状态区位置——有行又有失败态时状态区
        // 落到行下方（行底约束随之停用），不覆盖行。
        refreshQuotePanelStateLayout()
        updatePreferredContentSize()
    }

    /// 引用面板仅好友行互关校验（与草稿恢复 verifyRestoredQuote :8645 同口径：
    /// fetchFollowState 的 mutual，或 following＋followedBy 双向；其余一律
    /// fail-closed）。发起时拍鉴权快照（authEpoch＋authAccountId，BearyQuoteGate
    /// r29-5 同口径），回包失配不解锁；确认互关后记入允许集并重渲当前 tab，
    /// 占位行即升为全文可选行。非互关／失败／面板已关／行已不在列表时不动作。
    private func requestQuoteFriendsOnlyAccess(entry: Entry) {
        guard SessionManager.shared.isLoggedIn,
              let authorId = entry.authorId,
              let entryId = entry.id, !entryId.isEmpty,
              !quoteFriendsOnlyAllowedEntryIds.contains(entryId),
              !quoteFriendsOnlyPendingEntryIds.contains(entryId) else { return }
        quoteFriendsOnlyPendingEntryIds.insert(entryId)
        let tab = quotePanelTab
        let requestEpoch = BearyAPI.shared.authEpoch
        let requestAccountId = BearyAPI.shared.authAccountId
        BearyAPI.shared.fetchFollowState(userId: authorId) { [weak self] stateResult in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.quoteFriendsOnlyPendingEntryIds.remove(entryId)
                guard requestEpoch == BearyAPI.shared.authEpoch,
                      requestAccountId == BearyAPI.shared.authAccountId else { return }
                let mutual: Bool = {
                    if case .success(let state) = stateResult {
                        return (state.mutual ?? false) || ((state.following ?? false) && (state.followedBy ?? false))
                    }
                    return false
                }()
                guard mutual else { return }
                self.quoteFriendsOnlyAllowedEntryIds.insert(entryId)
                guard self.quotePanelOpen, tab == self.quotePanelTab else { return }
                if let cached = self.quotePanelCache[tab], cached.contains(where: { $0.id == entryId }) {
                    self.renderQuotePanelRows(entries: cached)
                } else if self.quotePanelRowEntries.contains(where: { $0.id == entryId }) {
                    self.renderQuotePanelRows(entries: self.quotePanelRowEntries)
                }
            }
        }
    }
    /// 第一轮 19：引用行复用判定——行渲染读到的可见字段任一不同即重建该行。
    /// （选中态另由调用处比对：行钮 isSelected 翻了也重建。）
    private func quotePanelRowNeedsRebuild(old: Entry, new: Entry) -> Bool {
        old.authorId != new.authorId
            || old.authorName != new.authorName
            || old.authorAvatar != new.authorAvatar
            || old.content != new.content
            || old.images != new.images
            || old.imgDims != new.imgDims
            || old.weather != new.weather
            || old.createdAt != new.createdAt
            || old.visibility != new.visibility
            || old.ephemeralUntil != new.ephemeralUntil
            || old.isPublic != new.isPublic
            || old.isMine != new.isMine
    }

    /// 第一轮 19：只停掉某行内的天气动效（行复用时其余行的动效不动；
    /// 面板关闭仍走全量 clearQuoteWeatherEmotes）。
    private func clearQuoteWeatherEmotes(in rowButton: UIButton) {
        var remaining: [BearyEmoteView] = []
        remaining.reserveCapacity(quoteWeatherEmoteViews.count)
        for overlay in quoteWeatherEmoteViews {
            if overlay.isDescendant(of: rowButton) {
                overlay.stop()
                overlay.removeFromSuperview()
            } else {
                remaining.append(overlay)
            }
        }
        quoteWeatherEmoteViews = remaining
    }

    /// 面板行与日记的并行映射（行按钮按顺序与 entries 对应，渲染时同步重建）。
    private var quotePanelRowEntries: [Entry] = []
    private var quotePanelRowButtons: [UIButton] = []
    /// 引用面板行正文内联 GIF 覆盖层（卡片同款）：按行按钮登记，行摘掉时清理。
    private var quotePanelRowGIFOverlays: [ObjectIdentifier: BearyInlineGIFOverlay] = [:]
    /// 审计 P2-24：引用面板已播入场行的键集（搜索页 lastResultRowKeys 同口径）——
    /// 换 tab 重建时只播新 key 行，已播行不重播；面板每次打开时清空（见 setQuotePanelOpen）。
    private var quotePanelAnimatedRowKeys: Set<String> = []
    /// 审计 26-12：本轮编辑器内已验互关的仅好友引用篇 id 集——行渲染门控
    /// 的同步放行依据（异步校验见 requestQuoteFriendsOnlyAccess；未登录／
    /// 失败／非互关一律不进集，fail-closed）。
    private var quoteFriendsOnlyAllowedEntryIds: Set<String> = []
    /// 审计 26-12：仅好友互关校验在途篇 id 集——重渲时不重复发起同一篇的
    /// 请求（fetchFollowState 本身亦按作者去重在途请求）。
    private var quoteFriendsOnlyPendingEntryIds: Set<String> = []

    /// 112：图条点按 → 按宿主行钮走同一选篇路径（图条是 UIScrollView 子视图，
    /// 点按默认落不到行钮；横滑仍由 pan 接管，点按与滑动不冲突）。
    @objc private func didTapQuotePanelImageStrip(_ gesture: UITapGestureRecognizer) {
        guard let strip = gesture.view, let rowButton = strip.superview as? UIButton else { return }
        selectQuotePanelRow(rowButton)
    }

    @objc private func didTapQuotePanelRow(_ sender: UIButton) {
        selectQuotePanelRow(sender)
    }

    /// 引用行唯一点按结果：选引用。行内不挂赞/收藏/分享等任何动作入口
    /// （lite 行本来就没有动作行；头行 stack 与分隔线另设不可交互，见渲染处，
    /// 点按不再被行内子视图截留或分流）。
    private func selectQuotePanelRow(_ button: UIButton) {
        var picked: Entry?
        for index in 0..<quotePanelRowButtons.count {
            if index < quotePanelRowEntries.count && quotePanelRowButtons[index] == button {
                picked = quotePanelRowEntries[index]
            }
        }
        guard let entry = picked, let entryId = entry.id, let content = entry.content else { return }
        // 预览“再点取消”口径：点已选中的行即取消引用、留在面板里可另选；
        // 点未选中的行仍走现行唯一路径（应用 + 关面板）。不改行内动作（行内本无赞/收藏钮）。
        let currentSelectedQuoteId = isEditMode ? lockedQuote?.entryId : selectedQuote?.entryId
        if currentSelectedQuoteId != nil && entryId == currentSelectedQuoteId {
            if isEditMode {
                lockedQuote = nil
                clearPendingCheckpointQuoteRetry()
            } else {
                selectedQuote = nil
                saveDraftNow()
            }
            refreshQuoteSection()
            updatePublishState()
            if let cached = quotePanelCache[quotePanelTab] {
                renderQuotePanelRows(entries: cached)
            } else {
                loadQuotePanelTab()
            }
            return
        }
        let quote = SelectedQuote(entryId: entryId, content: content, createdAt: entry.createdAt, authorName: entry.authorName, authorAvatar: entry.authorAvatar, authorId: entry.authorId, isMine: entry.isMine, authorHandle: entry.authorHandle, images: entry.images ?? [], isPublic: BearyEphemeral.isEffectivelyPublic(entry), publishAt: entry.publishAt, imgDims: entry.imgDims, isDeleted: false, visibility: entry.visibility, ephemeralUntil: entry.ephemeralUntil)
        if isEditMode {
            lockedQuote = quote
            clearPendingCheckpointQuoteRetry()
        } else {
            selectedQuote = quote
            // 网页选篇后 saveDraftQuiet 立即落盘，不走防抖。
            saveDraftNow()
        }
        setQuotePanelOpen(false)
        refreshQuoteSection()
        updatePublishState()
    }

    /// 审计 R9 ⑤：引用候选行无障碍名，按「作者、标题、正文摘要、图片数量」
    /// 顺序组成；正文只读摘要（换行压平、前 60 字，超长截断加省略号），
    /// 不全文读出；无标题／无正文的段直接跳过，纯图片行仍有作者＋图片数。
    private func quoteRowAccessibilityLabel(entry: Entry, authorName: String, imageCount: Int) -> String {
        var parts: [String] = [authorName]
        if let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            parts.append(title)
        }
        if let content = entry.content?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty {
            let flattened = content.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            parts.append(flattened.count > 60 ? String(flattened.prefix(60)) + "…" : flattened)
        }
        if imageCount > 0 {
            parts.append("\(imageCount)张图片")
        }
        return parts.joined(separator: "，")
    }

    /// 面板行日期（2026-11-30 Li 定，广场外一律绝对）：一律“/”绝对日期（见 BearyVisibilityText.diaryAbsoluteTimeString）。
    /// 2026-11-21 日期完全本地化：走共享 helper，跟 App 语言；兜底沿用
    /// 原来的“/”绝对日期（不带年时分）；时区按被引篇的日记时区显示。
    private func quoteRowDate(ms: Int, timeZone: TimeZone? = nil) -> String {
        if let absolute = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: ms, timeZone: timeZone) {
            return absolute
        }
        return BearyDiaryCardCell.feedTimeString(ms: ms, timeZone: timeZone)
    }

    // MARK: - 图片预览（网页 img-preview：无标题、无 + 块，空时整条隐藏）

    private func buildImageRow() {
        imageScrollView.showsHorizontalScrollIndicator = false
        imageScrollView.delaysContentTouches = false
        imageStackView.axis = .horizontal
        imageStackView.spacing = 8
        imageStackView.alignment = .center
        imageScrollView.translatesAutoresizingMaskIntoConstraints = false
        imageStackView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(imageScrollView)
        imageScrollView.addSubview(imageStackView)
        // 第二轮增量审计第 6 项：96 高约束单独存引用——无图隐藏整条时停用它，
        // 有图时恢复；不存引用就无法在隐藏态停用（同 statusRow 先例）。
        let imageStripHeight = imageScrollView.heightAnchor.constraint(equalToConstant: 96)
        imageStripHeightConstraint = imageStripHeight
        NSLayoutConstraint.activate([
            // C11：条高 96 = 单项 84 + 下 padding 12（顶 0）。
            imageStripHeight,
            imageStackView.topAnchor.constraint(equalTo: imageScrollView.contentLayoutGuide.topAnchor),
            imageStackView.bottomAnchor.constraint(equalTo: imageScrollView.contentLayoutGuide.bottomAnchor, constant: -12),
            imageStackView.leadingAnchor.constraint(equalTo: imageScrollView.contentLayoutGuide.leadingAnchor),
            imageStackView.trailingAnchor.constraint(equalTo: imageScrollView.contentLayoutGuide.trailingAnchor),
        ])
        refreshImageStripVisibility()
        // 图片条无图时隐藏，写死的 4pt 间距照算；藏起来归 0（refreshImageStripVisibility 内已同步写，此处同口径）。
        contentStack.setCustomSpacing(imageScrollView.isHidden ? 0 : 4, after: imageScrollView)
    }

    // MARK: - 视频日记（单段，最长 60 秒，Plus 权益）

    /// 视频行：图片条之后、内容栈内（无视频时隐藏、不占位）。
    /// 行内：封面缩略图＋时长＋状态文案＋重试／移除；上传中亮转圈，
    /// 失败亮红字重试（仿图片条失败态）。
    private func buildVideoRow() {
        videoRowView.axis = .horizontal
        videoRowView.spacing = BearySpace.sm
        videoRowView.alignment = .center
        videoRowView.translatesAutoresizingMaskIntoConstraints = false
        videoRowView.isHidden = true
        contentStack.addArrangedSubview(videoRowView)
    }

    /// 视频行显隐：有视频项才显示；行高由内容撑起，不另钉高约束。
    private func refreshVideoRowVisibility() {
        let shouldShow = videoItem != nil
        guard videoRowView.isHidden == shouldShow else { return }
        videoRowView.isHidden = !shouldShow
        updateTextViewHeight()
        updatePreferredContentSize()
    }

    /// 视频钮：先过 Plus 门（非 Plus 进 Plus 页，走 BearyPlusGate 唯一
    /// 入口），再出 action sheet「拍摄／从相册选择」。单段口径：已有
    /// 视频时不再接第二段（toast 说明，不静默替换）。
    @objc private func didTapAddVideo() {
        if isPublishing {
            showToast(message: NSLocalizedString(isEditMode ? "composer.video.save_in_progress" : "composer.video.publish_in_progress", comment: ""))
            return
        }
        if videoItem != nil {
            showToast(message: NSLocalizedString("composer.video.only_one", comment: ""))
            return
        }
        // 视频日记是 Plus 权益（2026-11-26 Li 令）。1.0 上线期默认非 Plus，
        // 点按只弹 coming-soon toast；Plus 上线后进 Plus 页。
        guard BearyPlusGate.requirePlus(user: SessionManager.shared.currentUser, in: view, fallback: { [weak self] in
            self?.presentPlusPage()
        }) else { return }
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: NSLocalizedString("composer.video.shoot", comment: ""), style: .default) { [weak self] _ in
            self?.presentVideoCameraPicker()
        })
        sheet.addAction(UIAlertAction(title: NSLocalizedString("composer.video.choose", comment: ""), style: .default) { [weak self] _ in
            self?.presentVideoLibraryPicker()
        })
        sheet.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = videoToolButton
            popover.sourceRect = videoToolButton.bounds
        }
        present(sheet, animated: BearyMotion.animated(true))
    }

    /// 拍摄：系统拍摄器（sourceType .camera，mediaTypes 只收 mov，
    /// videoMaximumDuration=60）。原图路用最高画质录制（4K HDR 原样进
    /// 文件，之后直通不重编码）；压缩路沿用 medium（720p 压完用不上更高源）。
    /// 麦克风权限见 Info.plist NSMicrophoneUsageDescription（有声视频拍摄用）。
    private func presentVideoCameraPicker() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            showToast(message: NSLocalizedString("composer.video.no_camera", comment: ""))
            return
        }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.movie.identifier]
        picker.videoMaximumDuration = BearyVideoDiary.maxDuration
        picker.videoQuality = wantsOriginalVideo ? .typeHigh : .typeMedium
        picker.allowsEditing = false
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    /// 相册：PHPicker 只收视频、单选（仿 didTapAddImage 的 picker 分流，
    /// 回调走 videoPickerActive 分支）。
    private func presentVideoLibraryPicker() {
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .videos
        config.selection = .ordered
        videoPickerActive = true
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: BearyMotion.animated(true))
        guard let url = info[.mediaURL] as? URL else { return }
        handleVideoFile(url: url)
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: BearyMotion.animated(true))
    }

    /// 相册视频回调：loadFileRepresentation 取文件（给的是临时文件，
    /// 先拷一份到自有 tmp 再处理，防回调后被清）。
    private func handleVideoPickerResults(picker: PHPickerViewController, results: [PHPickerResult]) {
        picker.dismiss(animated: BearyMotion.animated(true))
        guard let result = results.first else { return }
        let provider = result.itemProvider
        guard provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) else {
            showToast(message: NSLocalizedString("composer.video.unsupported_format", comment: ""))
            return
        }
        provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { [weak self] url, error in
            guard let self = self else { return }
            guard let url = url, error == nil else {
                DispatchQueue.main.async {
                    self.showToast(message: NSLocalizedString("composer.video.read_failed", comment: ""))
                }
                return
            }
            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("beary-video-pick-\(UUID().uuidString).mov")
            do {
                try FileManager.default.copyItem(at: url, to: tmpURL)
            } catch {
                DispatchQueue.main.async {
                    self.showToast(message: NSLocalizedString("composer.video.read_failed", comment: ""))
                }
                return
            }
            DispatchQueue.main.async { self.handleVideoFile(url: tmpURL) }
        }
    }

    /// 本次选视频是否走原图路：设置选原图且当前仍是 Plus（Plus 过期兜底：
    /// 静默按压缩走，不改设置值，与照片原图同款口径，见 startUpload；
    /// 非 Plus 进不到这里——视频钮本身已过 Plus 门，设置行另有原图提示）。
    private var wantsOriginalVideo: Bool {
        BearyUploadQuality.current == .original
            && BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
    }

    /// 接一段视频文件：原图路（Plus＋设置选原图）先直通、不重编码，
    /// 超 100MB 或直通失败回落 720p 压缩路并 toast；其余一律压缩到
    /// 720p H.264 mp4＋首帧封面（后台做，主线程只收结果）；超 60 秒／
    /// 非 HEVC/H.264／无视频轨等失败直接 toast，不静默截断或转码。
    /// 源 tmp 文件处理完即删。
    private func handleVideoFile(url: URL) {
        guard videoItem == nil else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard wantsOriginalVideo else {
            compressPickedVideo(url: url)
            return
        }
        BearyVideoDiary.prepareOriginal(sourceURL: url) { [weak self] result in
            guard let self = self else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            switch result {
            case .failure(let error):
                switch error {
                case .prepareFailed, .posterFailed:
                    // 直通失败不丢视频：回落 720p 压缩路并告诉用户。
                    self.showToast(message: NSLocalizedString("composer.video.original_failed", comment: ""))
                    self.compressPickedVideo(url: url)
                default:
                    try? FileManager.default.removeItem(at: url)
                    self.showToast(message: self.videoErrorMessage(error))
                }
            case .success(let original):
                if original.fileSize > BearyVideoDiary.maxOriginalBytes {
                    // 超 100MB 不传原图：回落 720p 压缩路并告诉用户。
                    try? FileManager.default.removeItem(at: original.fileURL)
                    self.showToast(message: NSLocalizedString("composer.video.original_too_large", comment: ""))
                    self.compressPickedVideo(url: url)
                } else {
                    self.finishPickedOriginalVideo(original: original, sourceURL: url)
                }
            }
        }
    }

    /// 压缩路（原 handleVideoFile 本体）：压缩到 720p H.264 mp4＋首帧封面；
    /// 源 tmp 文件处理完即删。
    private func compressPickedVideo(url: URL) {
        BearyVideoDiary.compressVideo(sourceURL: url) { [weak self] result in
            guard let self = self else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            defer { try? FileManager.default.removeItem(at: url) }
            switch result {
            case .failure(let error):
                self.showToast(message: self.videoErrorMessage(error))
            case .success(let compressed):
                self.finishPickedVideo(compressed: compressed)
            }
        }
    }

    /// 压缩产物落盘（草稿图片目录，见 BearyDraftImageStore.saveDiaryVideo）
    /// 后建视频项、起上传；落盘失败按保存失败处理。
    private func finishPickedVideo(compressed: BearyCompressedVideo) {
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        guard let mp4Data = try? Data(contentsOf: compressed.fileURL), !mp4Data.isEmpty,
              let saved = BearyDraftImageStore.saveDiaryVideo(data: mp4Data, posterData: compressed.posterData, forAccount: accountId),
              let posterImage = UIImage(data: compressed.posterData) else {
            try? FileManager.default.removeItem(at: compressed.fileURL)
            showToast(message: NSLocalizedString("composer.video.save_failed", comment: ""))
            return
        }
        try? FileManager.default.removeItem(at: compressed.fileURL)
        let item = createVideoItem(
            duration: Int(compressed.duration.rounded()), width: compressed.width, height: compressed.height,
            posterImage: posterImage, localFile: saved.videoFile, posterFile: saved.posterFile,
            serverKey: nil, posterKey: nil, uploading: true, failed: false)
        setVideoItem(item)
        startVideoUpload(for: item)
        scheduleDraftSave()
        updatePublishState()
    }

    /// 原图产物落盘（草稿图片目录，整文件拷、不读进内存）后建视频项、
    /// 起分片上传；落盘失败按保存失败处理。直通 tmp 文件与源 tmp 文件
    /// 处理完即删。
    private func finishPickedOriginalVideo(original: BearyOriginalVideo, sourceURL: URL) {
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        defer {
            try? FileManager.default.removeItem(at: original.fileURL)
            try? FileManager.default.removeItem(at: sourceURL)
        }
        guard let saved = BearyDraftImageStore.saveDiaryVideoOriginalFile(sourceURL: original.fileURL, posterData: original.posterData, fileExtension: original.fileExtension, forAccount: accountId),
              let posterImage = UIImage(data: original.posterData) else {
            showToast(message: NSLocalizedString("composer.video.save_failed", comment: ""))
            return
        }
        let item = createVideoItem(
            duration: Int(original.duration.rounded()), width: original.width, height: original.height,
            posterImage: posterImage, localFile: saved.videoFile, posterFile: saved.posterFile,
            serverKey: nil, posterKey: nil, uploading: true, failed: false,
            isOriginal: true, fileSize: original.fileSize, mimeType: original.mimeType)
        setVideoItem(item)
        startVideoUpload(for: item)
        scheduleDraftSave()
        updatePublishState()
    }

    /// 视频错误 → toast 文案（key 见 composer.video.*，agent 拟、非 Li 定版）。
    private func videoErrorMessage(_ error: BearyVideoDiaryError) -> String {
        switch error {
        case .tooLong:
            return NSLocalizedString("composer.video.too_long", comment: "")
        case .unsupportedFormat:
            return NSLocalizedString("composer.video.unsupported_format", comment: "")
        case .noVideoTrack:
            return NSLocalizedString("composer.video.no_video_track", comment: "")
        case .compressFailed:
            return NSLocalizedString("composer.video.compress_failed", comment: "")
        case .posterFailed:
            return NSLocalizedString("composer.video.poster_failed", comment: "")
        case .readFailed:
            return NSLocalizedString("composer.video.read_failed", comment: "")
        case .saveFailed:
            return NSLocalizedString("composer.video.save_failed", comment: "")
        case .prepareFailed:
            return NSLocalizedString("composer.video.original_failed", comment: "")
        }
    }

    /// 建视频项并把行视图装进 videoRowView（封面 96×54＋时长／状态两行
    /// 文案＋转圈＋重试／移除；封面为竖视频时 scaleAspectFill 裁切显示）。
    private func createVideoItem(duration: Int, width: Int, height: Int, posterImage: UIImage?, localFile: String?, posterFile: String?, serverKey: String?, posterKey: String?, uploading: Bool, failed: Bool, isOriginal: Bool = false, uploadId: String? = nil, nextPartIndex: Int = 0, partSize: Int = 0, totalParts: Int = 0, partEtags: [Int: String] = [:], fileSize: Int = 0, mimeType: String? = nil) -> ComposerVideoItem {
        let posterView = UIImageView()
        posterView.translatesAutoresizingMaskIntoConstraints = false
        posterView.contentMode = .scaleAspectFill
        posterView.clipsToBounds = true
        posterView.layer.cornerRadius = BearyCorners.single
        posterView.backgroundColor = BearyColors.surface2
        posterView.image = posterImage
        posterView.isAccessibilityElement = true
        posterView.accessibilityLabel = NSLocalizedString("composer.video.poster", comment: "")
        let durationLabel = UILabel()
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        durationLabel.font = BearyDynamicType.secondaryFont()
        durationLabel.adjustsFontForContentSizeCategory = true
        durationLabel.textColor = BearyColors.ink
        durationLabel.text = BearyVideoDiary.formattedDuration(TimeInterval(duration))
        let statusLabel = UILabel()
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = BearyDynamicType.captionFont()
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = BearyColors.gray
        statusLabel.isHidden = true
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        let retryButton = BearyHit44Button(type: .system)
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.setTitle(NSLocalizedString("composer.video.retry", comment: ""), for: .normal)
        retryButton.setTitleColor(BearyColors.ink, for: .normal)
        retryButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        retryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        retryButton.accessibilityLabel = NSLocalizedString("composer.video.retry", comment: "")
        retryButton.addTarget(self, action: #selector(didTapVideoRetry), for: .touchUpInside)
        retryButton.bearyAddPressFeedback()
        retryButton.isHidden = true
        let removeButton = BearyHit44Button(type: .system)
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        removeButton.setTitle(NSLocalizedString("composer.video.remove", comment: ""), for: .normal)
        removeButton.setTitleColor(BearyColors.ink, for: .normal)
        removeButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        removeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        removeButton.accessibilityLabel = NSLocalizedString("composer.video.remove", comment: "")
        removeButton.addTarget(self, action: #selector(didTapVideoRemove), for: .touchUpInside)
        removeButton.bearyAddPressFeedback()
        let textStack = UIStackView(arrangedSubviews: [durationLabel, statusLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.alignment = .leading
        let item = ComposerVideoItem(
            duration: duration, width: width, height: height,
            localFile: localFile, posterFile: posterFile,
            serverKey: serverKey, posterKey: posterKey,
            uploading: uploading, failed: failed,
            posterView: posterView, durationLabel: durationLabel, statusLabel: statusLabel,
            spinner: spinner, retryButton: retryButton, removeButton: removeButton,
            textStack: textStack)
        item.isOriginal = isOriginal
        item.uploadId = uploadId
        item.nextPartIndex = nextPartIndex
        item.partSize = partSize
        item.totalParts = totalParts
        item.partEtags = partEtags
        item.fileSize = fileSize
        item.mimeType = mimeType
        NSLayoutConstraint.activate([
            posterView.widthAnchor.constraint(equalToConstant: BearyImageStrip.height * 4 / 9),
            posterView.heightAnchor.constraint(equalToConstant: BearyImageStrip.height / 4),
        ])
        return item
    }

    /// 换视频项：旧行视图撤下、新行视图装进 videoRowView；nil 即整行隐藏。
    private func setVideoItem(_ item: ComposerVideoItem?) {
        for view in videoRowView.arrangedSubviews {
            videoRowView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        videoItem = item
        editorEditVersion += 1
        if let item = item {
            videoRowView.addArrangedSubview(item.posterView)
            videoRowView.addArrangedSubview(item.textStack)
            videoRowView.addArrangedSubview(item.spinner)
            videoRowView.addArrangedSubview(item.retryButton)
            videoRowView.addArrangedSubview(item.removeButton)
            if item.uploading {
                markVideoUploading(item)
            } else if item.failed {
                markVideoFailed(item)
            } else {
                markVideoUploaded(item)
            }
        }
        refreshVideoRowVisibility()
    }

    /// 删视频：取消在途上传、删本地 mp4 与封面、行撤下、重存草稿。
    /// 服务端孤 key 残留与图片同款已知可接受项，不调服务端删。
    private func removeVideoItem() {
        guard let item = videoItem else { return }
        // 编辑态移除即记下（setupEditContent 二次回填不再加回原视频）。
        if isEditMode {
            editVideoRemoved = true
        }
        cancelVideoUpload(for: item, abortServerSession: true)
        BearyDraftImageStore.deleteDiaryVideo(videoFile: item.localFile, posterFile: item.posterFile, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
        setVideoItem(nil)
        scheduleDraftSave()
        updatePublishState()
    }

    @objc private func didTapVideoRemove() {
        removeVideoItem()
    }

    /// 视频重试：本地文件还在即重传；文件不在（已被清掉）即移除该项。
    @objc private func didTapVideoRetry() {
        guard let item = videoItem else { return }
        guard item.localFile != nil else {
            removeVideoItem()
            return
        }
        startVideoUpload(for: item)
    }

    /// 视频上传令牌（仿 issueUploadToken）：代次 +1 并绑定当前鉴权账号，
    /// 读盘＋base64 期间删视频作废令牌后不起传。
    private func issueVideoUploadToken(for item: ComposerVideoItem) -> (generation: Int, accountId: Int?) {
        let accountId = BearyAPI.shared.authAccountId
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        item.uploadGeneration += 1
        item.uploadAccountId = accountId
        return (item.uploadGeneration, accountId)
    }

    /// 视频上传：读盘＋base64 走 imagePrepQueue（与图片上传同款后台队列），
    /// 起传门控与回包认领仿 uploadPrepared（令牌代次＋发起账号双校验；
    /// 删视频／切号后过期回包一律丢弃，不回写 key）。
    private func startVideoUpload(for item: ComposerVideoItem) {
        let token = issueVideoUploadToken(for: item)
        let accountId = token.accountId
        markVideoUploading(item)
        updatePublishState()
        if item.isOriginal {
            startOriginalVideoUpload(for: item, token: token)
            return
        }
        imagePrepQueue.async { [weak self, weak item] in
            guard let self = self, let item = item else { return }
            guard let localFile = item.localFile, let posterFile = item.posterFile,
                  let mp4Data = BearyDraftImageStore.diaryVideoData(for: localFile, accountId: accountId),
                  let posterData = BearyDraftImageStore.diaryVideoData(for: posterFile, accountId: accountId),
                  !mp4Data.isEmpty, !posterData.isEmpty else {
                DispatchQueue.main.async {
                    self.markVideoFailed(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                }
                return
            }
            let dataUrl = BearyImagePrep.dataURL(mp4Data, mimeType: "video/mp4")
            let posterUrl = BearyImagePrep.dataURL(posterData)
            self.uploadStateLock.lock()
            guard token.generation == item.uploadGeneration,
                  token.accountId == nil || BearyAPI.shared.authAccountId == token.accountId else {
                self.uploadStateLock.unlock()
                if token.generation == item.uploadGeneration {
                    DispatchQueue.main.async {
                        self.markVideoFailed(item)
                        self.saveDraftNow()
                        self.updatePublishState()
                    }
                }
                return
            }
            let uploadGeneration = token.generation
            item.uploadTask = BearyAPI.shared.uploadVideo(dataUrl: dataUrl, poster: posterUrl, duration: item.duration, width: item.width, height: item.height) { [weak self, weak item] result in
                DispatchQueue.main.async {
                    guard let self = self, let item = item else { return }
                    guard self.videoItem === item, uploadGeneration == item.uploadGeneration else { return }
                    self.uploadStateLock.lock()
                    item.uploadTask = nil
                    self.uploadStateLock.unlock()
                    switch result {
                    case .success(let resp):
                        if let key = resp.key, let posterKey = resp.posterKey {
                            item.serverKey = key
                            item.posterKey = posterKey
                            self.markVideoUploaded(item)
                            self.scheduleDraftSave()
                            self.updatePublishState()
                        } else {
                            self.markVideoFailed(item)
                            self.saveDraftNow()
                            self.updatePublishState()
                        }
                    case .failure(let error):
                        // 存储已满须 toast 明说原因（重试也一定失败），其余
                        // 失败只留视频行失败态、不弹全局框（见 markVideoFailed）。
                        if error.isStorageQuotaExceeded {
                            self.showToast(message: NSLocalizedString("server_error.storage_quota_exceeded", comment: ""))
                        }
                        self.markVideoFailed(item)
                        self.saveDraftNow()
                        self.updatePublishState()
                    }
                }
            }
            self.uploadStateLock.unlock()
        }
    }

    /// 原图分片上传：按片流式读盘、不整文件进内存；每确认一片即把续传态
    /// 写回草稿（杀 App 后从下一片续传，etag 一起带回）；取消／切号由代次
    /// 门控（见 startVideoUpload 的令牌口径）。分片会话不存在时报
    /// unavailable，按失败态留行重试，不静默降级 720p。
    private func startOriginalVideoUpload(for item: ComposerVideoItem, token: (generation: Int, accountId: Int?)) {
        guard let localFile = item.localFile, let posterFile = item.posterFile,
              let mimeType = item.mimeType, item.fileSize > 0 else {
            markVideoFailed(item)
            saveDraftNow()
            updatePublishState()
            return
        }
        let accountId = token.accountId
        guard let fileURL = BearyDraftImageStore.diaryVideoFileURL(for: localFile, accountId: accountId),
              let posterData = BearyDraftImageStore.diaryVideoData(for: posterFile, accountId: accountId),
              !posterData.isEmpty else {
            markVideoFailed(item)
            saveDraftNow()
            updatePublishState()
            return
        }
        let resume = BearyVideoChunkedUpload.ResumeState(
            uploadId: item.uploadId, nextPartIndex: item.nextPartIndex,
            partSize: item.partSize, totalParts: item.totalParts,
            etags: item.partEtags)
        BearyVideoChunkedUpload.upload(
            fileURL: fileURL, mimeType: mimeType, duration: item.duration,
            width: item.width, height: item.height, fileSize: item.fileSize,
            posterData: posterData, resume: resume,
            progress: { [weak self, weak item] sent, total in
                guard let self = self, let item = item else { return }
                DispatchQueue.main.async {
                    guard self.videoItem === item else { return }
                    let percent = total > 0 ? Int((Double(sent) / Double(total) * 100).rounded()) : 0
                    item.statusLabel.text = String(format: NSLocalizedString("composer.video.uploading_percent", comment: ""), percent)
                }
            },
            onResumeState: { [weak self, weak item] state in
                guard let self = self, let item = item else { return }
                // 续传态写回走主线程（scheduleDraftSave 用 Timer）；
                // 防抖保存若没赶上杀 App，至多重发几片（片上传幂等）。
                DispatchQueue.main.async {
                    guard self.videoItem === item else { return }
                    item.uploadId = state.uploadId
                    item.nextPartIndex = state.nextPartIndex
                    item.partSize = state.partSize
                    item.totalParts = state.totalParts
                    item.partEtags = state.etags
                    self.scheduleDraftSave()
                }
            },
            onTask: { [weak self, weak item] task in
                guard let self = self, let item = item else { return }
                self.uploadStateLock.lock()
                item.uploadTask = task
                self.uploadStateLock.unlock()
            },
            isCancelled: { [weak self, weak item] in
                guard let self = self, let item = item else { return true }
                self.uploadStateLock.lock()
                defer { self.uploadStateLock.unlock() }
                return token.generation != item.uploadGeneration
            },
            completion: { [weak self, weak item] result in
                guard let self = self, let item = item else { return }
                guard self.videoItem === item, token.generation == item.uploadGeneration else { return }
                self.uploadStateLock.lock()
                item.uploadTask = nil
                self.uploadStateLock.unlock()
                switch result {
                case .success(let resp):
                    item.serverKey = resp.key
                    item.posterKey = resp.posterKey
                    self.markVideoUploaded(item)
                    self.scheduleDraftSave()
                    self.updatePublishState()
                case .failure(let error):
                    if case .unavailable = error {
                        self.showToast(message: NSLocalizedString("composer.video.original_unavailable", comment: ""))
                    } else if case .network(let apiError) = error, apiError.isStorageQuotaExceeded {
                        // 存储已满须 toast 明说原因（重试也一定失败），其余
                        // 失败只留视频行失败态（见 markVideoFailed）。
                        self.showToast(message: NSLocalizedString("server_error.storage_quota_exceeded", comment: ""))
                    }
                    self.markVideoFailed(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                }
            })
    }

    /// 取消在途视频上传：cancel 任务＋代次 +1（迟到回包由代次守卫丢弃）
    /// ＋清任务句柄与发起账号（与 cancelUpload 同款口径）。
    /// abortServerSession=true 时同时调服务端 abort 清掉分片会话
    /// （只用于视频真的不要了：删视频行、或换片后旧会话已无主；
    /// 切篇／重置时不 abort——草稿仍留着续传态，回来还能续传，
    /// 服务端 7 天未完成自动清理）。
    private func cancelVideoUpload(for item: ComposerVideoItem, abortServerSession: Bool = false) {
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        item.uploadTask?.cancel()
        item.uploadTask = nil
        item.uploadGeneration += 1
        item.uploadAccountId = nil
        if abortServerSession, item.isOriginal, let uploadId = item.uploadId,
           !uploadId.isEmpty, item.serverKey == nil {
            BearyVideoChunkedUpload.abort(uploadId: uploadId)
        }
    }

    private func markVideoUploading(_ item: ComposerVideoItem) {
        item.uploading = true
        item.failed = false
        item.statusLabel.text = NSLocalizedString("composer.video.uploading", comment: "")
        item.statusLabel.isHidden = false
        item.spinner.startAnimating()
        item.retryButton.isHidden = true
    }

    private func markVideoUploaded(_ item: ComposerVideoItem) {
        item.uploading = false
        item.failed = false
        item.statusLabel.text = nil
        item.statusLabel.isHidden = true
        item.spinner.stopAnimating()
        item.retryButton.isHidden = true
    }

    private func markVideoFailed(_ item: ComposerVideoItem) {
        item.uploading = false
        item.failed = true
        item.statusLabel.text = NSLocalizedString("composer.video.upload_failed", comment: "")
        item.statusLabel.isHidden = false
        item.spinner.stopAnimating()
        item.retryButton.isHidden = false
    }

    /// 发布门（仿 hasFailedImage 口径）：有失败视频时拦截不发。
    private func hasFailedVideo() -> Bool {
        return videoItem?.failed == true
    }

    /// 发布门：视频上传中时拦截不发（视频不走发布中心后台上传，
    /// 须等传完再发；图片上传中仍可发、由发布中心后台续传）。
    private func hasVideoUploading() -> Bool {
        return videoItem?.uploading == true
    }

    /// 已上传完的视频载荷（供新建快照／编辑 PUT）；上传中／失败／无视频
    /// 时为 nil（调用方按无视频处理，发布门已先拦住上传中／失败态）。
    private func uploadedVideo() -> EntryVideo? {
        guard let item = videoItem, !item.failed, !item.uploading,
              let key = item.serverKey, let posterKey = item.posterKey else { return nil }
        return EntryVideo(key: key, posterKey: posterKey, duration: item.duration)
    }

    /// 视频本地文件名（发布成功后随草稿一起清，见 PublishSnapshot.videoLocalFiles）。
    private func videoLocalFiles() -> [String] {
        guard let item = videoItem else { return [] }
        return [item.localFile, item.posterFile].compactMap { $0 }
    }

    /// 草稿视频恢复：有 serverKey 即已传、有 localFile 即待传（恢复后
    /// 自动续传）；本地文件不在时按失败态留行，点重试可重选，不静默丢视频。
    /// 封面不在时：已上传项凭服务端 poster_key 走远程封面；待传项无封面
    /// 即丢（本地文件已不在，无法续传）。
    private func restoreVideoItem(from draftVideo: BearyDraftVideoItem, accountId: Int?) {
        // 旧项先取消在途上传（其回包由 videoItem 身份守卫丢弃，不回写新项）。
        // 旧会话只在与新草稿不是同一个上传时 abort——同 uploadId 时新项
        // 还要凭它续传，abort 会把续传路断掉。
        if let old = videoItem {
            cancelVideoUpload(for: old, abortServerSession: old.uploadId != draftVideo.uploadId)
        }
        guard let duration = draftVideo.duration else { return }
        let posterImage: UIImage?
        if let posterFile = draftVideo.posterFile {
            posterImage = BearyDraftImageStore.diaryVideoPosterImage(for: posterFile, accountId: accountId)
        } else {
            posterImage = nil
        }
        guard let posterImage = posterImage else {
            if draftVideo.serverKey != nil, let posterKey = draftVideo.posterKey {
                let item = createVideoItem(duration: duration, width: draftVideo.width ?? 0, height: draftVideo.height ?? 0, posterImage: nil, localFile: nil, posterFile: nil, serverKey: draftVideo.serverKey, posterKey: posterKey, uploading: false, failed: false)
                setVideoItem(item)
                if let url = BearyImageURLs.imageURL(key: posterKey, thumb: false) {
                    item.posterView.bearySetImage(url: url, placeholder: nil)
                }
            }
            return
        }
        let width = draftVideo.width ?? posterImage.cgImage?.width ?? 0
        let height = draftVideo.height ?? posterImage.cgImage?.height ?? 0
        let item = createVideoItem(duration: duration, width: width, height: height, posterImage: posterImage, localFile: draftVideo.localFile, posterFile: draftVideo.posterFile, serverKey: draftVideo.serverKey, posterKey: draftVideo.posterKey, uploading: false, failed: false,
            isOriginal: draftVideo.isOriginal, uploadId: draftVideo.uploadId, nextPartIndex: draftVideo.nextPartIndex, partSize: draftVideo.partSize, totalParts: draftVideo.totalParts, partEtags: draftVideo.partEtags, fileSize: draftVideo.fileSize ?? 0, mimeType: draftVideo.mimeType)
        setVideoItem(item)
        if draftVideo.serverKey != nil {
            markVideoUploaded(item)
        } else if draftVideo.state == .failed || draftVideo.localFile == nil {
            markVideoFailed(item)
        } else {
            startVideoUpload(for: item)
        }
    }

    /// 编辑回填视频：原篇有 video_key 即建已上传项（封面走服务端
    /// poster_url／poster_key 远程图）；无视频时不行（调用方先清旧项）。
    private func fillVideoItemFromEntry(_ entry: Entry) {
        guard let key = entry.videoKey, let posterKey = entry.videoPosterKey,
              let duration = entry.videoDuration else { return }
        let item = createVideoItem(duration: duration, width: 0, height: 0, posterImage: nil, localFile: nil, posterFile: nil, serverKey: key, posterKey: posterKey, uploading: false, failed: false)
        setVideoItem(item)
        let posterURL: URL?
        if let urlString = entry.videoPosterUrl, let url = URL(string: urlString) {
            posterURL = url
        } else {
            posterURL = BearyImageURLs.imageURL(key: posterKey, thumb: false)
        }
        item.posterView.bearySetImage(url: posterURL, placeholder: nil)
    }

    /// 图片条显隐：有图才显示（网页 img-preview 空时 display:none）。
    /// 第二轮增量审计第 6 项：96 必需高随显隐启停——隐藏时停用，否则隐藏的
    /// arranged 子项仍被自身必需高撑住、与 stack 的隐藏折叠冲突（UISV-hiding）。
    private func refreshImageStripVisibility() {
        let shouldShow = !imageItems.isEmpty
        // 藏起来的条不占间距（同 refreshQuoteSection 口径）：有图留 4，无图归 0；
        // 放函数头、无条件写，动画中途的早返也不留旧间距。
        contentStack.setCustomSpacing(shouldShow ? 4 : 0, after: imageScrollView)
        let heightActive = imageStripHeightConstraint?.isActive ?? false
        // 减弱动效开启时不做动画，直接落到终态。
        let duration = UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal
        if shouldShow {
            // 已显示或正在显示中：不重复开动画。
            guard imageScrollView.isHidden || !heightActive else { return }
            // 先取消隐藏再长高：若先启 96 高再取消隐藏，stack 的隐藏折叠会
            // 把正文先顶下去、图片条后出现，顺序反了。
            imageScrollView.isHidden = false
            UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState], animations: {
                self.imageStripHeightConstraint?.isActive = true
                self.view.layoutIfNeeded()
            })
        } else {
            // 已隐藏或正在隐藏中：不重复开动画。
            guard !imageScrollView.isHidden && heightActive else { return }
            // 先缩高度、动画走完再隐藏：若先 isHidden = true，stack 的
            // UISV-hiding 会立即把整条折掉，正文先跳、动画后跑，顺序反了。
            UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState], animations: {
                self.imageStripHeightConstraint?.isActive = false
                self.view.layoutIfNeeded()
            }, completion: { _ in
                // 完成时若中途又加了图，不藏。
                if self.imageItems.isEmpty {
                    self.imageScrollView.isHidden = true
                }
            })
        }
        // 图片条显隐改内容栈高（96 高约束启停）：正文高滞留则底部留空；
        // 插图/删图/撤销恢复都走本函数，一处重算全覆盖（insert/remove 两处另有直调）。
        updateTextViewHeight()
    }

    // MARK: - 工具栏（C1：左 [图片][引用][定位][@][标签][表情]、右 [字数圆环]；
    // 草稿 pill 已随编辑器改版（2026-10-29）移到顶栏发布钮左边，不再在此处；
    // 容器贴键盘上方、不在内容栈里，见 buildLayout；本函数只布容器内部，
    // 分隔线 + 工具行约束不变，工具行左右仍与内容栈边距同宽 16）

    /// 工具栏图标钮五件套（图 → 无障碍名 → 墨色 → 点按 → 按压反馈），7 钮共用；
    /// 图标由调用方按各自取图口径解好传入（定位钮走 BearyLocationIcon，其余走 BearyIconImages）。
    private func configureToolButton(button: UIButton, icon: UIImage?, label: String, action: Selector) {
        button.setImage(icon, for: .normal)
        button.accessibilityLabel = label
        button.tintColor = BearyColors.ink
        button.addTarget(self, action: action, for: .touchUpInside)
        button.bearyAddPressFeedback()
    }

    private func buildToolbarRow() {
        toolbarSeparator.backgroundColor = BearyColors.line
        let toolRow = UIStackView()
        toolRow.axis = .horizontal
        // 第 7 轮属实项 4：七个工具钮均为 24 视觉 + BearyHit44Button（每侧向外扩 10 至 44 热区），
        // 工具间中心距须 ≥44 才零重叠。原间距 16 → 中心距 24+16=40、重叠 44+44−40=4pt，
        // 重叠带按 hitTest 顺序归后一个钮。现间距 20 → 中心距 24+20=44、重叠 44+44−44=0。
        // 只动本行间距：视觉仍 24、Hit44 定义不动、不改全局样式 token、不收进菜单。
        // 109 的 16 是为挤草稿文案微收的旧值；窄屏文案保全改由 applyDraftStatusToolbarFit
        // 只切文案显隐；D4：间距只在 20 装不下容器时自适应收窄（下限 12），
        // cap 随间距同步收，故不重现热区重叠。
        toolRow.spacing = 20
        toolRow.alignment = .center
        // P1-26：工具栏图标钮按功能命名（图标本身无文字，VoiceOver 否则无读法）。
        // D-G7：网页 .icon-btn 默认墨色（editor-tools 的 .nb 灰规则不适用这三个钮），工具钮灰改墨。
        configureToolButton(button: imageToolButton, icon: BearyIconImages.image(named: "icon_image", pointSize: 24), label: NSLocalizedString("timeline.composer.add_image", comment: ""), action: #selector(didTapAddImage))
        // 视频日记：图片钮后第 2 位（icon_video 在官方手绘包内已有），
        // 与图片钮同款 24pt＋Hit44＋按压反馈；点按先过 Plus 门（见 didTapAddVideo）。
        configureToolButton(button: videoToolButton, icon: BearyIconImages.image(named: "icon_video", pointSize: 24), label: NSLocalizedString("composer.video.add", comment: ""), action: #selector(didTapAddVideo))
        // 左组顺序：图片 → 视频 → 引用 → 定位 → @ → 标签 → 表情（2026-11-27 Li 定：工具栏按内容顺序排，表情无对应内容区、放最后；天气钮已删，天气自动显示在底部元信息行）。
        configureToolButton(button: locationToolButton, icon: BearyLocationIcon.image(pointSize: 24), label: NSLocalizedString("timeline.composer.add_location", comment: ""), action: #selector(didTapLocationTool))
        configureToolButton(button: emoteToolButton, icon: BearyIconImages.image(named: "icon_mood", pointSize: 24), label: NSLocalizedString("emote_picker.composer_title", comment: ""), action: #selector(didTapEmoteTool))
        configureToolButton(button: recipientToolButton, icon: BearyIconImages.image(named: "icon_at", pointSize: 24), label: NSLocalizedString("timeline.composer.mention", comment: ""), action: #selector(didTapRecipientTool))
        configureToolButton(button: quoteToolButton, icon: BearyIconImages.image(named: "icon_quote", pointSize: 24), label: NSLocalizedString("timeline.composer.quote", comment: ""), action: #selector(didTapQuoteTool))
        configureToolButton(button: tagToolButton, icon: BearyIconImages.image(named: "icon_tag", pointSize: 24), label: NSLocalizedString("timeline.composer.add_tag", comment: ""), action: #selector(didTapTagTool))
        toolbarContainer.translatesAutoresizingMaskIntoConstraints = false
        toolbarSeparator.translatesAutoresizingMaskIntoConstraints = false
        toolRow.translatesAutoresizingMaskIntoConstraints = false
        for button in [imageToolButton, videoToolButton, quoteToolButton, locationToolButton, recipientToolButton, tagToolButton, emoteToolButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        // 容器已由 buildLayout 加到 view 顶栏下方（固定），这里不再进内容栈。
        toolbarContainer.addSubview(toolbarSeparator)
        // 窄屏 5 项之 3：草稿状态独立行（工具栏上方、工具行之上）：文案＋重试钮，
        // 平时隐藏＋0 高（见 setDraftStatusBannerVisible）；任务2 改为补位行——
        // 只在工具行文案放不下（窄屏）时补全文案、level 0 时另带重试钮，
        // 工具行能放下文案时本行不重复文案（见 applyDraftStatusToolbarFit）。
        // 文案与 draftStatusLabel 同源（见 updateDraftStatusLabel），重试只重跑
        // saveDraftNow（见 didTapDraftStatusRetry），不另起保存语义；重试钮只在
        // 写盘失败（level 0）时显示，图片未保存（level 1）时隐藏（见
        // applyDraftStatusToolbarFit，P1-8：重跑保存救不回图，失败图点图片重试）。
        draftStatusBanner.axis = .horizontal
        draftStatusBanner.spacing = 8
        draftStatusBanner.alignment = .center
        draftStatusBanner.translatesAutoresizingMaskIntoConstraints = false
        // P2-12：说明行跟随系统字号（captionFont = 12 regular scaled，规范 §11），
        // 宽度不足时换行、不截尾；横向抗压降到 749（与 draftStatusLabel 同款），
        // 大字号下说明先让宽换行、重试钮（required）另排保全——两者同为 required
        // 时超宽无解、系统任意破一条。横幅高约束显示时即停用（见
        // setDraftStatusBannerVisible），换行可长高。
        draftStatusBannerLabel.font = BearyDynamicType.captionFont()
        draftStatusBannerLabel.adjustsFontForContentSizeCategory = true
        draftStatusBannerLabel.numberOfLines = 0
        draftStatusBannerLabel.lineBreakMode = .byWordWrapping
        draftStatusBannerLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        draftStatusRetryButton.setTitle("重试", for: .normal)
        draftStatusRetryButton.setTitleColor(BearyColors.ink, for: .normal)
        // P2-12：重试钮 13 semibold 跟随系统字号（原字号为默认基准）。
        draftStatusRetryButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
        draftStatusRetryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        draftStatusRetryButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        draftStatusRetryButton.accessibilityLabel = "重试保存草稿"
        draftStatusRetryButton.addTarget(self, action: #selector(didTapDraftStatusRetry), for: .touchUpInside)
        draftStatusRetryButton.bearyAddPressFeedback()
        draftStatusRetryButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        draftStatusBanner.addArrangedSubview(draftStatusBannerLabel)
        draftStatusBanner.addArrangedSubview(UIView())
        draftStatusBanner.addArrangedSubview(draftStatusRetryButton)
        draftStatusBanner.isHidden = true
        toolbarContainer.addSubview(draftStatusBanner)
        toolbarContainer.addSubview(toolRow)
        toolRow.addArrangedSubview(imageToolButton)
        toolRow.addArrangedSubview(videoToolButton)
        toolRow.addArrangedSubview(quoteToolButton)
        toolRow.addArrangedSubview(locationToolButton)
        toolRow.addArrangedSubview(recipientToolButton)
        toolRow.addArrangedSubview(tagToolButton)
        toolRow.addArrangedSubview(emoteToolButton)
        // v6-5：字数圆环并进左侧图标组——不再被 spacer 顶到右端；圆环本身不是按钮，
        // 与表情钮之间无热区重叠问题，故表情→圆环用自定义间距 8（见下方 setCustomSpacing），
        // 不占 toolRow.spacing 的 20；数字已隐藏，只留圆环。
        // v6-6：正文区草稿保存文案组（draftStatusGroup，图标＋文案＋级别逻辑全在 buildStatusRow/
        // updateDraftStatusLabel）挪到工具栏右端（spacer 之后）；109：已保存态文案优先保全、
        // 320 宽兜底只留对勾（见 applyDraftStatusToolbarFit），不再先截断。组本身在 buildStatusRow
        // 里才配好轴向与子项，此处只定它在工具栏里的位置。
        charGroupStack.axis = .horizontal
        charGroupStack.spacing = 6
        charGroupStack.alignment = .center
        charGroupStack.translatesAutoresizingMaskIntoConstraints = false
        charRingView.translatesAutoresizingMaskIntoConstraints = false
        charCountLabel.translatesAutoresizingMaskIntoConstraints = false
        charCountLabel.isHidden = true  // 数字平时隐藏，只留圆环（超限时 updateCountLabel 显红字计数，见该函数）。
        charGroupStack.addArrangedSubview(charRingView)
        charGroupStack.addArrangedSubview(charCountLabel)
        toolRow.addArrangedSubview(charGroupStack)
        let spacer = UIView()
        toolRow.addArrangedSubview(spacer)
        toolRow.addArrangedSubview(draftStatusGroup)
        // 第 7 轮属实项 4：只有 6 段工具钮之间的间距参与热区重叠，正常为 20（toolRow.spacing）。
        // 其余 3 段不夹两个热区，可收窄以保窄屏装得下，spacer 本身吸 slack：
        // 表情→圆环 8（圆环不可点），圆环→spacer 0、spacer→草稿组 0。
        // 按此算：320 宽容器 288 时只留对勾态、字数未超限总宽 = 7×24 + 6×20 + 8 + 18 + 15 = 329 > 288，
        // 间距自适应收到约 13.2 装下；字数超限（圆环组约 59）时只留对勾也约 322 > 288，
        // 草稿状态改走独立行（见 applyDraftStatusToolbarFit）。
        toolRow.setCustomSpacing(8, after: emoteToolButton)
        toolRow.setCustomSpacing(0, after: charGroupStack)
        toolRow.setCustomSpacing(0, after: spacer)
        toolbarToolRow = toolRow
        // U3：初始间距 20 同步七钮横向热区 cap（= 间距 / 2 = 10，相邻热区相接不叠）。
        setToolbarToolRowSpacing(toolRow.spacing, in: toolRow)
        // 窄屏 5 项之 3：工具行顶锚两档——独立行隐藏时锚分隔线（原 12 间距），
        // 独立行显示时锚独立行底（8 间距）；两档互斥切换，见
        // setDraftStatusBannerVisible（只在显隐翻转时切换，不成布局环）。
        let toolRowTopToSeparator = toolRow.topAnchor.constraint(equalTo: toolbarSeparator.bottomAnchor, constant: 12)
        toolRowTopToSeparator.isActive = true
        toolbarToolRowTopToSeparatorConstraint = toolRowTopToSeparator
        toolbarToolRowTopToBannerConstraint = toolRow.topAnchor.constraint(equalTo: draftStatusBanner.bottomAnchor, constant: 8)
        let bannerHeight = draftStatusBanner.heightAnchor.constraint(equalToConstant: 0)
        bannerHeight.isActive = true
        draftStatusBannerHeightConstraint = bannerHeight
        NSLayoutConstraint.activate([
            toolbarSeparator.topAnchor.constraint(equalTo: toolbarContainer.topAnchor),
            toolbarSeparator.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            toolbarSeparator.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            toolbarSeparator.heightAnchor.constraint(equalToConstant: 0.5),
            draftStatusBanner.topAnchor.constraint(equalTo: toolbarSeparator.bottomAnchor, constant: 8),
            draftStatusBanner.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            draftStatusBanner.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            toolRow.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            toolRow.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            toolRow.bottomAnchor.constraint(equalTo: toolbarContainer.bottomAnchor, constant: -6),
            // 审计三轮第 1 项：工具行高至少 44——此前行高由 24pt 钮撑着只有 24，
            // Hit44 向外扩的 10pt 超出栈边界、命中测试到不了；行高 44 后扩区全在行内，
            // 图标仍 24；第 7 轮属实项 4：工具间距 16→20（见 buildToolbarRow 开头），
            // 窄屏保全逻辑（applyDraftStatusToolbarFit）只切文案显隐，间距只在装不下时自适应收窄（见 D4）。
            toolRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        // 编辑模式：无草稿流，但 pill 可见（DF-3：网页 openDraftBox 在 editingId 时
        // 直接 return，pill 可见但点开无动作；didTapDraftBox 编辑态已直接 return，
        // 故这里不再隐藏 pill）；引用钮保留（C6：编辑模式引用可改可删）。
        // 工具栏已不在内容栈里，不再设栈间距（旧 setCustomSpacing 已删）。
    }

    /// 审计第 25 项：草稿钮已是纯图标（v6-3），计数不再画在钮上，真实计数
    /// 只在草稿箱内可见、由草稿箱自己读取——编辑器侧不再为 pill 读整库：
    /// updateDraftPillCount（ioQueue 整库读 + loadAll().count）与
    /// setDraftPillCount（参数已不使用、只调宽度刷新）整段删除，
    /// 各调用点直接刷固定按钮规格。草稿保存/读取语义本身一字不动；
    /// saveDraftNow 回读循环仍保留——它用于确认本篇是否落盘成功，
    /// 不是 pill 计数（见该处注释）。
    /// 草稿钮显式宽度（v6 纯图标版）：固定 44，与图标热区一致；旧“按标题算宽”
    /// 口径随文字 pill 一并作废（标题算宽曾把 pill 压成“...”的历史教训不再适用）。
    private func refreshDraftPillWidth() {
        draftPillWidthConstraint?.constant = 44
    }

    /// C1：引用唯一入口（工具栏引用钮）开关 qp-mode 面板（C6：编辑模式也可改引用，不再早退）。
    @objc private func didTapQuoteTool() {
        // P1-14：冻结之外的第二道守卫（按钮禁用本已拦点按，防其他调用路径）。
        if isPublishing {
            showToast(message: isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing)
            return
        }
        setQuotePanelOpen(!quotePanelOpen)
    }

    /// 标签完整版（2026-11-18）：工具栏 # 钮——弹标签选择器（可挑旧标签、可新建）；
    /// 确定后把选中列记进 selectedTags 并刷新标签 chips 行。
    @objc private func didTapTagTool() {
        BearyTagPicker.show(from: self, selected: selectedTags) { [weak self] tags in
            guard let self = self else { return }
            self.selectedTags = tags
            self.refreshTagsRow()
            self.updatePublishState()
        }
    }

    /// 标签完整版（2026-11-18）：标签 chips 行刷新。无标签时整行隐藏、不占位；
    /// 有标签时每枚 chip 显示“#标签 ×”，点按移除该标签（不弹选择器）。
    private func refreshTagsRow() {
        for view in tagsStackView.arrangedSubviews {
            tagsStackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard !selectedTags.isEmpty else {
            tagsScrollView.isHidden = true
            contentStack.setCustomSpacing(0, after: tagsScrollView)
            // 标签行塌掉改内容栈高，正文高滞留则底部留空（同 refreshQuoteSection）。
            updateTextViewHeight()
            updatePreferredContentSize()
            return
        }
        for (index, tag) in selectedTags.enumerated() {
            let chip = BearyTagChip.make(
                tag: tag,
                cornerRadius: 999,
                contentInsets: UIEdgeInsets(top: 7, left: 12, bottom: 7, right: 12), // beary-lint: allow
                titleSuffix: " ×",
                target: self,
                action: #selector(didTapTagChip(_:)),
                makeButton: { BearyHit44Button(type: .system) }
            )
            chip.titleLabel?.numberOfLines = 1
            // 展示审计 G5-16：单个标签不截断——本行横向滚动、chip 按内容宽，
            // 不设尾部截断模式（原 byTruncatingTail 是留后患的口径，与规范不一致）。
            chip.titleLabel?.adjustsFontSizeToFitWidth = false
            chip.layer.masksToBounds = true
            chip.tag = index
            chip.bearyAddPressFeedback()
            chip.accessibilityLabel = "移除标签 " + tag
            tagsStackView.addArrangedSubview(chip)
        }
        tagsScrollView.isHidden = false
        // 标签行现为内容栈最末一行（2026-11-27 @ 与标签行挪到底部），
        // 有标签时也不留 after 间距，不在滚动区底留尾巴空白。
        contentStack.setCustomSpacing(0, after: tagsScrollView)
        // 标签行出现改内容栈高，正文高滞留则底部留空（同 refreshQuoteSection）。
        updateTextViewHeight()
        updatePreferredContentSize()
    }

    /// 标签 chip 点按：按下标移除该标签（标题含 × 后缀，不从标题反解析原文）。
    @objc private func didTapTagChip(_ sender: UIButton) {
        guard sender.tag < selectedTags.count else { return }
        selectedTags.remove(at: sender.tag)
        refreshTagsRow()
        updatePublishState()
    }

    // MARK: - C1 选择条与已选 Chip 行（替代旧附加选项栏）

    /// Chip 行点按：只打开对应条（不做收起切换，Chip 本身就是“已选”指示）。
    private func openToolStrip(_ strip: ToolStrip) {
        if quotePanelOpen { return }
        activeToolStrip = strip
        refreshToolStrip()
    }

    /// 审计 P1-8：选择条转场常量——走 motion.micro 0.18s（原 0.20s，落在 0.18–0.22s 区间内），
    /// 透明度 + 6pt 小幅位移（入场自下 6pt 升至原位，出场沉至 6pt 后淡出）。
    private static let toolStripTransitionDuration: TimeInterval = BearyMotion.micro
    private static let toolStripTransitionOffset: CGFloat = 6

    /// 选择条显隐总口：栈内只剩写给区（心情/天气旧条带已删，入口只走尖角弹出框）。
    /// 审计 P1-8：显隐不再瞬切——入场先现身再淡入位移归位，出场先淡出位移、
    /// 动画跑完才 isHidden。快速连点：新转场 beginFromCurrentState 从当前呈现值
    /// 接管、代次 +1 使旧 completion 作废，只收敛到最后状态；减动效与未挂窗
    ///（首帧）直接置终值，不播动画。
    // 任务2：选择条展开/收起时保住光标行——记光标在滚动内容里的屏上位置
    // （光标顶相对滚动区可视顶的距离），布局变后把外层偏移补回同一位置，
    // 光标行不随条带占高变化上下跳动；未在正文输入时返回 nil、不动偏移。
    private func caretScreenOffsetInScrollContent() -> CGFloat? {
        guard textView.isFirstResponder, let start = textView.selectedTextRange?.start else { return nil }
        let caret = textView.caretRect(for: start)
        guard !caret.isNull, caret.height > 0 else { return nil }
        let inScroll = textView.convert(caret, to: scrollView)
        return inScroll.minY - scrollView.contentOffset.y
    }

    private func restoreCaretScreenOffset(_ anchor: CGFloat) {
        guard let start = textView.selectedTextRange?.start else { return }
        let caret = textView.caretRect(for: start)
        guard !caret.isNull, caret.height > 0 else { return }
        let inScroll = textView.convert(caret, to: scrollView)
        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
        let y = min(max(inScroll.minY - anchor, -scrollView.contentInset.top), maxY)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: false)
    }
    private func refreshToolStrip() {
        // 任务2：先记光标行锚点（见上）；条带显隐改滚动底锚与正文区高，
        // 布局落定后按锚点补回偏移（各出口处）。
        let caretAnchor = caretScreenOffsetInScrollContent()
        // 编辑器改版（2026-10-29）：心情/天气旧条已由尖角弹出框取代；
        // 本支删除旧条带后栈内只剩写给区。2026-10-31：限时行底锚三档随行删除
        //（选择条底已直贴工具栏顶）。
        let stackHidden = activeToolStrip != .recipient
        // iCity：编辑模式 @ 可新增——无 @ 时条内无内容（高度塌为 0），不再整区隐藏；
        // 其余态按条开关显隐。
        recipientSection.isHidden = activeToolStrip != .recipient
        updateScrollBottomAnchoring()
        refreshSelectedChips()
        if UIAccessibility.isReduceMotionEnabled || view.window == nil {
            toolStripTransitionGeneration += 1
            toolStripStack.isHidden = stackHidden
            toolStripStack.alpha = 1
            toolStripStack.transform = .identity
            updatePreferredContentSize()
            view.layoutIfNeeded()
            if let anchor = caretAnchor { restoreCaretScreenOffset(anchor) }
            return
        }
        toolStripTransitionGeneration += 1
        let generation = toolStripTransitionGeneration
        let offset = Self.toolStripTransitionOffset
        var exitingViews: [UIView] = []
        var needsAnimation = false
        for (stripView, shouldHide) in [
            (toolStripStack, stackHidden),
        ] as [(UIView, Bool)] {
            if shouldHide {
                if !stripView.isHidden {
                    // 出场：留在层级里淡出位移，completion 才隐藏（见下）。
                    exitingViews.append(stripView)
                    needsAnimation = true
                }
            } else if stripView.isHidden {
                // 入场：先现身于淡入起点，再播到终值。
                stripView.isHidden = false
                stripView.alpha = 0
                stripView.transform = CGAffineTransform(translationX: 0, y: offset)
                needsAnimation = true
            } else if stripView.alpha < 1 || stripView.transform != .identity {
                // 曾被出场中断又改回显示：从当前呈现值播回终值，不瞬切。
                needsAnimation = true
            }
        }
        if !needsAnimation {
            view.layoutIfNeeded()
            if let anchor = caretAnchor { restoreCaretScreenOffset(anchor) }
            updatePreferredContentSize()
            return
        }
        UIView.animate(
            withDuration: Self.toolStripTransitionDuration,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut],
            animations: {
                for stripView in exitingViews {
                    stripView.alpha = 0
                    stripView.transform = CGAffineTransform(translationX: 0, y: offset)
                }
                for stripView in [self.toolStripStack]
                where !exitingViews.contains(where: { $0 === stripView }) && !stripView.isHidden {
                    stripView.alpha = 1
                    stripView.transform = .identity
                }
                // 限时行与滚动底锚的约束切换随同一转场走，不瞬跳。
                self.view.layoutIfNeeded()
                // 任务2：光标行锚点补回放在同一转场里，与条带位移同步走、不跳帧。
                if let anchor = caretAnchor { self.restoreCaretScreenOffset(anchor) }
            },
            completion: { [weak self] finished in
                guard let self = self, finished, generation == self.toolStripTransitionGeneration else { return }
                // 只有跑完且未被更新转场取代的出场才真正隐藏；隐藏后复位，
                // 下次入场仍从淡入起点起播，不残留淡出态。
                for stripView in exitingViews {
                    stripView.isHidden = true
                    stripView.alpha = 1
                    stripView.transform = .identity
                }
                // 出场条带占高在动画结束时才塌掉，sheet 高随之重算。
                self.updatePreferredContentSize()
                // 任务2：转场结束再按锚点收敛一次（转场内已补过时此处即无操作）。
                if let anchor = caretAnchor { self.restoreCaretScreenOffset(anchor) }
            }
        )
        // 入场条带在转场期间已可见占高，sheet 高先按含条带算；出场条带
        // 的塌高由 completion 里的重算接管。
        updatePreferredContentSize()
    }

    // MARK: - 底部元信息行与选地点面板（2026-11-18 定位重做，预览 v2）

    /// 底部元信息行搭建：进 contentStack 最末（引用卡下方、工具栏上方），
    /// 定位钮（图钉＋地名，点按重开选地点面板）＋天气 chip（图标＋天气名＋
    /// 气温，仅展示、不可点）＋尾部弹性空位（两项左对齐）。无地点时天气
    /// chip 在左下角；有地点时天气 chip 在定位右边（见 refreshMetaRow）。
    private func buildMetaRow() {
        metaRowStack.axis = .horizontal
        metaRowStack.spacing = 8
        metaRowStack.alignment = .center
        metaRowStack.translatesAutoresizingMaskIntoConstraints = false
        locationMetaButton.translatesAutoresizingMaskIntoConstraints = false
        locationMetaButton.setImage(BearyLocationIcon.image(pointSize: 16), for: .normal)
        locationMetaButton.tintColor = BearyColors.gray
        locationMetaButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        locationMetaButton.setTitleColor(BearyColors.gray, for: .normal)
        locationMetaButton.titleLabel?.numberOfLines = 1
        locationMetaButton.titleLabel?.lineBreakMode = .byTruncatingTail
        locationMetaButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 0)
        locationMetaButton.addTarget(self, action: #selector(didTapMetaLocationRow), for: .touchUpInside)
        locationMetaButton.bearyAddPressFeedback()
        locationMetaButton.setContentHuggingPriority(.required, for: .horizontal)
        locationMetaButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        // 天气 chip：与旧 chip 行同款 pill 样式（圆角 999、surface2 底、
        // 内边距 7/12/7/12、13 号字），移到底部元信息行后仅作展示，
        // 不再点按、不再开天气框。
        weatherChipButton.titleLabel?.font = UIFont.systemFont(ofSize: 13)
        weatherChipButton.titleLabel?.numberOfLines = 1
        weatherChipButton.titleLabel?.lineBreakMode = .byTruncatingTail
        weatherChipButton.titleLabel?.adjustsFontSizeToFitWidth = false
        weatherChipButton.setTitleColor(BearyColors.ink, for: .normal)
        weatherChipButton.backgroundColor = BearyColors.surface2
        weatherChipButton.layer.cornerRadius = 999
        weatherChipButton.layer.masksToBounds = true
        weatherChipButton.contentEdgeInsets = UIEdgeInsets(top: 7, left: 12, bottom: 7, right: 12)
        weatherChipButton.isHidden = true
        weatherChipButton.isUserInteractionEnabled = false
        weatherChipButton.translatesAutoresizingMaskIntoConstraints = false
        weatherChipButton.setContentHuggingPriority(.required, for: .horizontal)
        weatherChipButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        metaRowSpacer.translatesAutoresizingMaskIntoConstraints = false
        metaRowSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        metaRowSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaRowStack.addArrangedSubview(locationMetaButton)
        metaRowStack.addArrangedSubview(weatherChipButton)
        metaRowStack.addArrangedSubview(metaRowSpacer)
        contentStack.addArrangedSubview(metaRowStack)
        contentStack.setCustomSpacing(0, after: metaRowStack)
        refreshMetaRow()
    }

    /// 底部元信息行刷新：定位钮（有地点才显）＋天气 chip（有天气才显）；
    /// 两者皆无时整行隐藏、不占位。
    /// animated 只在选定/清除地点时传 true：定位钮淡入＋天气 chip 位移
    /// （FLIP：先记 chip 旧帧，再改布局、按帧差反向位移、动画归零），
    /// 取消定位时 chip 滑回左下角；其余刷新直接换字，不带动效。
    /// 天气 chip 图标走 icon_wx_*，9 个天气资产已核齐全、无缺款；
    /// drizzle/hail/overcast 无专属静态图与中文名，就近取 rain/snow/cloudy
    /// 的图与名，不再隐藏。图标只是视觉辅助：accessibilityLabel 一律保留
    /// 完整表述（“天气：晴”），不只靠图标传达信息。
    /// 展示审计 G5-07：天气 chip 只留静态图标＋气温，不再叠加动态 Lottie
    /// 表情（引用面板行的天气 Lottie 不动）；定位切换时的位移保留。
    private func refreshMetaRow(animated: Bool = false) {
        // 天气 chip 内容（原 refreshSelectedChips 的天气段，整段移入此处）。
        if let weather = selectedWeather, let name = BearyText.weatherNames[BearyText.weatherStaticKey(for: weather)] {
            weatherChipButton.isHidden = false
            let weatherTitle = selectedTemperature != nil ? "\(name) \(selectedTemperature!)°" : name
            weatherChipButton.setTitle(weatherTitle, for: .normal)
            let icon = BearyIconImages.image(named: "icon_wx_\(BearyText.weatherStaticKey(for: weather))", pointSize: 15)
            if icon == nil {
                BearyLog.debug(tag: "BearyComposer", "selected weather chip icon missing key=%@", weather)
            }
            weatherChipButton.setImage(icon, for: .normal)
            weatherChipButton.tintColor = BearyColors.ink
            weatherChipButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: icon == nil ? 0 : 5, bottom: 0, right: 0)
            weatherChipButton.accessibilityLabel = selectedTemperature != nil ? "天气：\(name) \(selectedTemperature!)°" : "天气：" + name
        } else {
            weatherChipButton.isHidden = true
            weatherChipButton.setImage(nil, for: .normal)
        }
        let hasLocation: Bool
        let locationName: String?
        if let location = selectedLocation, !location.isEmpty {
            hasLocation = true
            locationName = BearyLocationDisplay.shortenedAddressName(location.name ?? location.district ?? "", district: location.district)
        } else {
            hasLocation = false
            locationName = nil
        }
        // 动画只在定位显隐变化且天气 chip 可见时做：先记 chip 旧帧（未布局时
        // 帧为零，直接跳过位移、只落终态）。
        let hadLocation = !locationMetaButton.isHidden
        let chipFrameBefore = weatherChipButton.frame
        if hasLocation, let name = locationName {
            locationMetaButton.isHidden = false
            locationMetaButton.setTitle(name, for: .normal)
            locationMetaButton.accessibilityLabel = "位置：\(name)，点按可重新选择"
        } else {
            locationMetaButton.isHidden = true
            locationMetaButton.setTitle(nil, for: .normal)
        }
        metaRowStack.isHidden = locationMetaButton.isHidden && weatherChipButton.isHidden
        updatePreferredContentSize()
        // 元信息行在内容栈最底部、其高度计入 updateTextViewHeight 的 othersHeight：
        // 定位选定/清除、天气自动填回都会改它（显隐或 chip 高），却只调本函数、
        // 从不重算正文高，正文高滞留旧值、编辑器底部多一段死空白（定位后打字即见）。
        // 在此统一重算（恢复/重置流程已有各自的重算，本处再算一次只走 0.5pt 防抖门限）。
        updateTextViewHeight()
        guard animated, !UIAccessibility.isReduceMotionEnabled, view.window != nil,
              !weatherChipButton.isHidden, hadLocation != hasLocation,
              chipFrameBefore.width > 0 else {
            locationMetaButton.alpha = 1
            locationMetaButton.transform = .identity
            weatherChipButton.transform = .identity
            return
        }
        // FLIP：chip 从旧帧滑到新帧；定位钮出现时淡入（消失时已直接隐藏，不淡出）。
        view.layoutIfNeeded()
        let deltaX = chipFrameBefore.minX - weatherChipButton.frame.minX
        if deltaX != 0 {
            weatherChipButton.transform = CGAffineTransform(translationX: deltaX, y: 0)
        }
        if hasLocation {
            locationMetaButton.alpha = 0
        }
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: {
            self.weatherChipButton.transform = .identity
            self.locationMetaButton.alpha = 1
        })
    }

    /// 点底部位置行重开选地点面板（重选或清除，与工具栏定位钮同款入口）。
    @objc private func didTapMetaLocationRow() {
        presentLocationPickerSheet()
    }

    /// 弹出选地点底 sheet（2026-11-18 定位重做）：选定即落定（行显示、草稿
    /// 跟随保存；有坐标时天气跟新地点走）；点卡上 × 即清除（行隐藏、天气滑回左下角）。
    private func presentLocationPickerSheet() {
        BearyLocationPicker.show(from: self, currentLocation: selectedLocation) { [weak self] location in
            guard let self = self else { return }
            self.selectedLocation = location
            self.refreshMetaRow(animated: true)
            self.scheduleDraftSave()
            // 有坐标时天气跟新地点走（无坐标的手输地名不改天气）。
            if let latitude = location.latitude, let longitude = location.longitude {
                self.refreshWeatherForLocation(latitude: latitude, longitude: longitude)
            }
        } onClear: { [weak self] in
            guard let self = self else { return }
            self.selectedLocation = nil
            self.refreshMetaRow(animated: true)
            self.scheduleDraftSave()
        }
    }

    @objc private func didTapLocationTool() {
        // 同一时刻只开一个选择器：引用面板开着时不抢（与旧气泡同款守卫）。
        if quotePanelOpen {
            showToast(message: "请先关闭引用面板")
            return
        }
        if isPublishing {
            showToast(message: isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing)
            return
        }
        if activeToolStrip != nil {
            activeToolStrip = nil
            refreshToolStrip()
        }
        presentLocationPickerSheet()
    }

    /// 天气自动显示（2026-11-18 定位重做）：进编辑器即自动取当地天气，不再手动设。
    /// 已有天气时不重取（编辑回填/草稿恢复的已存天气优先）；无天气时按地点坐标
    /// 优先、GPS 其次、IP 回落的顺序取；失败静默（无 toast、不编假数据）。
    /// 多路入口（草稿恢复／编辑回填／草稿箱打开／重置空白／检查点恢复）都走这里，
    /// 代次守卫保证只有最后一次调用的回包落数。
    private func autoFillWeatherIfNeeded() {
        guard selectedWeather == nil else { return }
        weatherFetchGeneration += 1
        let generation = weatherFetchGeneration
        if let location = selectedLocation, location.hasCoordinates,
           let latitude = location.latitude, let longitude = location.longitude {
            fetchWeatherWith(latitude: latitude, longitude: longitude, generation: generation)
            return
        }
        BearyOneShotLocation.request { [weak self] locationResult in
            DispatchQueue.main.async {
                guard let self = self, self.weatherFetchGeneration == generation else { return }
                switch locationResult {
                case .coordinate(let latitude, let longitude):
                    self.fetchWeatherWith(latitude: latitude, longitude: longitude, generation: generation)
                case .denied, .unavailable:
                    self.fetchWeatherWith(latitude: nil, longitude: nil, generation: generation)
                }
            }
        }
    }

    /// 选定新地点后天气跟地点走：按新坐标重取（在途自动填回包过期作废）；
    /// 失败静默（不 toast、不编假数据、不清现有天气）。
    private func refreshWeatherForLocation(latitude: Double, longitude: Double) {
        weatherFetchGeneration += 1
        let generation = weatherFetchGeneration
        fetchWeatherWith(latitude: latitude, longitude: longitude, generation: generation)
    }

    /// 表情钮（统一表情入口）：内置 40 只＋自定义组，点选即插正文光标处；
    /// 回应侧的 BearyEmotePickerSheet 不动（本入口只开 composer 模式）。
    /// 引用面板打开时不弹出。
    private func presentEmotePickerSheet() {
        if quotePanelOpen { return }
        let sheet = BearyEmotePickerSheetViewController()
        sheet.mode = .composer
        sheet.onPick = { [weak self] key in
            self?.didSelectMoodEmote(key)
        }
        sheet.onPickCustomGIF = { [weak self] key in
            self?.didSelectGIF(key)
        }
        sheet.onUploadCustomGIF = { [weak self] in
            self?.didTapUploadGIF()
        }
        emotePickerSheet = sheet
        BearySystemSheet.present(sheet, from: self)
    }

    /// 内置表情点选：按 [mood:<key>] 记号插进光标处（与手打 [mood:xxx] 同口径；
    /// 8 只物件 key 已进记号集，见 BearyText.bearMoodKeys）。
    private func didSelectMoodEmote(_ key: String) {
        guard BearyText.bearMoodKeys.contains(key) else { return }
        insertMoodAttachmentAtCursor(key: key)
    }

    /// 把一个内置表情附件插进指定框当前选区：与 insertGIFAttachmentAtCursor
    /// 同款焦点口径（获焦插该框、两框都没焦点按上次焦点框兜底；选择器正开着
    /// 时不抢焦点，表情落在可见的正文区）。
    private func insertMoodAttachmentAtCursor(key: String) {
        let dark = traitCollection.userInterfaceStyle == .dark
        if headlineField.isFirstResponder || lastFocusedComposerInput == .headline {
            if !isEmotePickerOpen, !headlineField.isFirstResponder {
                headlineField.becomeFirstResponder()
                headlineField.selectedRange = NSRange(location: headlineField.attributedText.length, length: 0)
            }
            if headlineField.markedTextRange != nil {
                headlineField.unmarkText()
            }
            insertMoodAttachment(into: headlineField, key: key, font: headlineFont, dark: dark)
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
            insertMoodAttachment(into: textView, key: key, font: bodyFont, dark: dark)
            textViewDidChange(textView)
            return
        }
        if !isEmotePickerOpen {
            textView.becomeFirstResponder()
        }
        textView.selectedRange = NSRange(location: textView.attributedText.length, length: 0)
        insertMoodAttachment(into: textView, key: key, font: bodyFont, dark: dark)
        textViewDidChange(textView)
    }

    /// 把一个内置表情附件插进指定 UITextView 的当前选区（有选区则替换选区），
    /// 插完光标落在图后 1 格，并把 typingAttributes 复位回该框的正文字体
    /// （与 insertGIFAttachment 同款，免得图后打字跟了附件字体）。
    private func insertMoodAttachment(into textView: UITextView, key: String, font: UIFont, dark: Bool) {
        guard let attachment = BearyText.inlineAttachment(for: key, font: font, dark: dark) else { return }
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

    /// 引用面板行天气图标覆盖层（BearyEmoteView，底层静态图作 fallback）。
    private var quoteWeatherEmoteViews: [BearyEmoteView] = []

    /// 引用面板行天气图标全部停播并摘掉（行重渲染／面板关闭时调）。
    private func clearQuoteWeatherEmotes() {
        for overlay in quoteWeatherEmoteViews {
            overlay.stop()
            overlay.removeFromSuperview()
        }
        quoteWeatherEmoteViews.removeAll()
    }

    /// 已选 Chip 行：只显示已选项（写给一枚），无已选时整行塌掉；
    /// 间距随显隐切换（隐藏时置 0，否则隐藏行仍残留 8pt 空隙，见面板间隙修复同款）。
    /// 22 方向：收件人 chip 改“提到 昵称”。图标只是视觉辅助：accessibilityLabel 一律保留完整表述
    /// （“提到：昵称”），不只靠图标传达信息。天气 chip 已移到底部元信息行（见 refreshMetaRow）。
    private func refreshSelectedChips() {
        let recipientName: String?
        if let user = selectedRecipient {
            if let display = user.displayName {
                recipientName = display
            } else if let handle = user.handle {
                recipientName = handle
            } else {
                recipientName = "用户"
            }
        } else if isEditMode, editMentionCleared {
            recipientName = nil
        } else {
            recipientName = lockedRecipientName
        }
        if let name = recipientName {
            recipientChipButton.isHidden = false
            // 22 方向：收件人 chip 由“写给 昵称”改“提到 昵称”（纯文本，不另加图标）。
            recipientChipButton.setTitle("提到 " + name, for: .normal)
            recipientChipButton.accessibilityLabel = "提到：" + name
        } else {
            recipientChipButton.isHidden = true
        }
        // 顶部 @ 提示行：与底部 chip 同名同态（编辑态含 lockedRecipientName、已清除为 nil
        // 均复用此处结论）；选人/清除/换人/草稿恢复/编辑恢复全走 refreshRecipientRow →
        // refreshSelectedChips，故此处一处挂钩即全覆盖。
        mentionTopName = recipientName
        refreshMentionTopRow()
        let anyChipVisible = !recipientChipButton.isHidden || !selectedTags.isEmpty
        contentStack.setCustomSpacing(anyChipVisible ? 8 : 0, after: selectedChipsRow)
        // @ chip 行显隐改内容栈高，正文高滞留则底部留空（同 refreshQuoteSection）。
        updateTextViewHeight()
    }

    private func buildSelectedChipsRow() {
        // 外层竖栈：首行（写给一枚）为唯一子项；无已选时整行塌高为 0。
        selectedChipsRow.axis = .vertical
        selectedChipsRow.spacing = 8
        selectedChipsRow.alignment = .fill
        selectedChipsRow.translatesAutoresizingMaskIntoConstraints = false
        selectedChipsFirstRow.axis = .horizontal
        selectedChipsFirstRow.spacing = 8
        selectedChipsFirstRow.alignment = .center
        selectedChipsFirstRow.translatesAutoresizingMaskIntoConstraints = false
        selectedChipsRow.addArrangedSubview(selectedChipsFirstRow)
        let chips: [(button: BearyHit44Button, action: Selector)] = [
            (recipientChipButton, #selector(didTapRecipientChip)),
        ]
        for chip in chips {
            chip.button.titleLabel?.font = UIFont.systemFont(ofSize: 13)
            chip.button.titleLabel?.numberOfLines = 1
            chip.button.titleLabel?.lineBreakMode = .byTruncatingTail
            chip.button.titleLabel?.adjustsFontSizeToFitWidth = false
            chip.button.setTitleColor(BearyColors.ink, for: .normal)
            chip.button.backgroundColor = BearyColors.surface2
            chip.button.layer.cornerRadius = 999
            chip.button.layer.masksToBounds = true
            chip.button.contentEdgeInsets = UIEdgeInsets(top: 7, left: 12, bottom: 7, right: 12)
            chip.button.addTarget(self, action: chip.action, for: .touchUpInside)
            chip.button.bearyAddPressFeedback()
            chip.button.isHidden = true
            chip.button.translatesAutoresizingMaskIntoConstraints = false
            selectedChipsFirstRow.addArrangedSubview(chip.button)
        }
        // 审计 P1-3：写给低优先级，占剩余、紧时先缩先截断。
        recipientChipButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
        recipientChipButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        contentStack.addArrangedSubview(selectedChipsRow)
        contentStack.setCustomSpacing(0, after: selectedChipsRow)
        // 标签完整版（2026-11-18）：标签 chips 横向滚动行（selectedChipsRow 下方），
        // 无标签时隐藏、不占位；chip 点 × 移除该标签（见 refreshTagsRow）。
        tagsScrollView.showsHorizontalScrollIndicator = false
        tagsScrollView.isHidden = true
        tagsScrollView.translatesAutoresizingMaskIntoConstraints = false
        tagsStackView.axis = .horizontal
        tagsStackView.spacing = 8
        tagsStackView.alignment = .center
        tagsStackView.translatesAutoresizingMaskIntoConstraints = false
        tagsScrollView.addSubview(tagsStackView)
        NSLayoutConstraint.activate([
            tagsStackView.topAnchor.constraint(equalTo: tagsScrollView.topAnchor),
            tagsStackView.bottomAnchor.constraint(equalTo: tagsScrollView.bottomAnchor),
            tagsStackView.leadingAnchor.constraint(equalTo: tagsScrollView.leadingAnchor),
            tagsStackView.trailingAnchor.constraint(equalTo: tagsScrollView.trailingAnchor),
            tagsStackView.heightAnchor.constraint(equalToConstant: 32),
        ])
        tagsScrollView.heightAnchor.constraint(equalToConstant: 32).isActive = true
        contentStack.addArrangedSubview(tagsScrollView)
        contentStack.setCustomSpacing(0, after: tagsScrollView)
    }

    /// C11：删图撤销条（图片条下方）：文案 + 撤销钮；显隐与间距由 refreshImageUndoBar 管。
    private func buildImageUndoBar() {
        imageUndoBar.backgroundColor = BearyColors.surface2
        imageUndoBar.layer.cornerRadius = 12
        imageUndoBar.layer.masksToBounds = true
        imageUndoLabel.text = "图片已删除"
        imageUndoLabel.font = UIFont.systemFont(ofSize: 13)
        imageUndoLabel.textColor = BearyColors.ink
        imageUndoButton.setTitle("撤销", for: .normal)
        imageUndoButton.setTitleColor(BearyColors.ink, for: .normal)
        imageUndoButton.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        imageUndoButton.contentEdgeInsets = UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        imageUndoButton.addTarget(self, action: #selector(didTapUndoRemovedImage), for: .touchUpInside)
        imageUndoButton.bearyAddPressFeedback()
        imageUndoBar.translatesAutoresizingMaskIntoConstraints = false
        imageUndoLabel.translatesAutoresizingMaskIntoConstraints = false
        imageUndoButton.translatesAutoresizingMaskIntoConstraints = false
        // 2026-11-27 浮条：撤销条不再进内容栈，改放浮层容器（见 transientBarContainer）。
        transientBarStack.addArrangedSubview(imageUndoBar)
        imageUndoBar.addSubview(imageUndoLabel)
        imageUndoBar.addSubview(imageUndoButton)
        NSLayoutConstraint.activate([
            imageUndoLabel.leadingAnchor.constraint(equalTo: imageUndoBar.leadingAnchor, constant: 14),
            imageUndoLabel.topAnchor.constraint(equalTo: imageUndoBar.topAnchor, constant: 10),
            imageUndoLabel.bottomAnchor.constraint(equalTo: imageUndoBar.bottomAnchor, constant: -10),
            imageUndoButton.trailingAnchor.constraint(equalTo: imageUndoBar.trailingAnchor, constant: -14),
            imageUndoButton.centerYAnchor.constraint(equalTo: imageUndoBar.centerYAnchor),
            imageUndoButton.leadingAnchor.constraint(greaterThanOrEqualTo: imageUndoLabel.trailingAnchor, constant: 8),
        ])
        imageUndoBar.isHidden = true
    }

    @objc private func didTapEmoteTool() {
        presentEmotePickerSheet()
    }

    /// 天气取数（GPS 链路与 IP 回落链路共用）：成功填类型与气温、回落成功提示一句；
    /// 失败沿用旧 toast，不编假数据。
    /// 天气取数（地点坐标／GPS／IP 回落三路共用）：成功填类型与气温、刷新底部
    /// 元信息行并保存草稿；失败静默——不再有手动选天气的入口，失败只留空、
    /// 不 toast、不编假数据。weatherKey 为 nil 时整组不写（旧类型配新气温会存进草稿）。
    private func fetchWeatherWith(latitude: Double?, longitude: Double?, generation: Int) {
        BearyAPI.shared.fetchLocalWeather(latitude: latitude, longitude: longitude) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.weatherFetchGeneration == generation else { return }
                switch result {
                case .success(let fetched):
                    // 审计 26-14：自动填充是一组更新——天气代码认不出（weatherKey
                    // 为 nil）时不只写新气温：旧类型配新气温会存进草稿。整组不写、不保存。
                    guard let key = fetched.weatherKey else { return }
                    self.selectedWeather = key
                    self.selectedTemperature = fetched.temperature
                    self.refreshMetaRow()
                    self.scheduleDraftSave()
                    self.updatePublishState()
                case .failure:
                    break
                }
            }
        }
    }

    @objc private func didTapRecipientTool() {
        // A2：工具栏 @ 直连选人面板，跳过 @ 选择条（选择条仍由正文下方 @ chip
        // 打开，供已选态清除/重选；@ 提醒无按篇开关）。
        // 引用面板打开时工具栏本身已藏，此处不再另做面板守卫。
        didTapPickRecipient()
    }

    @objc private func didTapRecipientChip() {
        openToolStrip(.recipient)
    }

    /// 任务2：准备发布行搭建——工具栏正上方固定行，四档 chip 直接平铺
    /// （标签 chip 同款：13 regular、圆角 999、内边距 7/12、高 30，点按热区
    /// 44 靠 BearyHit44Button）。
    /// 顶栏可见性菜单钮保留（同旗标、同步刷新），本行是“准备发布”态的直显入口。
    private func buildPublishVisibilityRow() {
        publishVisibilityRow.translatesAutoresizingMaskIntoConstraints = false
        publishVisibilityRow.axis = .vertical
        publishVisibilityRow.spacing = 4
        publishVisibilityRow.alignment = .fill
        publishVisibilityRow.isLayoutMarginsRelativeArrangement = true
        publishVisibilityRow.layoutMargins = UIEdgeInsets(top: 6, left: 16, bottom: 6, right: 16)
        publishVisibilityRow.isHidden = true
        publishVisibilityChipRow.translatesAutoresizingMaskIntoConstraints = false
        publishVisibilityChipRow.axis = .horizontal
        publishVisibilityChipRow.spacing = 8
        publishVisibilityChipRow.alignment = .center
        let tiers: [(title: String, choice: VisibilityChoice)] = [
            ("私密", .privateTier),
            ("仅好友", .friendsTier),
            ("公开", .publicTier),
            ("限时", .ephemeralTier),
        ]
        for tier in tiers {
            let chip = BearyHit44Button(type: .system)
            chip.setTitle(tier.title, for: .normal)
            chip.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
            chip.titleLabel?.adjustsFontForContentSizeCategory = true
            chip.setTitleColor(BearyColors.gray, for: .normal)
            chip.backgroundColor = UIColor.clear
            chip.layer.cornerRadius = 999
            chip.layer.masksToBounds = true
            chip.contentEdgeInsets = UIEdgeInsets(top: 7, left: 12, bottom: 7, right: 12)
            chip.accessibilityLabel = "可见性：" + tier.title
            chip.addTarget(self, action: #selector(didTapPublishVisibilityChip(_:)), for: .touchUpInside)
            chip.bearyAddPressFeedback()
            chip.translatesAutoresizingMaskIntoConstraints = false
            publishVisibilityButtons[tier.choice] = chip
            publishVisibilityChipRow.addArrangedSubview(chip)
        }
        publishVisibilityRow.addArrangedSubview(publishVisibilityChipRow)
        NSLayoutConstraint.activate([
            publishVisibilityChipRow.heightAnchor.constraint(equalToConstant: 30),
        ])
        refreshPublishVisibilityRow()
    }

    @objc private func didTapPublishVisibilityChip(_ sender: UIButton) {
        guard let choice = publishVisibilityButtons.first(where: { $0.value === sender })?.key else { return }
        applyVisibilityChoice(choice)
    }

    /// 任务2：准备发布行显隐与选中态——只在新建态、正文非空（可发布）、
    /// 引用面板未开时出现；编辑态不改可见性、空正文无可发布内容，均不显。
    /// 选中 chip 走 surface2 底＋墨字（标签 chip 同款选中态），其余灰字透明底；
    /// 行高进 sheet 高
    /// （updatePreferredContentSize 的非面板分支另加本行高）；面板打开时
    /// 高度走视口档，不在此更新。
    private func refreshPublishVisibilityRow() {
        guard isViewLoaded, publishVisibilityRowHeightConstraint != nil else { return }
        let visible = !isEditMode && !quotePanelOpen && !trimmedContent().isEmpty
        let current = currentVisibilityChoice()
        for (choice, chip) in publishVisibilityButtons {
            let selected = choice == current
            chip.backgroundColor = selected ? BearyColors.surface2 : UIColor.clear
            chip.setTitleColor(selected ? BearyColors.ink : BearyColors.gray, for: .normal)
            chip.accessibilityValue = selected ? "已选" : nil
        }
        let wasHidden = publishVisibilityRow.isHidden
        publishVisibilityRow.isHidden = !visible
        publishVisibilityRowHeightConstraint?.constant = !visible ? 0 : Self.publishVisibilityRowHeight
        if wasHidden != publishVisibilityRow.isHidden, !quotePanelOpen {
            updatePreferredContentSize()
        }
    }

    /// 顶部 @ 行显隐：有收件人且引用面板未开时出现；引用面板打开时同其他 chrome 一并隐藏。
    /// 行高进 sheet 高（updatePreferredContentSize 的非面板分支另加本行高）；面板打开时
    /// 高度走视口档，不在此更新。
    /// 顶部 @ 行显隐：有收件人时出现。
    /// 行高进 sheet 高（updatePreferredContentSize 另加本行高）。
    private func refreshMentionTopRow() {
        let visible = mentionTopName != nil
        if let name = mentionTopName, visible {
            mentionTopPill.setTitle("提到 " + name, for: .normal)
            mentionTopPill.accessibilityLabel = "提到：" + name
        }
        let wasHidden = mentionTopRow.isHidden
        mentionTopRow.isHidden = !visible
        mentionTopRowHeightConstraint?.constant = visible ? Self.mentionTopRowHeight : 0
        if wasHidden != mentionTopRow.isHidden {
            updatePreferredContentSize()
        }
    }

    @objc private func didTapMentionTopRow() {
        openToolStrip(.recipient)
    }

    // MARK: - 状态行（草稿状态；字数圆环已移入工具栏右端）

    private func buildStatusRow() {
        // P2-12：工具栏内联状态行同缺陷一并改——captionFont（12 regular scaled，
        // 规范 §11）＋跟随系统字号，宽度不足时换行、不截尾。
        draftStatusLabel.font = BearyDynamicType.captionFont()
        draftStatusLabel.adjustsFontForContentSizeCategory = true
        draftStatusLabel.textColor = BearyColors.blue
        // 109：压缩阻力默认值仍 749（lvl1/失败长文案窄屏受压时先换行，见 P2-12）；
        // lvl2 已保存态在 updateDraftStatusLabel 里拉到 required、走
        // applyDraftStatusToolbarFit 的保全/只留对勾口径。
        draftStatusLabel.numberOfLines = 0
        draftStatusLabel.lineBreakMode = .byWordWrapping
        draftStatusLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        // 草稿状态组：lvl2 时图标 + 文案 gap 5（网页 draft-status：15×15 对勾 + gap 5，蓝色继承）。
        draftStatusIcon.image = BearyIconImages.image(named: "icon_check", pointSize: 15)
        draftStatusIcon.tintColor = BearyColors.blue
        draftStatusIcon.contentMode = .scaleAspectFit
        draftStatusIcon.translatesAutoresizingMaskIntoConstraints = false
        draftStatusGroup.axis = .horizontal
        draftStatusGroup.spacing = 5
        draftStatusGroup.alignment = .center
        draftStatusGroup.translatesAutoresizingMaskIntoConstraints = false
        draftStatusGroup.addArrangedSubview(draftStatusIcon)
        draftStatusGroup.addArrangedSubview(draftStatusLabel)
        draftStatusGroup.isHidden = true
        charCountLabel.font = BearyDynamicType.numberFont()
        charCountLabel.textColor = BearyColors.gray
        charRingView.translatesAutoresizingMaskIntoConstraints = false
        statusRow.axis = .horizontal
        statusRow.spacing = 10
        statusRow.alignment = .center
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(statusRow)
        statusRow.addArrangedSubview(statusRowSpacer)
        // v6-6：草稿保存文案组已挪到工具栏右端（buildToolbarRow），不再进状态行；
        // 状态行不再有常驻内容。组内图标／文案／级别逻辑（updateDraftStatusLabel）一字不动。
        // C1：字数圆环已移入工具栏左图标组 charGroupStack（数字已隐藏，只留圆环），
        // 圆环尺寸与形层仍在此处创建（视图归属不影响形层）。
        NSLayoutConstraint.activate([
            draftStatusIcon.widthAnchor.constraint(equalToConstant: 15),
            draftStatusIcon.heightAnchor.constraint(equalToConstant: 15),
            charRingView.widthAnchor.constraint(equalToConstant: 18),
            charRingView.heightAnchor.constraint(equalToConstant: 18),
        ])
        // 窄屏 5 项之 4：最低高约束单独存引用——无内容隐藏整行时停用它，
        // 有内容时恢复；不存引用就无法在隐藏态停用，空行塌不掉。
        let statusRowMinHeight = statusRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 18)
        statusRowMinHeight.isActive = true
        statusRowMinHeightConstraint = statusRowMinHeight
        // 圆环：18 框、r 7.5、线宽 2.5，从顶部顺时针画（网页 cc-ring 同款）。
        let center = CGPoint(x: 9, y: 9)
        let path = UIBezierPath(arcCenter: center, radius: 7.5, startAngle: -CGFloat.pi / 2, endAngle: CGFloat.pi * 3 / 2, clockwise: true)
        let track = CAShapeLayer()
        track.path = path.cgPath
        track.fillColor = UIColor.clear.cgColor
        track.strokeColor = BearyColors.line.cgColor
        track.lineWidth = 2.5
        let progress = CAShapeLayer()
        progress.path = path.cgPath
        progress.fillColor = UIColor.clear.cgColor
        progress.strokeColor = BearyColors.blue.cgColor
        progress.lineWidth = 2.5
        progress.lineCap = .round
        progress.strokeEnd = 0
        charRingView.layer.addSublayer(track)
        charRingView.layer.addSublayer(progress)
        charTrackLayer = track
        charProgressLayer = progress
        // 窄屏 5 项之 4：建完即按实际内容定显隐与间距——无实际内容时
        // 整行直接隐藏＋间距清零，不留 18＋8＝26pt 空白；编辑模式下调用本函数恢复显隐。
        refreshStatusRowVisibility()
    }

    /// 窄屏 5 项之 4：状态行显隐的唯一口径。状态行当前无常驻内容
    /// （编辑倒计时已删，草稿组已移工具栏、字数圆环已移工具栏左组），故“有内容”
    /// ＝除弹性 spacer 外有可见 arranged 子项；以后若有新内容进本行，
    /// 本判据自动覆盖，不必再为新项另写显隐。
    /// 无内容：整行隐藏＋最低高约束停用＋后间距清零，三处缺一都会残留空白。
    /// 有内容：整行显示＋最低高恢复＋后间距 8。显隐翻转时重算 sheet 高，
    /// 否则正文区高度不变、空白只是换了位置。引用面板打开时由
    /// setQuotePanelOpen 临时整行隐藏（面板态优先），关闭时经本函数恢复。
    private func refreshStatusRowVisibility() {
        let hasVisibleContent = statusRow.arrangedSubviews.contains { $0 !== statusRowSpacer && !$0.isHidden }
        let shouldHide = !hasVisibleContent
        // 间距与最低高约束恒按目标态复核（面板关闭恢复等直接改 isHidden 的
        // 路径可能留下旧间距），显隐本身只在翻转时改、翻转时才重算 sheet 高。
        contentStack.setCustomSpacing(hasVisibleContent ? 8 : 0, after: statusRow)
        statusRowMinHeightConstraint?.isActive = hasVisibleContent
        guard statusRow.isHidden != shouldHide else { return }
        statusRow.isHidden = shouldHide
        updatePreferredContentSize()
    }

    /// 草稿状态文案跟随保存级别：2 草稿已保存 / 1 文字已保存，图片未保存 / 0 失败红字。
    /// 编辑模式不显示（网页编辑态同款：状态行只留字数）。
    /// animated 为真时，图标与文字在原位淡变 0.18s——只在最新一版落盘
    /// 的回包里传真，平时调用不重播。
    private func updateDraftStatusLabel(animated: Bool = false) {
        if isEditMode {
            draftStatusGroup.isHidden = true
            draftStatusIcon.isHidden = true
            setDraftStatusBannerVisible(false)
            return
        }
        guard let level = draftStatusLevel else {
            draftStatusGroup.isHidden = true
            draftStatusIcon.isHidden = true
            BearyIconMotion.stopSpin(on: draftStatusIcon, key: "bearyDraftSavingSpin")
            setDraftStatusBannerVisible(false)
            return
        }
        draftStatusGroup.isHidden = false
        // D-G14：落盘后停掉保存中转圈、换回对勾图；仅 lvl2 显示图标（lvl1/失败态网页均无图标）。
        BearyIconMotion.stopSpin(on: draftStatusIcon, key: "bearyDraftSavingSpin")
        draftStatusIcon.image = BearyIconImages.image(named: "icon_check", pointSize: 15)
        draftStatusIcon.tintColor = BearyColors.blue
        draftStatusIcon.isHidden = level != 2
        if level == 2 {
            // 109：文案缩短为「已保存」（对勾图标已在左侧，合起来即「✓ 已保存」，意思不变），
            // 压缩阻力拉到 required，优先保全文案、不再被左侧图标组与字数圆环挤成「草…」。
            draftStatusLabel.text = "已保存"
            draftStatusLabel.textColor = BearyColors.blue
            draftStatusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        } else if level == 1 {
            draftStatusLabel.text = "已保存，图片还没上传完"
            draftStatusLabel.textColor = BearyColors.blue
            draftStatusLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        } else {
            draftStatusLabel.text = "草稿保存失败"
            draftStatusLabel.textColor = BearyColors.destructiveText
            draftStatusLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        }
        // 窄屏 5 项之 3：独立行文案与工具行组同源（级别逻辑、文案、颜色一处定，
        // 这里只同步显示值；显隐由 applyDraftStatusToolbarFit 按级别统一分流）。
        draftStatusBannerLabel.text = draftStatusLabel.text
        draftStatusBannerLabel.textColor = draftStatusLabel.textColor
        applyDraftStatusToolbarFit()
        if animated {
            // A4：最新一版落盘后，图标与文字原位淡变 0.18s（与 :3820/:3847
            // 同款缓动；beginFromCurrentState 使新输入改写状态行时不与淡入打架）。
            // 减动效门控：减动效开时不播淡入，直接落终值 alpha = 1。
            if BearyMotion.animated(true) {
                draftStatusIcon.alpha = 0
                draftStatusLabel.alpha = 0
                draftStatusBannerLabel.alpha = 0
                UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: {
                    self.draftStatusIcon.alpha = 1
                    self.draftStatusLabel.alpha = 1
                    self.draftStatusBannerLabel.alpha = 1
                })
            } else {
                draftStatusIcon.alpha = 1
                draftStatusLabel.alpha = 1
                draftStatusBannerLabel.alpha = 1
            }
        }
    }

    /// 窄屏 5 项之 3：独立行显隐＋工具行顶锚两档切换。只在翻转时改约束，
    /// 每轮布局重入（viewDidLayoutSubviews → applyDraftStatusToolbarFit）
    /// 同值不重设、不成环；翻转时工具栏高变了，重算 sheet 高。
    private func setDraftStatusBannerVisible(_ visible: Bool) {
        // 守门读法：isHidden == visible 恰是“尚未到达目标态”
        // （要显示时当前正隐藏、要隐藏时当前正显示），已到达则直接返回。
        guard draftStatusBanner.isHidden == visible else { return }
        draftStatusBanner.isHidden = !visible
        draftStatusBannerHeightConstraint?.isActive = !visible
        toolbarToolRowTopToSeparatorConstraint?.isActive = !visible
        toolbarToolRowTopToBannerConstraint?.isActive = visible
        updatePreferredContentSize()
    }

    /// 窄屏 5 项之 3：独立行重试入口。口径与 #495 草稿失败留页＋再点关闭重试
    /// 一致：只重跑同一条 saveDraftNow——draftId／clientReq 不换、不另写落盘
    /// 路径、不绕级别判定；成功后完成回调经 updateDraftStatusLabel 刷新级别
    /// （成功则独立行自动收起、回到工具行已保存态），失败仍留页、独立行与
    /// 文案不变。唯一区别是本钮不关闭页面（用户点的是重试，不是关闭）；
    /// #495 的关闭重试路径本身一字不动。
    /// P1-8：本钮只用于写盘失败（level 0，独立行只在该级别显示本钮）——
    /// 图片未保存（level 1）时重跑 saveDraftNow 也救不回图（保存不上传，
    /// key 为空的图仍未上传完），不声称重传图片；失败图点图片重试上传（见 didTapImageItem）。
    @objc private func didTapDraftStatusRetry() {
        saveDraftNow()
    }

    /// D4：工具行间距自适应。fixedWidth 是工具行里除 6 段工具间距外的固定总宽
    /// （7×24 图标 + 表情→圆环 8 + 圆环组 + 尾部草稿组）；containerWidth 是容器宽。
    /// 20 间距装得下就返回 20；装不下时收窄到刚好装下，下限 12——320 宽、字数超限
    /// （圆环组约 59）只留对勾态时固定部分约 250，(288−250)/6 ≈ 6.3 < 12，装不下，
    /// 走独立行兜底（见 applyDraftStatusToolbarFit）。
    private func adaptiveToolbarToolRowSpacing(fixedWidth: CGFloat, containerWidth: CGFloat) -> CGFloat {
        let available = containerWidth - fixedWidth
        guard available < 6 * 20 else { return 20 }
        return max(12, available / 6)
    }

    /// D4：尾部草稿组当前实际占宽——隐藏时 0；只留对勾时 15；带文案时 15 + gap 5 + 文案宽。
    private func draftStatusGroupWidth() -> CGFloat {
        guard !draftStatusGroup.isHidden else { return 0 }
        if draftStatusLabel.isHidden { return 15 }
        return 15 + 5 + draftStatusLabel.intrinsicContentSize.width
    }

    /// U3：工具行间距与七钮横向热区联动。热区横向扩量 = 间距 / 2 时，
    /// 相邻热区宽 = 24 + 间距 = 中心距，恰好相接、不互叠（间距 20 → 扩 10、
    /// 热区 44；间距 12 → 扩 6、热区 36）。只改热区 cap，不改视觉帧；间距每次变更都经本函数，
    /// cap 与间距同步（cap 赋值不触发布局，可每轮直设）。
    /// D4（2026-11-10，Li 新授权）：间距正常保持 20；仅当工具行在 20 间距下
    /// 装不下容器时才收窄（下限 12），cap 随间距同步收，故不重现第 7 轮的热区重叠。
    private func setToolbarToolRowSpacing(_ spacing: CGFloat, in toolRow: UIStackView) {
        if toolRow.spacing != spacing { toolRow.spacing = spacing }
        let cap = max(0, spacing / 2)
        // 热区 cap 只给除末钮外的 6 个钮：末钮右侧是字数圆环（不可点），左侧邻钮已 cap，两边都不叠。
        for button in [imageToolButton, videoToolButton, quoteToolButton, locationToolButton, recipientToolButton, tagToolButton] {
            button.maxSideExpansion = cap
        }
    }

    /// 109：草稿状态在工具栏里的宽度适配（只动 lvl2 文案显隐，不动图标与圆环）。
    /// D4：工具间距正常 20；仅当 20 间距下装不下容器时自适应收窄（下限 12），
    /// 字数环本身永不隐藏；窄屏仍由文案显隐兜底。
    /// 390 宽：容器 358，7×24 图标 + 6 段工具间距 20 + 表情→圆环 8 + 圆环 18
    /// + 状态组（对勾 15 + gap 5 + 文案约 39）= 约 373，20 间距下装不下，
    /// 间距自适应收到约 17.5，完整排下「✓ 已保存」。
    /// 320 宽：容器 288，只留对勾态、字数未超限 = 7×24 + 6×12 + 8 + 18 + 15 = 281 ≤ 288，
    /// 间距约 13.2 装下；字数超限（圆环组约 59）时只留对勾也需约 322 > 288，
    /// 草稿状态改走工具栏上方独立行（完整文案、不带重试钮），工具行组隐藏；
    /// 文案排不下时兜底只留对勾（文案隐藏），绝不留半截字加省略号；
    /// 宽回升时文案自动恢复（viewDidLayoutSubviews 每轮重算，同值不重设、不成环）。
    /// 窄屏 5 项之 3：全部状态共用本函数分流，不再只有 level 2 走适配、
    /// level 1／0 直接恢复间距任由截断——level 0／1 改走工具栏上方独立行
    /// （完整文案＋重试钮，工具行组同步隐藏、工具行间距按自适应口径），level 2
    /// 一般走下方原口径，只留对勾在最小间距下仍装不下时也改走独立行；
    /// 编辑态／无级别时独立行隐藏、间距按自适应口径。
    private func applyDraftStatusToolbarFit() {
        // 工具行改存引用（buildToolbarRow 赋值）；回退旧查找时须跳过独立行
        // （它也是 toolbarContainer 的 UIStackView 子项，first 会误取它）。
        let toolRow: UIStackView
        if let stored = toolbarToolRow {
            toolRow = stored
        } else if let found = toolbarContainer.subviews.first(where: { $0 is UIStackView && $0 !== draftStatusBanner }) as? UIStackView {
            toolRow = found
        } else {
            return
        }
        let width = toolbarContainer.bounds.width
        guard width > 0 else { return }
        // 109-fix：CGFloat(整数算式) + CGFloat 的混合表达式曾让 CI 编译器报
        // “unable to type-check in reasonable time”——改拆成显式 CGFloat 分步算式。
        // 圆环组实测宽：空文案时圆环与数字双隐藏 → 0；未超限只留圆环 → 18；
        // 超限红字显形 → 18 + 组内 6 + 数字宽。旧口径恒按 18 算，空文案时多估、文案藏得偏早。
        // D4：圆环组宽三路共用——间距自适应按它算固定部分，字数环本身永不隐藏。
        let charGroupWidth: CGFloat
        if charRingView.isHidden && charCountLabel.isHidden {
            charGroupWidth = 0
        } else if charCountLabel.isHidden {
            charGroupWidth = 18
        } else {
            charGroupWidth = 18 + 6 + charCountLabel.intrinsicContentSize.width
        }
        guard let level = draftStatusLevel, !isEditMode else {
            setDraftStatusBannerVisible(false)
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: 7 * 24 + 8 + charGroupWidth + draftStatusGroupWidth(), containerWidth: width), in: toolRow)
            return
        }
        if level == 0 || level == 1 {
            // 任务2：草稿保存反馈放固定位置——文案常驻工具行右端
            // （与“保存中…”/“已保存”同一位置），不再随级别跳到独立行；
            // 独立行只在文案放不下（窄屏）时补全文案，level 0 时另带重试钮。
            // 0/1 级图标隐藏（网页同款），尾部只剩文案宽；放不下时工具行只留空位。
            if draftStatusGroup.isHidden { draftStatusGroup.isHidden = false }
            let labelWidth = draftStatusLabel.intrinsicContentSize.width
            // 7 钮口径（#1950 标签钮计入）：7×24 图标＋6 段工具间距 20＋引用→圆环 8＋圆环组。
            let withoutLabel: CGFloat = 7 * 24 + 6 * 20 + 8 + charGroupWidth
            let labelFits = width >= withoutLabel + labelWidth
            draftStatusLabel.isHidden = !labelFits
            draftStatusBannerLabel.isHidden = labelFits
            // P1-8：重试钮只用于写盘失败（level 0）。level 1（文字已保存，图片未保存）
            // 时重跑 saveDraftNow 也救不回图（保存不上传，key 为空的图仍未上传完），不露重试钮；
            // 失败图点图片重试上传（见 didTapImageItem），上传中图等传完自动进下一次保存。
            draftStatusRetryButton.isHidden = (level != 0)
            setDraftStatusBannerVisible(level == 0 || !labelFits)
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: 7 * 24 + 8 + charGroupWidth + (labelFits ? labelWidth : 0), containerWidth: width), in: toolRow)
            return
        }
        // level 2：文案显隐与分流按最小间距 12 判定——12 下装得下文案就显文案、
        // 间距自适应收窄兜底；只留对勾在 12 下仍装不下时，草稿状态改走独立行。
        let labelWidth = draftStatusLabel.intrinsicContentSize.width
        // 只留对勾态在最小间距下的定宽：7×24 图标 + 6 段工具间距 12 + 表情→圆环 8
        // + 圆环组 + 对勾 15；spacer 两侧自定义间距为 0、spacer 本身吸 slack，不进算式。
        let withoutLabel: CGFloat = 7 * 24 + 6 * 12 + 8 + charGroupWidth + 15
        if width >= withoutLabel + 5 + labelWidth {
            // 文案在最小间距下装得下：独立行收起，工具行组恢复显示、文案显示，
            // 间距按自适应口径（12…20）收窄兜底。
            setDraftStatusBannerVisible(false)
            if draftStatusGroup.isHidden { draftStatusGroup.isHidden = false }
            if draftStatusLabel.isHidden { draftStatusLabel.isHidden = false }
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: 7 * 24 + 8 + charGroupWidth + 15 + 5 + labelWidth, containerWidth: width), in: toolRow)
        } else if width >= withoutLabel {
            // 只留对勾在最小间距下装得下：独立行收起，工具行组恢复显示、文案隐藏，
            // 间距按自适应口径收窄兜底。
            setDraftStatusBannerVisible(false)
            if draftStatusGroup.isHidden { draftStatusGroup.isHidden = false }
            if !draftStatusLabel.isHidden { draftStatusLabel.isHidden = true }
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: 7 * 24 + 8 + charGroupWidth + 15, containerWidth: width), in: toolRow)
        } else {
            // 只留对勾在最小间距下仍装不下：草稿状态改走工具栏上方独立行
            // （完整文案、不带重试钮——level 2 不是写盘失败），工具行组隐藏、
            // 不再与图标抢宽；工具行间距仍按自适应口径（只剩图标＋圆环）。
            draftStatusRetryButton.isHidden = true
            if !draftStatusGroup.isHidden { draftStatusGroup.isHidden = true }
            setDraftStatusBannerVisible(true)
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: 7 * 24 + 8 + charGroupWidth, containerWidth: width), in: toolRow)
        }
    }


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
    }

    /// 已落字正文：全文去掉拼音组合串（marked range）后的部分。只作快照读取，
    /// 不改 textView、不调 unmarkText，组词中的输入法状态不受影响；
    /// 拼音未落字时这段就是空/只有已落字，发布与存草稿不会带出未落字拼音。
    private func committedContent() -> String {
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
    private func updateBodyEmojiOnlyFont() {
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
    private func rebuildTokenAttachmentSizesIfNeeded() {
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
    private func applyEffectiveBodyFont() {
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
    private func bodyParagraphStyle() -> NSMutableParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.7
        paragraph.lineBreakMode = .byCharWrapping
        return paragraph
    }

    private func setBodyAttributedText(_ plain: String?) {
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
    private func refreshInlineMoodImages() {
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
    private func clampedSelection(_ selection: NSRange, in length: Int) -> NSRange {
        let location = min(max(selection.location, 0), length)
        let end = min(max(selection.location + selection.length, location), length)
        return NSRange(location: location, length: end - location)
    }

    /// 是否含内联熊脸附件（主题切换重建的守门：无附件时跳过重建）。
    private func containsInlineMood(_ attributed: NSAttributedString?) -> Bool {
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
    private func containsInlineGIF(_ attributed: NSAttributedString?) -> Bool {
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
    /// 与 committedTextCount()（字数显示）同为排除 marked 的口径；发布 2000 上限
    /// 判定、空判定、草稿落盘均以它为准（发布侧 trim 沿用 D-G5，不再把首尾空白算进上限）。
    private func trimmedContent() -> String {
        return committedContent().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 落字数：拼音组合串（marked text，如未落字的 "nihao"）不计入字数——
    /// 组合串是输入法中间态，不是正文；textView.text 在组词期间已含组合串，
    /// 直接 count 会把 5 个字母算成字（录屏里 "nihao" 显示 6/2000 即 1 落字 + 5 字母）。
    /// 落字后 marked 为空，计数自然回到落字数（"你好" = 2）。占位显隐仍按全文
    /// （含组合串）算：组词中占位就该藏，不因落字数为 0 而复现。
    /// 扫查组：计量单位须与服务端一致——服务端与网页版均按 JS `.length`
    ///（UTF-16 码元数）判 2000 上限，Swift `.count` 是字素簇数：单个
    /// astral 表情占 1 簇、2 码元，表情多的正文会在客户端放行、服务端
    /// 400 content too long。故落字数直接取已落字串的 utf16.count；
    /// 纯中英文下与原值完全一致，圆环进度与超长红环口径随之对齐服务端。
    /// 与提交检查同口径：提交用去首尾空白后的 trimmedContent() 计长，
    /// 故计数器也取 trim 后的长度——旧口径用未 trim 长度，首尾空白会让
    /// 圆环读数与提交判定读数不同（如正文 1999 字加一串尾空格，圆环
    /// 已超红、提交却不判超限）；纯空白正文计 0，与提交“先写点什么”
    /// 的空判定一致。标题仍按码点计，两处单位不同是各自口径，不统一。
    private func committedTextCount() -> Int {
        return trimmedContent().utf16.count
    }

    /// 字数：圆环进度（数字已隐藏，只留圆环）；空时圆环隐藏，超字红环。
    private func updateCountLabel() {
        let count = committedTextCount()
        placeholderLabel.isHidden = !textView.text.isEmpty
        if count == 0 {
            charRingView.isHidden = true
            charCountLabel.isHidden = true
            return
        }
        charRingView.isHidden = false
        let ratio = min(1.0, CGFloat(count) / CGFloat(BearyComposerViewController.bodyLimit.value))
        charProgressLayer?.strokeEnd = ratio
        if BearyComposerViewController.bodyLimit.isOverLimit(count: count) {
            charProgressLayer?.strokeColor = BearyColors.red.cgColor
            // 审计-编辑器详情：超限时数字不再隐藏——只显红环用户算不出超了
            // 多少；未超限时仍只留圆环（原口径不动）。
            charCountLabel.text = "\(count)"
            charCountLabel.textColor = BearyColors.destructiveText
            charCountLabel.isHidden = false
        } else {
            charProgressLayer?.strokeColor = BearyColors.blue.cgColor
            charCountLabel.isHidden = true
        }
    }

    private func hasUploadingImage() -> Bool {
        for item in imageItems {
            if item.uploading {
                return true
            }
        }
        return false
    }

    /// 未上传完的图片数：key 为空即还没上传完（上传中／失败同计；
    /// 本地文件完整的图已随 localFile 进草稿，见 saveDraftNow 组装处）。
    private func unsavedImageCount() -> Int {
        imageItems.filter { $0.key == nil }.count
    }

    private func updatePublishState() {
        // C11：超长时发布钮保持可用（不禁用），点发布时 toast 报当前字数。
        // 2026-11-14（132 真机）：新建态上传中不再禁用发布钮——#1451 口径是点发布
        // 即退编辑器、图片由发布中心在后台续传；“上传中仍禁用”是回归，发布钮
        // 被上传堵住、底部 pill 也永远等不到交接。编辑态保留该门：PUT 直接发
        // uploadedImageKeys()，没传完的图不在 keys 里，发出去会把这张图从日记里
        // 丢掉，故编辑态仍须等传完（或删图）再保存。
        // U13 改真禁用（2026-11-03 Li 定，旧“视觉置灰但可点、点按给‘先写点什么’”口径作废）：
        // 去空白后正文为空时按钮真禁用，有图也一样；空态下点按无反应、无提示。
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
        publishButton.isEnabled = !isPublishing && !isClosing && !isDraftExitSaving && !uploadGate && !editQuoteFetchFailed && !editQuoteFetchInFlight && !editOriginFrozen && !trimmedContent().isEmpty && editDirty
        refreshPublishAppearance()
        refreshPublishBusyState()
        refreshPublishingInputFreeze()
        // 任务2：正文空/非空翻转即“正在写/准备发布”翻转，发布行显隐同步变。
        refreshPublishVisibilityRow()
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
    private func refreshPublishingInputFreeze() {
        // 发布在途与关闭保存期间同冻——正文/标题只读
        // （UITextView 不可编辑时仍可选区复制），各入口钮同禁。
        let frozen = isPublishing || isDraftExitSaving || isClosing || editOriginFrozen
        textView.isEditable = !frozen
        headlineField.isEditable = !frozen
        // 100 包编辑器面修法：发布在途时可见性钮亦冻结——此前冻结清单
        // 漏了它，在途点钮只改旗标不改已发送值（快照已在请求
        // 前捕获 publishVisibility），视觉上“切成功了”实则无效。
        // 2026-10-31：限时开关已删，钮冻结只看在途态（限时态本身不再锁钮，菜单仍可点开重选）。
        visibilityButton.isEnabled = !frozen
        // P1-14：冻结清单补齐全部入口——草稿 pill、引用钮、已选 Chip（写给）、
        // @ 清除、引用卡 ×（含已删行“移除”）；其余入口见下。
        draftPillButton.isEnabled = !frozen
        // 窄屏 5 项之 3：独立行重试钮同属发布冻结清单——在途点重试会与
        // 发布流程并发写同一篇草稿，冻结与工具栏其他入口同口径恢复。
        draftStatusRetryButton.isEnabled = !frozen
        quoteToolButton.isEnabled = !frozen
        recipientChipButton.isEnabled = !frozen
        recipientClearButton.isEnabled = !frozen
        quoteCardRemoveButton.isEnabled = !frozen
        quoteDeletedRemoveButton.isEnabled = !frozen
        emoteToolButton.isEnabled = !frozen
        recipientToolButton.isEnabled = !frozen
        // 底部元信息行定位钮同理补齐（其 handler 本就有 isPublishing 第二道守卫，此处是第一道禁用）。
        headlineClearButton.isEnabled = !frozen
        headlineClearHitButton.isEnabled = !frozen
        locationToolButton.isEnabled = !frozen
        locationMetaButton.isEnabled = !frozen
        imageUndoButton.isEnabled = !frozen
        imageToolButton.isEnabled = !frozen
        videoToolButton.isEnabled = !frozen
        videoItem?.removeButton.isEnabled = !frozen
        videoItem?.retryButton.isEnabled = !frozen
        for item in imageItems {
            item.removeButton.isEnabled = !frozen
            item.container.isUserInteractionEnabled = !frozen
        }
    }

    /// 发布/保存中态（E3-4）：标题改“发布中…”/“保存中…”+ 发送图标位转 spinner；
    /// 非发布中时恢复标题与发送图标。按钮本身在发布中保持禁用（防重发）。
    private func refreshPublishBusyState() {
        if isPublishing {
            publishButton.setTitle(isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing, for: .normal)
            publishButton.setImage(nil, for: .normal)
            publishButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: Self.publishSpinnerTitleInset, bottom: 0, right: 0)
            publishRingView.isHidden = false
            BearyIconMotion.startSpin(on: publishRingView, duration: 0.9, key: "bearyPublishSpin")
        } else {
            publishButton.setTitle(isEditMode ? "保存" : "发布", for: .normal)
            publishButton.setImage(BearyIconImages.image(named: "icon_send", pointSize: 24), for: .normal)
            publishButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 0)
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
    private func didSelectGIF(_ key: String) {
        guard let rand = BearyGIF.randKey(from: key) else { return }
        prefetchGIFFirstFrame(key: key)
        insertGIFAttachmentAtCursor(key: key, randKey: rand)
    }

    /// 自定义心情图首帧预取（编辑器里只显首帧）：缩略图到站后记缓存，若该图仍在
    /// 文中，重建一次把占位换成首帧（GIF 与常规图同款，缩略图都是 JPEG）。
    private func prefetchGIFFirstFrame(key: String) {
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
    private func didTapUploadGIF() {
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
    private func handleGIFPickerResults(picker: PHPickerViewController, results: [PHPickerResult]) {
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
    private func finishGIFUpload(data: Data) {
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
                            if error.isStorageQuotaExceeded {
                                self.showToast(message: NSLocalizedString("server_error.storage_quota_exceeded", comment: ""))
                            } else if case .server(let code, _) = error, code == "gif too large" {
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
    private func finishImageUpload(image: UIImage) {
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
                            if error.isStorageQuotaExceeded {
                                self.showToast(message: NSLocalizedString("server_error.storage_quota_exceeded", comment: ""))
                            } else if case .server(let code, _) = error, code == "too large" {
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
    private func insertGIFAttachmentAtCursor(key: String, randKey: String) {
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
    private func insertGIFAttachment(into textView: UITextView, randKey: String, firstFrame: UIImage?, font: UIFont) {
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
    private func referencedGifKeys() -> [String] {
        let text = headlineText + "\n" + committedContent()
        return inlineGifKeys.filter { key in
            guard let rand = BearyGIF.randKey(from: key) else { return false }
            return text.contains("[gif:\(rand)]")
        }
    }

    /// 9 张上限的剩余名额：只数照片条（自定义表情不占名额，2026-11-20 Li 定）。
    private func remainingImageSlots() -> Int {
        Self.maxImages - imageItems.count
    }

    private func createImageItem(localImage: UIImage?, key: String?, uploading: Bool, localFile: String?, failed: Bool) -> ComposerImageItem {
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
        failStack.spacing = 3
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
        removeButton.layer.cornerRadius = 11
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
        // 审计-编辑器详情：新建即上传态的项，× 同为取消入口。
        removeButton.accessibilityLabel = uploading ? "取消上传" : "删除图片"
        return item
    }

    // MARK: - 上传状态（上传中 / 已传 / 失败三态；失败只亮红底重试块，不弹框）

    private func markUploading(_ item: ComposerImageItem) {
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
    private func updateUploadProgress(for item: ComposerImageItem, generation: Int, sent: Int64, expected: Int64) {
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

    private func markUploaded(_ item: ComposerImageItem, key: String) {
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

    private func markFailed(_ item: ComposerImageItem) {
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
    private func refreshAttachmentAccessibilityLabels() {
        for (index, item) in imageItems.enumerated() {
            item.removeButton.accessibilityLabel = item.uploading ? "取消上传 \(index + 1)" : "删除图片 \(index + 1)"
        }
    }

    @objc private func didTapImageItem(_ gesture: UITapGestureRecognizer) {
        guard let tappedView = gesture.view else { return }
        for item in imageItems {
            if item.container === tappedView {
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
                return
            }
        }
    }

    /// C11：裁剪源解析：优先本地原图，其次条内图。
    private func openCropEditorForImageItem(_ item: ComposerImageItem) {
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

    private func insertImageItem(_ item: ComposerImageItem) {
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
    private func cancelUpload(for item: ComposerImageItem) {
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        item.uploadTask?.cancel()
        item.uploadTask = nil
        item.uploadGeneration += 1
        item.uploadAccountId = nil
    }

    private func removeImageItem(_ item: ComposerImageItem) {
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
    private func deleteImageItemWithUndo(_ item: ComposerImageItem) {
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

    @objc private func didTapUndoRemovedImage() {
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

    private func restartUploadForRestoredItem(_ item: ComposerImageItem) {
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
    private func commitPendingRemoval() {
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

    private func refreshImageUndoBar() {
        let visible = pendingRemovedImage != nil
        imageUndoBar.isHidden = !visible
        refreshTransientBarContainer()
    }

    /// 浮层容器显隐：撤销条藏起时容器藏起；出现时淡入＋上滑
    ///（减动效或未进窗口时直设终值；条已不在内容栈，不再改内容高）。
    private func refreshTransientBarContainer() {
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

    @objc private func didTapRemoveImage(_ sender: UIButton) {
        for item in imageItems {
            if item.removeButton == sender {
                // C11：不再直接删，改删后 10 秒撤销（见 deleteImageItemWithUndo）；
                // 提交后仍只去本地与 key 列表，不调服务端（孤 key 残留同旧口径）。
                deleteImageItemWithUndo(item)
                return
            }
        }
    }

    // MARK: - 裁剪调整（C11：点缩略图主体进页；确认替换、取消不动）

    /// Mantis 裁剪回调转接的持有：delegate 是 weak，须强持有直到回调跑完，
    /// 回调结束由 onFinished 清掉（见下方 presentCropEditor）。
    private var mantisCropHandler: BearyMantisCropHandler?

    private func presentCropEditor(for item: ComposerImageItem, source: UIImage) {
        // 磁盘读图是异步的：回到主线程时若已有弹窗在上（草稿箱等），不再叠页。
        if presentedViewController != nil { return }
        // Mantis 裁剪（3.1.1）：自由比例、可拖动，比例钮由库自带（原图／1:1／
        // 3:2／4:3／16:9 等）；确认先退场再回调；回调体（applyCroppedImage）未动。
        // 新写与编辑日记同走本入口（isEditMode 只区分标题与发布文案），一次改完。
        let cropVC = BearyMantisCrop.makeFreeCropViewController(image: source)
        let handler = BearyMantisCropHandler(onCrop: { [weak self, weak item] cropped in
            guard let self = self, let item = item else { return }
            self.applyCroppedImage(cropped, to: item)
        }, onFinished: { [weak self] in
            self?.mantisCropHandler = nil
        })
        mantisCropHandler = handler
        cropVC.delegate = handler
        present(cropVC, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// 确认裁剪：先在后台编一次码（失败则原图原样不动、只 toast），成功后才替换预览、
    /// 清掉旧 key（旧 key 指向未裁剪原图，不可复用；孤 key 残留与移除同款已知可接受）、
    /// 删旧本地对、落盘新图、走与选图同一份 uploadPrepared 上传；取消则全程不碰原项。
    /// 编辑模式同款：新 key 进 uploadedImageKeys，保存走 PUT，不碰草稿流。
    private func applyCroppedImage(_ cropped: UIImage, to item: ComposerImageItem) {
        var stillThere = false
        for existing in imageItems {
            if existing === item {
                stillThere = true
            }
        }
        if !stillThere { return }
        let oldName = item.localFile
        // A6：裁剪确认时固定账号与草稿 ID——后台落盘、删旧对与回填一律用这份身份。
        let pickAccountId = BearyDraftStore.currentAccountId
        let pickDraftId = currentDraftId
        imagePrepQueue.async { [weak self, weak item] in
            guard let full = BearyImagePrep.jpegData(cropped, maxSide: 1600, quality: 0.92),
                  let thumb = BearyImagePrep.thumbData(cropped, maxSide: 480) else {
                DispatchQueue.main.async {
                    self?.showToast(message: "裁剪保存失败，原图未改")
                }
                return
            }
            let saved = BearyDraftImageStore.save(fullData: full.data, thumbData: thumb, forAccount: pickAccountId)
            DispatchQueue.main.async {
                guard let self = self, let item = item else {
                    // 项已不在：本次落盘的临时文件清掉，不留孤文件。
                    if let saved = saved {
                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                    }
                    return
                }
                var stillThere = false
                for existing in self.imageItems {
                    if existing === item {
                        stillThere = true
                    }
                }
                if !stillThere {
                    if let saved = saved {
                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                    }
                    return
                }
                if let saved = saved {
                    // A6：回填只认裁剪时固定的身份——切号/切篇后不把新图引用写进别的草稿，
                    // 本次临时文件直接清理（旧图、旧 key、旧预览一律不动）。
                    if BearyDraftStore.currentAccountId != pickAccountId || (pickDraftId != nil && self.currentDraftId != pickDraftId) {
                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                        return
                    }
                    // 落盘成功才替换预览、清旧 key、删旧本地对（旧 key 指向未裁剪
                    // 原图，不可复用；孤 key 残留与移除同款已知可接受）。
                    // 裁剪同样丢实况：帧已变，旧视频不再对应新帧，继续带旧视频
                    // 会播出与静态帧对不上的实况，故两字段同清、裁后按纯静态重传。
                    // B1：待传视频文件随旧本地对一起删（deletePair 按同 stem
                    // 删 mov，见 BearyDraftImageStore），字段与缺失旗标同清。
                    item.imageView.image = cropped
                    item.key = nil
                    item.liveVideoData = nil
                    item.liveVideoKey = nil
                    item.liveVideoFile = nil
                    item.liveVideoMissing = false
                    item.failed = false
                    item.localFile = saved
                    // 裁剪出的是新渲染图，无原图可保——方式定为压缩，
                    // 清原图引用，随后仍按现有路立即压缩上传。
                    item.uploadMode = .compressed
                    item.originalFile = nil
                    item.originalBytes = nil
                    item.originalOversize = false
                    item.fellBackFromOriginal = false
                    if let oldName = oldName, oldName != saved {
                        // P2-11：旧图走后台队列删（新图已替换进 imageItems，
                        // 随后 saveDraftNow 按替换后状态落盘）。
                        BearyDraftImageStore.deletePairsIfUnreferencedAsync([oldName], excludingDraftId: self.currentDraftId, forAccount: self.composerOriginAccountId ?? BearyDraftStore.currentAccountId)
                    }
                } else {
                    // P1-19：落盘失败时旧文件、旧 key、旧预览一律不动，只 toast，
                    // 不删原图、不走上传——失败的裁剪不丢原图。
                    self.showToast(message: "裁剪保存失败，原图未改")
                    return
                }
                if self.isEditMode {
                    self.markUploading(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                    // R22-#6：裁剪重传同样先发令牌：编码期间删图作废令牌后，
                    // 编码完成也不起传。
                    let token = self.issueUploadToken(for: item)
                    self.imagePrepQueue.async { [weak self, weak item] in
                        self?.uploadPrepared(for: item, token: token, full: full, thumbData: thumb, image: cropped)
                    }
                } else {
                    // 新模型：裁剪只换本地文件，不上传；发布时统一上传。
                    self.saveDraftNow()
                    self.updatePublishState()
                }
            }
        }
    }

    @objc private func didTapAddImage() {
        // P2：9 图上限到达时不再完全静默，给 toast（不改按钮置灰口径）。
        // 9 张只数照片条，自定义表情不占名额（2026-11-20 Li 定；发布时
        // 服务端同口径，内联 [gif:] key 不进 9 张计数）。
        if imageItems.count >= BearyComposerViewController.maxImages {
            showToast(message: "最多 9 张图片")
            return
        }
        var config = PHPickerConfiguration()
        config.selectionLimit = remainingImageSlots()
        // 实况：filter 含 livePhotos，实况资产才能以 PHLivePhoto 取到视频部分；
        // 非实况资产仍走原 UIImage 路径（见 picker 分流），filter 本身不改上限与顺序。
        config.filter = .any(of: [.images, .livePhotos])
        config.selection = .ordered
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        // 自定义心情图分流：上传入口弹的相册走 handleGIFPickerResults（GIF 原始文件
        // 或常规图照片口径），不走下面照片/实况路。
        if gifPickerActive {
            handleGIFPickerResults(picker: picker, results: results)
            return
        }
        // 视频日记分流：视频钮弹的相册只收视频，走 handleVideoPickerResults，
        // 不走下面照片/实况路。
        if videoPickerActive {
            videoPickerActive = false
            handleVideoPickerResults(picker: picker, results: results)
            return
        }
        picker.dismiss(animated: BearyMotion.animated(true))
        for result in results {
            if imageItems.count >= BearyComposerViewController.maxImages {
                break
            }
            let provider = result.itemProvider
            // 实况分流：能取 PHLivePhoto 的资产先走实况路（视频部分经
            // PHAssetResource 导出 mov，静态帧仍走下面同款 JPEG 路径）；
            // 取不到 PHLivePhoto 的资产一律走原静态路，下面的静态分支一字不动。
            // 实况视频读不出 / 超 10MB 时占位项直接移除 + toast，不静默降级
            // 为静态图（降级需用户确认，本处不擅自加降级 UI，失败即不发实况）。
            if provider.canLoadObject(ofClass: PHLivePhoto.self) {
                let item = createImageItem(localImage: nil, key: nil, uploading: true, localFile: nil, failed: false)
                insertImageItem(item)
                // 上传画质：本项进待定批（压缩落盘＋原图取文件都 settled 才收尾定方式）。
                pendingChoiceAwaiting.append(item)
                pendingChoiceBatchItems.append(item)
                provider.loadObject(ofClass: PHLivePhoto.self) { [weak self, weak item] object, _ in
                    guard let livePhoto = object as? PHLivePhoto else {
                        DispatchQueue.main.async {
                            guard let self = self, let item = item else { return }
                            self.removeImageItem(item)
                            self.showToast(message: NSLocalizedString("composer.livephoto.unread_video_not_added", comment: ""))
                        }
                        return
                    }
                    let resources = PHAssetResource.assetResources(for: livePhoto)
                    guard let videoResource = resources.first(where: { $0.type == .pairedVideo }) else {
                        DispatchQueue.main.async {
                            guard let self = self, let item = item else { return }
                            self.removeImageItem(item)
                            self.showToast(message: NSLocalizedString("composer.livephoto.unread_video_not_added", comment: ""))
                        }
                        return
                    }
                    // R22 #9：实况视频流式写临时文件 + 提前截断——dataReceivedHandler
                    // 每收到一块就追加写盘、只记字节数，整段视频不再常驻内存；
                    // 累计超 10MB 立即取消资源请求，不等读完；临时文件只活到本次
                    // 读取结束，各出口都删。10MB 上限本身不动（仍是上传接受上限）。
                    let videoTempURL = FileManager.default.temporaryDirectory.appendingPathComponent("beary-live-\(UUID().uuidString).mov")
                    guard FileManager.default.createFile(atPath: videoTempURL.path, contents: nil),
                          let videoHandle = try? FileHandle(forWritingTo: videoTempURL) else {
                        DispatchQueue.main.async {
                            guard let self = self, let item = item else { return }
                            self.removeImageItem(item)
                            self.showToast(message: NSLocalizedString("composer.livephoto.read_failed_not_added", comment: ""))
                        }
                        return
                    }
                    var videoBytes = 0
                    var videoOverLimit = false
                    var videoRequestID: PHAssetResourceDataRequestID = 0
                    // iCloud 照片：默认 options 不允许联网，原图只在本地时才
                    // 读得出；开了「优化储存空间」的实况会直接读失败、整张图被
                    // 移除。显式允许联网（PHPicker 的 loadObject 本就自动下载，
                    // 这里须手动开），失败口径与 toast 不变。
                    let videoOptions = PHAssetResourceRequestOptions()
                    videoOptions.isNetworkAccessAllowed = true
                    videoRequestID = PHAssetResourceManager.default().requestData(for: videoResource, options: videoOptions, dataReceivedHandler: { chunk in
                        guard !videoOverLimit else { return }
                        videoHandle.write(chunk)
                        videoBytes += chunk.count
                        if videoBytes > BearyLivePhoto.maxVideoBytes {
                            videoOverLimit = true
                            try? FileManager.default.removeItem(at: videoTempURL)
                            PHAssetResourceManager.default().cancelDataRequest(videoRequestID)
                        }
                    }, completionHandler: { [weak self, weak item] error in
                        // 读盘在后台线程做（completionHandler 本就不在主线程）：
                        // 先关句柄再读文件，超限/失败/读完都删临时文件。
                        try? videoHandle.close()
                        let rawVideoData: Data? = videoOverLimit ? nil : try? Data(contentsOf: videoTempURL)
                        try? FileManager.default.removeItem(at: videoTempURL)
                        // R12C：上传前清掉 MOV 里的 GPS 位置元数据（见 BearyLivePhoto
                        // videoDataByStrippingLocation）：拍摄时定位会写进文件级
                        // QuickTime 元数据，原始字节原样上传会把经纬度存上服务端，
                        // 违背 Info.plist「只保存地点文字、不保存经纬度」的承诺；
                        // 只删位置项，配对用的 content-identifier 等其余元数据原样
                        // 保留。本处剥离后进内存的才是无 GPS 的字节：随后落盘
                        // （saveVideo）与上传（uploadPrepared）都只认这份数据。
                        // 剥离失败按读取失败处理，不把带 GPS 的原始字节发出。
                        let videoData: Data? = rawVideoData.flatMap { BearyLivePhoto.videoDataByStrippingLocation($0) }
                        let videoStripFailed = rawVideoData != nil && videoData == nil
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
                            if videoOverLimit {
                                self.removeImageItem(item)
                                self.showToast(message: NSLocalizedString("composer.livephoto.oversize_not_added", comment: ""))
                                return
                            }
                            if error != nil || videoStripFailed {
                                self.removeImageItem(item)
                                self.showToast(message: NSLocalizedString("composer.livephoto.read_failed_not_added", comment: ""))
                                return
                            }
                            guard let videoData = videoData, !videoData.isEmpty else {
                                self.removeImageItem(item)
                                self.showToast(message: NSLocalizedString("composer.livephoto.read_failed_not_added", comment: ""))
                                return
                            }
                            if videoData.count > BearyLivePhoto.maxVideoBytes {
                                self.removeImageItem(item)
                                self.showToast(message: NSLocalizedString("composer.livephoto.oversize_not_added", comment: ""))
                                return
                            }
                            item.liveVideoData = videoData
                            // 静态帧：与静态分支同款 UIImage 加载 + 编码落盘，
                            // 唯一差别是上传时附带 liveVideoData（见 uploadPrepared）。
                            provider.loadObject(ofClass: UIImage.self) { [weak self, weak item] stillObject, _ in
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
                                    guard let image = stillObject as? UIImage else {
                                        self.removeImageItem(item)
                                        return
                                    }
                                    item.imageView.image = image
                                    // A6：选图时固定账号与草稿 ID——后台落盘与回填一律用这份身份。
                                    let pickAccountId = BearyDraftStore.currentAccountId
                                    let pickDraftId = self.currentDraftId
                                    // 原图确认：与静态路同款——先落盘再取原图，不上传，等用户
                                    // 在确认弹窗里选了原图/压缩再传（见本块末尾）。
                                    // 令牌不在此处发：上传在用户选定方式后才发起（见 startUpload /
                                    // startOriginalUpload 的 issueUploadToken），编码期间删图由
                                    // stillThere 门 + notePickPrepFinished 兜底。
                                    // 实况路用 livePhoto 自带的 .photo 资源取原图（不用再取一次）；
                                    // 无 .photo 资源时按取不到计。
                                    let photoResource = resources.first(where: { $0.type == .photo }) ?? resources.first(where: { $0.type == .fullSizePhoto })
                                    self.imagePrepQueue.async { [weak self, weak item] in
                                        guard let full = BearyImagePrep.jpegData(image, maxSide: 1600, quality: 0.92),
                                              let thumb = BearyImagePrep.thumbData(image, maxSide: 480) else {
                                            DispatchQueue.main.async {
                                                guard let self = self, let item = item else { return }
                                                self.markFailed(item)
                                                self.saveDraftNow()
                                                self.updatePublishState()
                                                self.notePickPrepFinished(item)
                                            }
                                            return
                                        }
                                        let saved = BearyDraftImageStore.save(fullData: full.data, thumbData: thumb, forAccount: pickAccountId)
                                        // B1：实况视频随静图落盘（与静图同 stem 的 <uuid>.mov，
                                        // 在 imagePrepQueue 上写盘，不占主线程；只写一次，
                                        // 之后 saveDraftNow 即带上 liveVideoFile，杀 App
                                        // 后仍可从草稿读回续传。写盘失败时 liveVideoFile
                                        // 留空，本轮仍凭内存 liveVideoData 上传。
                                        let videoFile: String?
                                        if let saved = saved, let videoData = item?.liveVideoData {
                                            videoFile = BearyDraftImageStore.saveVideo(data: videoData, forStill: saved)
                                        } else {
                                            videoFile = nil
                                        }
                                        // 原图取文件（异步回调，仍在后台）：需 still 名派生 .orig 名，
                                        // 故在压缩落盘之后；取不到/超限/格式不对都按已定口径落点，
                                        // 见 fetchOriginalPhotoResource 的 completion 语义。
                                        self?.fetchOriginalPhotoResource(photoResource) { [weak self, weak item] fetchedData, fetchedOversize in
                                            DispatchQueue.main.async {
                                                guard let self = self, let item = item else {
                                                    if let saved = saved {
                                                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                                                    }
                                                    return
                                                }
                                                var stillThere = false
                                                for existing in self.imageItems {
                                                    if existing === item {
                                                        stillThere = true
                                                    }
                                                }
                                                if !stillThere {
                                                    if let saved = saved {
                                                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                                                    }
                                                    self.notePickPrepFinished(item)
                                                    return
                                                }
                                                if item.localFile != nil {
                                                    // 准备期间用户已裁剪（裁剪已回填新文件并定为压缩）：
                                                    // 本批的旧编码结果不再回填，只记完成，不覆盖裁剪结果。
                                                    self.notePickPrepFinished(item)
                                                    return
                                                }
                                                // 收尾（视频回填 + 待定项停转圈 + 存草稿 + 记完成）：
                                                // 原图写盘走后台（见 applyOriginalData），取到原图时
                                                // 在 completion 里调同一份收尾，其余分支直接调；
                                                // 弱引用：准备期间删图由 removeImageItem 记完成（幂等），
                                                // 收尾不再碰已离页的项。
                                                let finishPrep = { [weak self, weak item] in
                                                    guard let self = self, let item = item else { return }
                                                    if let videoFile = videoFile {
                                                        item.liveVideoFile = videoFile
                                                    }
                                                    // 准备完成即停占位转圈：建项时的 uploading=true 只是
                                                    // “正在准备图片”占位、不是在途上传；已定为压缩的项
                                                    // 也须清掉，否则批收尾的 !item.uploading 门禁拦住它、
                                                    // 上传从不起传，圈永久转。真正上传由批收尾起传
                                                    //（startUpload → markUploading）重新置态。
                                                    self.markUploadIdle(item)
                                                    self.saveDraftNow()
                                                    self.updatePublishState()
                                                    self.notePickPrepFinished(item)
                                                }
                                                if let saved = saved {
                                                    // A6：回填只认选图时固定的身份——切号/切篇后不把引用写进别的草稿，
                                                    // 本次临时文件直接清理。
                                                    if BearyDraftStore.currentAccountId != pickAccountId || (pickDraftId != nil && self.currentDraftId != pickDraftId) {
                                                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                                                        // 身份已变：本项只剩预览图可传，按压缩计。
                                                        item.uploadMode = .compressed
                                                        // 已定项也清占位上传态，否则批收尾跳过它、圈永久转。
                                                        self.markUploadIdle(item)
                                                        self.notePickPrepFinished(item)
                                                        return
                                                    }
                                                    item.localFile = saved
                                                    // 原图落点（见 applyOriginalData）：≤5MB 才存 .orig、保持方式未定；
                                                    // 超限打标回落；格式不限（截图等任何格式都可原图）。
                                                    if let fetchedData = fetchedData {
                                                        self.applyOriginalData(fetchedData, for: item, stillName: saved, completion: finishPrep)
                                                    } else if fetchedOversize {
                                                        item.originalOversize = true
                                                        item.uploadMode = .compressed
                                                        item.fellBackFromOriginal = true
                                                        finishPrep()
                                                    } else {
                                                        item.uploadMode = .compressed
                                                        finishPrep()
                                                    }
                                                } else {
                                                    // 压缩落盘失败：无本地文件即无原图可存，按压缩计；
                                                    // 上传时走 startUpload 的重编兜底（见上传入口）。
                                                    item.uploadMode = .compressed
                                                    finishPrep()
                                                }

                                            }
                                        }
                                    }
                                }
                            }
                        }
                    })
                }
                continue
            }
            if !provider.canLoadObject(ofClass: UIImage.self) {
                continue
            }
            // 先按选择顺序占位建项（转圈态），加载完成后再填图上传：
            // 异步加载各图快慢不一，旧写法按完成顺序建项会打乱用户选图顺序。
            // 占位项计入 9 张上限，发布在上传完成前保持禁用，与原有联动一致。
            let item = createImageItem(localImage: nil, key: nil, uploading: true, localFile: nil, failed: false)
            insertImageItem(item)
            // 上传画质：本项进待定批（压缩落盘＋原图取文件都 settled 才收尾定方式）。
            pendingChoiceAwaiting.append(item)
            pendingChoiceBatchItems.append(item)
            provider.loadObject(ofClass: UIImage.self) { [weak self, weak item] object, _ in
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
                    guard let image = object as? UIImage else {
                        // 读不出图：占位项直接移除，不留转圈、不留误导的重试态。
                        self.removeImageItem(item)
                        return
                    }
                    item.imageView.image = image
                    // A6：选图时固定账号与草稿 ID——后台落盘与回填一律用这份身份。
                    let pickAccountId = BearyDraftStore.currentAccountId
                    let pickDraftId = self.currentDraftId
                    // 原图确认：先落盘再取原图，选完图立刻有本地文件、杀 App 也不丢图，
                    // 但不上传——等用户在确认弹窗里选了原图/压缩再传（见本块末尾）。
                    // 编码 + 落盘 + 取原图序列化全走后台队列，只编一次（旧写法落盘编一次、
                    // startUpload 又编一次）；主线程只填图与更新 UI。
                    // 令牌不在此处发：上传在用户选定方式后才发起（见 startUpload /
                    // startOriginalUpload 的 issueUploadToken），编码期间删图由
                    // stillThere 门 + notePickPrepFinished 兜底。
                    self.imagePrepQueue.async { [weak self, weak item] in
                        guard let full = BearyImagePrep.jpegData(image, maxSide: 1600, quality: 0.92),
                              let thumb = BearyImagePrep.thumbData(image, maxSide: 480) else {
                            DispatchQueue.main.async {
                                guard let self = self, let item = item else { return }
                                self.markFailed(item)
                                self.saveDraftNow()
                                self.updatePublishState()
                                self.notePickPrepFinished(item)
                            }
                            return
                        }
                        let saved = BearyDraftImageStore.save(fullData: full.data, thumbData: thumb, forAccount: pickAccountId)
                        // 原图取文件（异步回调，仍在后台）：需 still 名派生 .orig 名，
                        // 故在压缩落盘之后；取不到/超限/格式不对都按已定口径落点，
                        // 见 fetchOriginalFile 的 completion 语义。
                        self?.fetchOriginalFile(provider: provider) { [weak self, weak item] fetchedData, fetchedOversize in
                            DispatchQueue.main.async {
                                guard let self = self, let item = item else {
                                    if let saved = saved {
                                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                                    }
                                    return
                                }
                                var stillThere = false
                                for existing in self.imageItems {
                                    if existing === item {
                                        stillThere = true
                                    }
                                }
                                if !stillThere {
                                    if let saved = saved {
                                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                                    }
                                    self.notePickPrepFinished(item)
                                    return
                                }
                                if item.localFile != nil {
                                    // 准备期间用户已裁剪（裁剪已回填新文件并定为压缩）：
                                    // 本批的旧编码结果不再回填，只记完成，不覆盖裁剪结果。
                                    self.notePickPrepFinished(item)
                                    return
                                }
                                // 收尾（待定项停转圈 + 存草稿 + 记完成）：
                                // 原图写盘走后台（见 applyOriginalData），取到原图时
                                // 在 completion 里调同一份收尾，其余分支直接调；
                                // 弱引用：准备期间删图由 removeImageItem 记完成（幂等），
                                // 收尾不再碰已离页的项。
                                let finishPrep = { [weak self, weak item] in
                                    guard let self = self, let item = item else { return }
                                    // 准备完成即停占位转圈：建项时的 uploading=true 只是
                                    // “正在准备图片”占位、不是在途上传；已定为压缩的项
                                    // 也须清掉，否则批收尾的 !item.uploading 门禁拦住它、
                                    // 上传从不起传，圈永久转。真正上传由批收尾起传
                                    //（startUpload → markUploading）重新置态。
                                    self.markUploadIdle(item)
                                    self.saveDraftNow()
                                    self.updatePublishState()
                                    self.notePickPrepFinished(item)
                                }
                                if let saved = saved {
                                    // A6：回填只认选图时固定的身份——切号/切篇后不把引用写进别的草稿，
                                    // 本次临时文件直接清理。
                                    if BearyDraftStore.currentAccountId != pickAccountId || (pickDraftId != nil && self.currentDraftId != pickDraftId) {
                                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                                        // 身份已变：本项只剩预览图可传，按压缩计。
                                        item.uploadMode = .compressed
                                        // 已定项也清占位上传态，否则批收尾跳过它、圈永久转。
                                        self.markUploadIdle(item)
                                        self.notePickPrepFinished(item)
                                        return
                                    }
                                    item.localFile = saved
                                    // 原图落点（见 applyOriginalData）：≤5MB 才存 .orig、保持方式未定；
                                    // 超限打标回落；格式不限（截图等任何格式都可原图）。
                                    if let fetchedData = fetchedData {
                                        self.applyOriginalData(fetchedData, for: item, stillName: saved, completion: finishPrep)
                                    } else if fetchedOversize {
                                        item.originalOversize = true
                                        item.uploadMode = .compressed
                                        item.fellBackFromOriginal = true
                                        finishPrep()
                                    } else {
                                        item.uploadMode = .compressed
                                        finishPrep()
                                    }
                                } else {
                                    // 压缩落盘失败：无本地文件即无原图可存，按压缩计；
                                    // 上传时走 startUpload 的重编兜底（见上传入口）。
                                    item.uploadMode = .compressed
                                    finishPrep()
                                }

                            }
                        }
                    }
                }
            }
        }
    }

    /// 上传入口（重试/续传）：主线程只置上传态，编码 + base64 + 上传序列化走后台队列。
    private func startUpload(for item: ComposerImageItem, image: UIImage) {
        // B1：实况视频已丢的项不起传——无视频重传会把实况静默降级为静态，
        // 须用户重新选择；续传入口已跳过本态，此处是点图重试的第二道守卫。
        if item.liveVideoMissing {
            showToast(message: NSLocalizedString("composer.livephoto.reselect", comment: ""))
            return
        }
        // 上传画质：原图档的项走原图路（读 .orig、剥 GPS、按实测格式发）；
        // 压缩项走下文现有路（复用已落盘 JPEG 或重编）。
        // Plus 过期兜底：已非 Plus 时静默按压缩走，不改设置值。
        if item.uploadMode == .original, !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            item.uploadMode = .compressed
        }
        if item.uploadMode == .original {
            startOriginalUpload(for: item)
            return
        }
        markUploading(item)
        // 扫一遍同款（4c）：置上传态即改发布启用态，旧代码只在上传完成回调里
        // 同步，续传/重试起传后到完成前发布态是陈旧的（应禁用时仍显可用）。
        updatePublishState()
        // B4：重试/续传先复用已落盘的 JPEG——账号在主线程捕获（与读图同一身份），
        // 两份文件齐全时直接读已有字节与尺寸，不再对已压缩过的图重编一次。
        let retryAccountId = BearyDraftStore.currentAccountId
        let retryLocalFile = item.localFile
        // R22-#6：重试/续传入口同样先发令牌：编码期间删图作废令牌后，
        // 编码完成也不起传。
        let token = issueUploadToken(for: item)
        imagePrepQueue.async { [weak self, weak item] in
            if let retryLocalFile = retryLocalFile,
               let prepared = BearyDraftImageStore.existingPreparedJPEG(fullName: retryLocalFile, accountId: retryAccountId) {
                self?.uploadPrepared(for: item, token: token, full: prepared.full, thumbData: prepared.thumb, image: image, liveVideoData: item?.liveVideoData)
                return
            }
            // 旧草稿缺文件/读不出时走现有编码兜底。
            guard let full = BearyImagePrep.jpegData(image, maxSide: 1600, quality: 0.92),
                  let thumb = BearyImagePrep.thumbData(image, maxSide: 480) else {
                DispatchQueue.main.async {
                    guard let self = self, let item = item else { return }
                    self.markFailed(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                }
                return
            }
            // 重试/续传：实况项带上内存里的 liveVideoData 一起重传；静态项
            // liveVideoData 为 nil，uploadPrepared 内不附带视频，路径不动。
            self?.uploadPrepared(for: item, token: token, full: full, thumbData: thumb, image: image, liveVideoData: item?.liveVideoData)
        }
    }

    /// 用已编好的数据上传（调用方已在后台线程上；base64 与 BearyAPI 的 JSON 序列化
    /// 都发生在本线程，回调回主线程后只更新 UI 与落盘）。
    /// R22-#6：起传门控——编码完成后、建网络任务前，先校验发起时捕获的
    /// 令牌（代次）与所属账号（发起时绑定的鉴权账号 vs 当前鉴权账号）：
    /// 删图/取消已作废令牌、或切号后账号已变时一律不起传。校验与建任务
    /// 在上传锁内原子完成，取消无法插进两者之间；代次认领改在发起时
    /// （issueUploadToken），此处不再递增。
    private func uploadPrepared(for item: ComposerImageItem?, token: (generation: Int, accountId: Int?), full: (data: Data, w: Int, h: Int), thumbData: Data, image: UIImage, liveVideoData: Data? = nil, mimeType: String = "image/jpeg") {
        guard let item = item else { return }
        // dataURL 三件套的备齐见下文 BearyImageUploadAttempt.upload。
        // 门控 + 建任务原子段：锁内校验令牌与当前鉴权账号，通过才建任务
        // 并持有句柄；取消（同锁内作废令牌 + cancel 任务）无法插进校验与
        // 建任务之间，故删图后编码完成必不发起上传。实况超限口径在门控
        // 之后：已取消的项先由门控静默拦下，不再 toast、不改态。
        // 锁内只做整数校验与任务创建（authAccountId 的读走 authStateQueue，
        // 不回调编辑器，无死锁环；uploadImage 只建任务，不同步回主线程）。
        // 2026-11-14（132 真机）：门控失败不再一律静默丢弃——代次已变说明
        // 新一轮起传已接管本项状态，仍静默丢弃（新一轮的回包会清态）；代次
        // 未变（只是账号已变）时本项再无后续回包会来清态，静默丢弃即转圈
        // 永久卡住，须当场置失败、让用户可点图重试。
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        guard token.generation == item.uploadGeneration,
              token.accountId == nil || BearyAPI.shared.authAccountId == token.accountId else {
            if token.generation == item.uploadGeneration {
                DispatchQueue.main.async {
                    self.markFailed(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                }
            }
            return
        }
        // 实况上传失败口径（防静默降级）：视频超限在选图时已拒收，这里再守
        // 一道；上传失败、或回包缺 live_key（后端未上线/不匹配）时一律按失败
        // 处理——只亮图上红底重试块（超限另 toast 明说原因，其余失败不弹全局框），
        // 发布亦被失败图拦截，绝不把实况当静态图发出；点图重试走 startUpload，
        // 仍带 liveVideoData 重传。
        if let liveVideoData = liveVideoData, liveVideoData.count > BearyLivePhoto.maxVideoBytes {
            DispatchQueue.main.async {
                // uploadPrepared 入口已解包 item、self 本就是强引用，
                // 此处再 guard let 会因“非 Optional 不能条件绑定”编译失败，
                // 故直接用已解包的 item/self（与本函数其他同步段同款）。
                self.markFailed(item)
                self.showToast(message: NSLocalizedString("composer.livephoto.oversize_not_uploaded", comment: ""))
                self.saveDraftNow()
                self.updatePublishState()
            }
            return
        }
        let uploadGeneration = token.generation
        // F7：预上传字节进度接缩略图底边进度条（发布中心同款 uploadProgress
        // 接线；代次认领与完成回调同款，过期回调不写回新一轮的条）。
        item.uploadTask = BearyImageUploadAttempt.upload(full: full, thumbData: thumbData, liveVideoData: liveVideoData, mimeType: mimeType, uploadProgress: { [weak self, weak item] sent, expected in
            guard let self, let item else { return }
            self.updateUploadProgress(for: item, generation: uploadGeneration, sent: sent, expected: expected)
        }) { [weak self, weak item] result in
            DispatchQueue.main.async {
                guard let self = self, let item = item else { return }
                var stillThere = false
                for existing in self.imageItems {
                    if existing === item {
                        stillThere = true
                    }
                }
                // 代次门控：取消/删图/重传已推高代次时，过期回包直接丢弃，
                // 不得把旧 key 写回新一轮上传的项（9 图竞态即此类）。代次
                // 在上传锁内读、任务句柄在上传锁内清，与主线程取消/后台
                // 认领走同一同步边界。
                if !stillThere || uploadGeneration != self.lockedUploadGeneration(of: item) {
                    return
                }
                self.lockedClearUploadTask(of: item)
                switch result {
                case .success(let uploaded):
                    // 回包校验已在 BearyImageUploadAttempt 内完成：key 缺失、
                    // 附带实况时 liveKey 缺失都走 .failure（见函数头），
                    // 到这里 key 在、实况已落下，直接记成功态。
                    self.markUploaded(item, key: uploaded.key)
                    item.liveVideoKey = uploaded.liveKey
                    item.liveVideoData = nil
                    // B1：视频已在服务端，本地 mov 不再需要，随即删掉；
                    // 草稿随 scheduleDraftSave 重存为 liveVideoKey、
                    // 不再引用该文件。重存恰好失败又杀 App 的极窄
                    // 窗口里，旧版草稿仍指已删的 mov，恢复时按
                    // “视频已丢”提示重新选择，不静默变静态。
                    if let videoFile = item.liveVideoFile {
                        item.liveVideoFile = nil
                        BearyDraftImageStore.deleteVideo(videoFile)
                    }
                    // 原图已在服务端，本地 .orig 不再需要，随即删掉；
                    // 草稿随 scheduleDraftSave 重存，不再引用该文件。
                    if let originalFile = item.originalFile {
                        item.originalFile = nil
                        BearyDraftImageStore.deleteOriginal(originalFile)
                    }
                    item.imageView.image = image
                    self.scheduleDraftSave()
                    self.updatePublishState()
                case .failure(let failure):
                    // 失败只亮重试态：图留在条里，点图重试；不弹全局框、不删项。
                    // 实况与静态同口径——图上重试块已明说失败（发布时失败图拦截 toast 仍在）。
                    // 唯独存储已满例外：须 toast 明说原因（重试也一定失败，
                    // 用户须先删照片或找 Beary 团队加容量），否则原因不可见。
                    if case .network(let apiError) = failure, apiError.isStorageQuotaExceeded {
                        self.showToast(message: NSLocalizedString("server_error.storage_quota_exceeded", comment: ""))
                    }
                    self.markFailed(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                }
            }
        }
    }

    /// B1：恢复草稿的后台解码（restoreDraft 与 loadDraftFromBox 共用）：
    /// 静图按 localFile 解码（失败态不解码，重试点图时再读盘）；待传实况
    /// 视频按 liveVideoFile 读回内存——失败态的视频也要读（点图重试须带
    /// 上视频重传，否则失败的实况会被静默降级为静态重传）。
    /// liveVideoKey 已有时视频已在服务端，不读本地 mov。回调在主线程。
    private func decodeRestoredImages(_ images: [BearyDraftImageItem], accountId: Int? = BearyDraftStore.currentAccountId, completion: @escaping (_ decodedStills: [(name: String, image: UIImage?)], _ liveVideos: [(videoName: String, data: Data?)]) -> Void) {
        imagePrepQueue.async {
            var decoded: [(name: String, image: UIImage?)] = []
            var liveVideos: [(videoName: String, data: Data?)] = []
            for img in images {
                if img.state != .failed, let name = img.localFile {
                    decoded.append((name: name, image: BearyDraftImageStore.image(for: name, accountId: accountId)))
                }
                if img.liveVideoKey == nil, let videoName = img.liveVideoFile {
                    // R12C：旧版草稿落盘的 mov 仍带 GPS（本修之前未剥离）：恢复时
                    // 同样剥离后再进内存续传；剥离失败按读不到处理（data 为 nil →
                    // liveVideoMissing，提示重新选择），不把带 GPS 的旧文件发出。
                    // 已剥离过的文件走 helper 的无位置项快路径，原样返回，不重写。
                    let restoredVideo = BearyDraftImageStore.videoData(for: videoName, accountId: accountId).flatMap { BearyLivePhoto.videoDataByStrippingLocation($0) }
                    liveVideos.append((videoName: videoName, data: restoredVideo))
                }
            }
            DispatchQueue.main.async {
                completion(decoded, liveVideos)
            }
        }
    }

    /// B1：把解码结果填回图片条：静图填预览（解码失败且有 key 时退回远程
    /// 缩略图）；实况视频填回内存供续传，读不到的记 liveVideoMissing
    ///（保留预览、不自动续传、不静默降级）并提示重新选择。
    /// 调用方在填完后再调 resumePendingUploads。
    private func applyRestoredImages(decoded: [(name: String, image: UIImage?)], liveVideos: [(videoName: String, data: Data?)]) {
        for entry in decoded {
            for item in imageItems {
                if item.localFile == entry.name {
                    if let image = entry.image {
                        item.imageView.image = image
                    } else if let key = item.key,
                              let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                        item.imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 84 * UIScreen.main.scale)
                    }
                }
            }
        }
        var missing = false
        for entry in liveVideos {
            for item in imageItems {
                if item.liveVideoFile == entry.videoName {
                    if let data = entry.data {
                        item.liveVideoData = data
                    } else {
                        item.liveVideoMissing = true
                        missing = true
                    }
                }
            }
        }
        if missing {
            showLiveVideoMissingToast()
        }
    }

    /// 重开编辑器时续传：有本地文件、无 key、非失败态的项自动重新上传。
    /// 失败态的项不自动续传，等用户点图重试；本地文件读不出的项置失败态。
    /// B1：实况视频已丢的项（liveVideoMissing）不自动续传——无视频重传
    /// 会把实况静默降级为静态，须用户重新选择。
    /// 一律后台读盘解码（不复用条内图：解码失败时条内可能是远程缩略图，复用会把
    /// 缩略图当原图上传）。
    /// 新模型：新建态不续传——本地图只存本地，发布时由发布中心统一上传。
    private func resumePendingUploads() {
        guard isEditMode else { return }
        let pending = imageItems
        for item in pending {
            if item.key != nil || item.uploading || item.failed || item.liveVideoMissing {
                continue
            }
            // 未定方式的项不自动续传——方式在选图收尾或草稿恢复时已定；
            // 万一仍为 nil，跳过，等下次恢复定方式后再续传。
            if item.uploadMode == nil {
                continue
            }
            guard let name = item.localFile else { continue }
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
                    }
                }
            }
        }
    }

    // MARK: - 上传画质（选完图后按设置定方式；2026-11-29 Li 定）

    /// 待传闲态：停转圈、露预览，不占上传态（发布钮不被 hasUploadingImage 锁死）；方式已定、等批收尾起传的项先闲置于此。
    private func markUploadIdle(_ item: ComposerImageItem) {
        item.uploading = false
        item.failView.isHidden = true
        item.imageView.isHidden = false
        item.imageView.alpha = 1.0
        item.spinner.stopSpinning()
        // F7：上传挂起（等发布时统一传）不亮进度条。
        item.uploadProgressValue = 0
        item.progressView.setProgress(0, animated: false)
        item.progressView.isHidden = true
        item.removeButton.accessibilityLabel = "删除图片"
        refreshAttachmentAccessibilityLabels()
    }

    /// 本批某项准备完成（压缩落盘＋原图取文件都 settled，或任一出口失败/
    /// 项被删）：从待定集里划掉；待定集空时收尾（见 finishPickBatchUploads）。
    /// 幂等：同一项多次调用只划一次；从未进待定集的项不触发收尾。
    private func notePickPrepFinished(_ item: ComposerImageItem) {
        var removed = false
        var kept: [ComposerImageItem] = []
        for existing in pendingChoiceAwaiting {
            if existing === item {
                removed = true
            } else {
                kept.append(existing)
            }
        }
        pendingChoiceAwaiting = kept
        guard removed else { return }
        if pendingChoiceAwaiting.isEmpty {
            finishPickBatchUploads()
        }
    }

    /// 批内全部准备完成后的收尾：先起传本批已定项（准备中已回落压缩的项）；
    /// 未定方式的项按设置里的上传画质定方式并起传；有超限项时 toast 一句。
    /// 计数只算仍在条里的项（准备中被删的项已不在 imageItems，不计入总数）。
    private func finishPickBatchUploads() {
        let batch = pendingChoiceBatchItems
        pendingChoiceBatchItems = []
        guard !batch.isEmpty else { return }
        let liveBatch = batch.filter { item in imageItems.contains { $0 === item } }
        var oversizeCount = 0
        for item in liveBatch where item.originalOversize {
            oversizeCount += 1
        }
        for item in batch {
            if item.key == nil, !item.uploading, !item.failed, item.uploadMode != nil,
               let image = item.imageView.image {
                startUpload(for: item, image: image)
            }
        }
        let undecided = liveBatch.filter { $0.key == nil && !$0.failed && $0.uploadMode == nil }
        if !undecided.isEmpty {
            applyUploadMode(BearyUploadQuality.modeForNewImage, for: undecided)
        }
        if oversizeCount > 0 {
            showToast(message: String(format: NSLocalizedString("composer.oversize_fallback", comment: ""), oversizeCount))
        }
    }

    /// 按设置定的方式逐项定模式并起传（起传经 startUpload 分流；原图档的
    /// Plus 门在那里把关，非 Plus 静默按压缩走）。
    private func applyUploadMode(_ mode: BearyUploadMode, for items: [ComposerImageItem]) {
        for item in items {
            guard item.key == nil, !item.failed, item.uploadMode == nil else { continue }
            item.uploadMode = mode
            if let image = item.imageView.image {
                startUpload(for: item, image: image)
            } else {
                markFailed(item)
            }
        }
        saveDraftNow()
        updatePublishState()
    }

    /// 原图起传：读 .orig、剥 GPS、按实测格式发；任一步失败 → 回落压缩并提示，
    /// 绝不发带 GPS 或格式不明的原图。可发格式见
    /// BearyImagePrep.originalUploadMimeTypes（与服务端 allowlist 同口径）；
    /// TIFF/DNG 服务端不收、mimeType 也认不出，仍回落压缩并提示。
    /// 读盘／剥 GPS／缩略图／base64 全走 imagePrepQueue（见 uploadPrepared），
    /// 主线程只读预览图、置上传态、发令牌；令牌先发（与压缩路 startUpload
    /// 同款）：准备期间删图／裁剪推高代次，后台完成后的 uploadPrepared 凭
    /// 令牌校验作废，不起传。
    private func startOriginalUpload(for item: ComposerImageItem) {
        if item.liveVideoMissing {
            showToast(message: NSLocalizedString("composer.livephoto.reselect", comment: ""))
            return
        }
        let previewImage = item.imageView.image
        let liveVideoData = item.liveVideoData
        let ownerAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId

        markUploading(item)
        updatePublishState()
        let token = issueUploadToken(for: item)
        imagePrepQueue.async { [weak self, weak item] in
            guard let self = self, let item = item else { return }
            var stripped: Data?
            var mime: String?
            var size: (width: Int, height: Int)?
            if let originalFile = item.originalFile,
               let rawData = BearyDraftImageStore.originalData(for: originalFile),
               let strippedData = BearyImagePrep.strippedGPSData(rawData),
               let detectedMime = BearyImagePrep.mimeType(of: strippedData),
               BearyImagePrep.originalUploadMimeTypes.contains(detectedMime),
               let pixelSize = BearyImagePrep.pixelSize(of: strippedData),
               pixelSize.width > 0, pixelSize.height > 0 {
                stripped = strippedData
                mime = detectedMime
                size = pixelSize
            }
            // 缩略图：复用已落盘的 480 thumb；读不到时从预览图现编。
            var thumbData: Data?
            if let name = item.localFile,
               let prepared = BearyDraftImageStore.existingPreparedJPEG(fullName: name, accountId: ownerAccountId) {
                thumbData = prepared.thumb
            }
            if thumbData == nil, let previewImage = previewImage {
                thumbData = BearyImagePrep.thumbData(previewImage, maxSide: 480)
            }
            guard let strippedData = stripped, let mimeType = mime, let pixelSize = size,
                  let thumb = thumbData, let previewImage = previewImage else {
                // 回落压缩：回主线程（UI 写 + 起传入口都在主线程）。
                DispatchQueue.main.async { [weak self, weak item] in
                    guard let self = self, let item = item else { return }
                    item.uploadMode = .compressed
                    item.fellBackFromOriginal = true
                    self.showToast(message: "原图处理失败，已按压缩上传")
                    if let image = item.imageView.image {
                        self.startUpload(for: item, image: image)
                    } else {
                        self.markFailed(item)
                        self.saveDraftNow()
                        self.updatePublishState()
                    }
                }
                return
            }
            // uploadPrepared 内做 base64（最大 5MB 原图 + 10MB 实况视频），
            // 与压缩路同款走 imagePrepQueue，不占主线程；令牌校验在内。
            self.uploadPrepared(for: item, token: token, full: (data: strippedData, w: pixelSize.width, h: pixelSize.height), thumbData: thumb, image: previewImage, liveVideoData: liveVideoData, mimeType: mimeType)
        }
    }

    /// 流式读原图资源（实况视频同款提前截断）：边收边写临时文件、只记字节数，
    /// 整段原图不常驻内存；累计超 maxOriginalBytes 立即取消请求。
    /// completion 在后台线程回调 (data, oversize)：超限时 data 为 nil、
    /// oversize 为 true；取不到/读失败时 data 为 nil、oversize 为 false。
    /// 临时文件只活到本次读取结束，各出口都删。
    private func fetchOriginalResourceData(_ resource: PHAssetResource, completion: @escaping (Data?, Bool) -> Void) {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("beary-original-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: tempURL) else {
            completion(nil, false)
            return
        }
        var totalBytes = 0
        var overLimit = false
        var requestID: PHAssetResourceDataRequestID = 0
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        requestID = PHAssetResourceManager.default().requestData(for: resource, options: options, dataReceivedHandler: { chunk in
            guard !overLimit else { return }
            handle.write(chunk)
            totalBytes += chunk.count
            if totalBytes > Self.maxOriginalBytes {
                overLimit = true
                try? FileManager.default.removeItem(at: tempURL)
                PHAssetResourceManager.default().cancelDataRequest(requestID)
            }
        }, completionHandler: { _ in
            try? handle.close()
            let data: Data? = overLimit ? nil : try? Data(contentsOf: tempURL)
            try? FileManager.default.removeItem(at: tempURL)
            completion(data, overLimit)
        })
    }

    /// 按 PHPicker 的 NSItemProvider 取原图文件（不走 PHAsset、不需相册权限）。
    /// 旧实现用 PHAsset.fetchAssets(withLocalIdentifiers:) 取原图，但 App 从未
    /// 请求过相册权限（只用 PHPicker 选图，不弹权限框），无权限时 fetch 直接
    /// 回空、每张静图都被静默定为压缩，确认弹窗永不出现（2026-11-14 132 真机；
    /// 实况不受影响，它的原图来自已加载的 PHLivePhoto 对象）。
    /// itemProvider 的 loadFileRepresentation 不需相册权限即可取回原图文件；
    /// 取首个注册的图片类型标识（原格式在前），超 5MB 按超限回、其余取不到
    /// 按取不到回，与旧接口同一 completion 语义（data, oversize）。
    private func fetchOriginalFile(provider: NSItemProvider, completion: @escaping (Data?, Bool) -> Void) {
        // 注册类型里第一个图片类型即原格式（heic/jpeg/png…）；通用 public.image
        // 在后，只在没有更具体的标识时才用它（此时系统可能转码，mime 判定兜底）。
        var typeIdentifier: String?
        for identifier in provider.registeredTypeIdentifiers {
            guard let type = UTType(identifier), type.conforms(to: .image) else { continue }
            if typeIdentifier == nil || type != .image {
                typeIdentifier = identifier
                if type != .image { break }
            }
        }
        guard let typeIdentifier = typeIdentifier else {
            completion(nil, false)
            return
        }
        provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
            guard let url = url, error == nil else {
                completion(nil, false)
                return
            }
            // 临时文件只在本次回调内有效：先判大小、再读字节。
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
               size.intValue > Self.maxOriginalBytes {
                completion(nil, true)
                return
            }
            completion(try? Data(contentsOf: url), false)
        }
    }

    /// 按已取到的 .photo 资源取原图（实况路：livePhoto 自带资源，不用再取一次）。
    /// resource 为 nil 时直接按取不到回。
    private func fetchOriginalPhotoResource(_ resource: PHAssetResource?, completion: @escaping (Data?, Bool) -> Void) {
        guard let resource = resource else {
            completion(nil, false)
            return
        }
        fetchOriginalResourceData(resource, completion: completion)
    }

    /// 原图落点判定（Li 2026-11-12 定：原图只放 5MB 以内；2026-11-18 Li 定：
    /// 截图也要原图——格式门槛去掉，任何格式都可存 .orig、进待确认集；
    /// 原图是否真能发由起传时按实测格式与服务端口径再判（见 startOriginalUpload），
    /// 发不出时按现有路回落压缩并提示。超限（>5MB）在取原图时已提前截断，
    /// 不进这里（见 fetchOriginalResourceData）。orig 落盘失败 → 按压缩计，不卡住。
    /// .orig 写盘（最大 5MB）走 imagePrepQueue，落点回主线程
    /// 写回 item；调用方在 completion（主线程）里继续收尾。
    private func applyOriginalData(_ data: Data, for item: ComposerImageItem, stillName: String, completion: @escaping () -> Void) {
        imagePrepQueue.async {
            let savedOriginal = BearyDraftImageStore.saveOriginal(data: data, forStill: stillName)
            DispatchQueue.main.async {
                if let originalFile = savedOriginal {
                    item.originalFile = originalFile
                    item.originalBytes = data.count
                } else {
                    item.uploadMode = .compressed
                }
                completion()
            }
        }
    }

    /// Plus 页（个人页皇冠点按同款呈现：窄屏全屏＋左缘右滑、宽屏默认呈现）。
    private func presentPlusPage() {
        guard !BearyPlusGate.hidePlusForLaunch else { return }
        guard presentedViewController == nil else { return }
        let page = BearyPlusPageViewController(isPlus: BearyPlusGate.isRealPlus(user: SessionManager.shared.currentUser))
        if traitCollection.horizontalSizeClass == .compact {
            page.modalPresentationStyle = .fullScreen
            let edgeDismiss = BearyEdgeDismissController()
            edgeDismiss.attach(to: page)
            page.transitioningDelegate = edgeDismiss
            plusPageEdgeDismiss = edgeDismiss
        }
        present(page, animated: BearyMotion.animated(true))
    }

    private func uploadedImageKeys() -> [String] {
        var keys: [String] = []
        // 2026-11-14：按 key 去重后返回——条里同 key 两项时 PUT 只发一次，
        // 服务端 ownImages 虽也去重，但本地先去重、不把重复项发出去。
        var seen = Set<String>()
        for item in imageItems {
            if let key = item.key, !seen.contains(key) {
                seen.insert(key)
                keys.append(key)
            }
        }
        // 内联图也进 images（按引用顺序，见 referencedGifKeys）：
        // 发布/更新/脏检查都走这里，删掉 GIF 后 key 不再进，GC 可回收。
        keys.append(contentsOf: referencedGifKeys())
        return keys
    }

    /// 已上传实况映射：静态图 key → 视频 key；无实况的图不进映射。
    /// 只有 key 与 liveVideoKey 双全的项才算实况已就绪（上传中/失败项本
    /// 就被发布拦截，不会走到这里；裁剪/删图后 liveVideoKey 已清）。
    private func uploadedLiveVideos() -> [String: String] {
        var map: [String: String] = [:]
        for item in imageItems {
            if let key = item.key, let liveKey = item.liveVideoKey, !liveKey.isEmpty {
                map[key] = liveKey
            }
        }
        return map
    }

    // MARK: - 编辑模式回填（只读原值，不碰草稿）

    /// C12：编辑回填带加载态与失败路径。quote 体缺失（quote 为空但有 quoteId、
    /// 或 quote 有 id 无正文）时补拉单篇（详情同款 fetchEntry）：拉取中标题为
    /// “加载日记…”，成功后以新 entry 重填；失败则编辑器留在页上、引用区露
    /// “引用的日记加载失败 + 重试”行、保存钮禁用，点重试重新补拉（见
    /// fetchEditEntryForMissingQuote / didTapRetryEditQuoteFetch），不再关编辑器、
    /// 不再发无入口的“请重试”toast。补拉只做一次自动请求（重试由用户点按触发，
    /// 不计入该一次），已删引用（gone 只有 id、无正文）补拉后仍无正文时不再反复请求。
    private func setupEditContent() {
        guard let entry = editingEntry else { return }
        // 面板现为通顶底 sheet（标题在 sheet 里），回填直接写编辑器标题。
        titleLabel.text = "编辑日记"
        // 正文/标题/心情/天气只首次回填：补拉二次调用 setupEditContent 时用户可能已在
        // 加载期间改过，补拉在途输入未冻结（见 refreshPublishingInputFreeze），无条件重填
        // 会把手改静默盖回服务端旧值；与气温/位置/@ 的 editQuoteFetchAttempted 守卫同款口径。
        if !editQuoteFetchAttempted {
            // 内联图预填：先从 entry.images 里分出内联图片键（只进 inlineGifKeys，
            // 不进图片条；[gif:] 记号引用的才是内联图，见 BearyGIF.isInlineImageKey），
            // 再 setBody/setHeadline——否则首渲时 [gif:] 解析不到 key。
            // 补拉二次调用不重置（用户可能已在加载期间增删自定义图）。
            inlineGifKeys = (entry.images ?? []).filter { BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "") }
            for key in inlineGifKeys { prefetchGIFFirstFrame(key: key) }
            setBodyAttributedText(entry.content)
            applyBodyLineHeight()
            // 109：编辑回填标题进新输入框（编辑永久可改）；无标题时字段留空。
            // 无标题时字段留空。
            setHeadlineText(entry.title)
            // 快照恢复进编辑器：以快照文字覆盖首次回填（只标题＋正文；心情/
            // 天气/位置/图片仍用原文，恢复只恢复文字）。只在首次回填跑，
            // 补拉二次调用不重填、不盖用户在加载期间的手改；用后即清。
            if let restored = restoredSnapshotText {
                restoredSnapshotText = nil
                setBodyAttributedText(restored.content)
                applyBodyLineHeight()
                setHeadlineText(restored.title)
            }
            selectedWeather = entry.weather
            // 标签完整版（2026-11-18）：编辑回填标签列，同时拍原快照（PUT 比对用）。
            selectedTags = entry.tags ?? []
            originalTags = selectedTags
        }
        // 气温只首次回填：补拉二次调用 setupEditContent 时用户可能已在加载
        // 期间手改气温，无条件重填会把手改静默盖回服务端旧值；与正文/标题/
        // 心情/天气/位置/@ 的 editQuoteFetchAttempted 守卫同款口径。
        if !editQuoteFetchAttempted {
            selectedTemperature = entry.temperatureC
        }
        refreshSelectedChips()
        refreshTagsRow()
        // 批 E：编辑回填位置（首次回填才以服务端原值为准；补拉二次调用时用户可能已改选，
        // 不覆盖——与 @ 的 editQuoteFetchAttempted 守卫同款口径）。
        if !editQuoteFetchAttempted {
            let editLocation = DiaryLocation(entry: entry)
            originalLocation = editLocation.isEmpty ? nil : editLocation
            selectedLocation = originalLocation
        }
        refreshMetaRow()
        // 编辑无已存天气时自动取当地天气（见 autoFillWeatherIfNeeded；有已存天气不重取）。
        autoFillWeatherIfNeeded()
        // 补拉重填（setupEditContent 二次调用）不碰 @ 态：用户可能已在加载期间改选/清除，
        // 首次回填时才以服务端原 @ 为准（editQuoteFetchAttempted 此时仍为 false）。
        if !editQuoteFetchAttempted {
            // 32 注销口径：被 @ 者已注销时，编辑器“写给” chip 显“写给 用户已注销”。
            lockedRecipientName = bearyDeletedAuthorDisplayName(entry.mentionedName)
            lockedMentionedUserId = entry.mentionedUserId
            editMentionCleared = false
        }
        let quoteBodyMissing: Bool
        if let quote = entry.quote {
            quoteBodyMissing = quote.id != nil && quote.content == nil
        } else {
            quoteBodyMissing = entry.quoteId != nil
        }
        if quoteBodyMissing && !editQuoteFetchAttempted, let entryId = entry.id, !entryId.isEmpty {
            editQuoteFetchAttempted = true
            fetchEditEntryForMissingQuote(entryId: entryId)
            return
        }
        if let quote = entry.quote, let quoteId = quote.id, let content = quote.content {
            // 内容为空的引用 = 已删（服务端 gone 只剩 id，网页版同款：已删引用不回填，保存时即丢弃）。
            // 审计 2026-11-02 第十节：编辑锁定同样走有效态（Quote 已补 ephemeral_until
            // 字段；过期存量篇进编辑器时 locked.isPublic 为 false，宿主公开时即触发
            // 下方 maybePresentStoredQuotePrompt 的三选一提示）。
            lockedQuote = SelectedQuote(entryId: quoteId, content: content, createdAt: quote.createdAt, authorName: quote.authorName, authorAvatar: quote.authorAvatar, authorId: quote.authorId, isMine: quote.isMine, authorHandle: quote.authorHandle, images: quote.images ?? [], isPublic: quote.isEffectivelyPublic, publishAt: nil, imgDims: nil, isDeleted: false, visibility: quote.visibility, ephemeralUntil: quote.ephemeralUntil)
        }
        refreshRecipientRow()
        refreshQuoteSection()
        refreshToolStrip()
        maybePresentStoredQuotePrompt()
        refreshStatusRowVisibility()
        // 2026-11-14（132 真机）：编辑回填按 key 去重后追加——补拉二次调用
        // setupEditContent 时图片回填段无守卫（正文/心情等段有 editQuoteFetchAttempted
        // 守卫），重复回填会把同一张图插两遍，条里看起来像“编辑一次多一张图”；
        // PUT 虽经服务端 ownImages 去重不落库，但条里重复项本身即错，去重后
        // 回填幂等，重复调用也不再多项。
        var seenImageKeys = Set(imageItems.compactMap { $0.key })
        for key in entry.images ?? [] {
            // 内联图不进图片条（只进 inlineGifKeys，见上），否则条里会多一张静态图。
            guard BearyGIF.isInlineImageKey(key, content: entry.content ?? "", title: entry.title ?? "") == false else { continue }
            guard !seenImageKeys.contains(key) else { continue }
            seenImageKeys.insert(key)
            let item = createImageItem(localImage: nil, key: key, uploading: false, localFile: nil, failed: false)
            // 编辑回填带实况：原图实况 key 随项带回，不动的图 PUT 时原样
            // 发回 live_videos；删图/裁剪会清掉对应项，PUT 映射随之变。
            item.liveVideoKey = entry.liveVideos?[key]
            insertImageItem(item)
            if let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                // B3-2：图片条单项 84×84，下采样到显示尺寸。
                item.imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 84 * UIScreen.main.scale)
            }
        }
        // 编辑回填视频：原篇有 video_key 即建已上传项；用户已移除时
        // 不再加回（editVideoRemoved），重复回填也不多建一项。
        if !editVideoRemoved, videoItem == nil {
            fillVideoItemFromEntry(entry)
        }
        refreshImageStripVisibility()
        updateTextViewHeight()
        // 扫一遍同款（4c）：补拉单篇后的第二次回填是 viewDidLoad 之后唯一的正文
        // 填充点，此前不调 updatePublishState，保存钮会留在空态灰直到用户输入。
        updatePublishState()
        // 审计四轮增量 09：回填完成后查一次编辑检查点（引用缺失补拉时提前
        // return，钩子只在完整回填后跑；每实例只弹一次见 maybeOfferEditCheckpointRestore）。
        maybeOfferEditCheckpointRestore()
    }

    /// 编辑回填补拉单篇（详情同款 fetchEntry），首次自动补拉与失败行“重试”共用：
    /// 拉取中标题为“加载日记…”、失败行暂隐、保存钮禁用；成功后以新 entry 重填
    /// （setupEditContent 二次调用，editQuoteFetchAttempted 仍为 true，故正文/标题/心情/
    /// 天气/气温/位置/@ 的守卫口径不变，不覆盖用户在加载期间的手改）；失败则标题还原为“编辑日记”、
    /// 置 editQuoteFetchFailed 并露失败行、保存钮继续禁用，编辑器不关闭——toast
    /// 直接指到页内重试入口，不再是无入口的“请重试”。重试不重置
    /// editQuoteFetchAttempted：已删引用补拉后仍无正文时走正常回填，不再自动重拉。
    private func fetchEditEntryForMissingQuote(entryId: String) {
        editQuoteFetchInFlight = true
        titleLabel.text = "加载日记…"
        refreshRecipientRow()
        refreshQuoteSection()
        refreshToolStrip()
        updatePublishState()
        BearyAPI.shared.fetchEntry(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.editQuoteFetchInFlight = false
                switch result {
                case .success(let fetched):
                    self.editQuoteFetchFailed = false
                    self.editingEntry = fetched
                    self.editBaselineUpdatedAt = fetched.updatedAt
                    self.setupEditContent()
                case .failure:
                    self.editQuoteFetchFailed = true
                    self.titleLabel.text = "编辑日记"
                    self.refreshQuoteSection()
                    self.updatePublishState()
                    self.showToast(message: "引用的日记加载失败，点引用区“重试”再试一次")
                }
            }
        }
    }

    /// 用户手动改引用（选篇／取消／移除）时，检查点引用重试即作废：失败态
    /// 与待重试 id 一并复位——失败的旧篇已不在局内，不再禁发、不再重试拉回。
    /// 只在编辑态清（两旗标本就是编辑回填／检查点恢复专用）。
    private func clearPendingCheckpointQuoteRetry() {
        guard isEditMode else { return }
        pendingCheckpointQuoteId = nil
        editQuoteFetchFailed = false
        updatePublishState()
    }

    /// 补拉失败行“重试”：只在失败态重拉，不碰其他编辑器功能；点击时若已在途
    /// （失败行在途暂隐，正常点按到不了这里）或已非编辑态，直接返回。
    /// #47：检查点引用换篇拉取失败后的重试只重拉该被引篇——旧口径重拉
    /// 被编日记会走 setupEditContent 全量回填（editQuoteFetchAttempted
    /// 在检查点恢复路径上从未立起），把检查点恢复的改动盖回服务端旧值，
    /// 防抖随后判不脏清掉检查点，换篇改动就丢了。
    @objc private func didTapRetryEditQuoteFetch() {
        guard isEditMode, editQuoteFetchFailed, !editQuoteFetchInFlight else { return }
        if let quoteId = pendingCheckpointQuoteId {
            restoreCheckpointQuote(quoteId: quoteId)
            return
        }
        guard let entryId = editingEntry?.id, !entryId.isEmpty else { return }
        fetchEditEntryForMissingQuote(entryId: entryId)
    }

    /// 回填后原引用的有效 id（setup 时 content 为空的引用视为已删、不算原引用，
    /// 否则改动判定会把“没改过”误判为改过）。
    private func originalQuoteId() -> String? {
        guard let quote = editingEntry?.quote, let quoteId = quote.id, quote.content != nil else { return nil }
        return quoteId
    }

    /// 编辑期内的本地文件（本轮新选的图）：取消/保存成功后删本地文件，不留孤文件；
    /// 原日记的图 localFile 为 nil，不受影响。失败时不删，留着给重试用。
    /// P2-11：主线程只收文件名，删图走后台队列，不堵退场。
    private func deleteEditLocalFiles() {
        let names = imageItems.compactMap { $0.localFile }
        BearyDraftImageStore.deletePairsIfUnreferencedAsync(names, forAccount: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
    }

    // P2：isEditDirty() 为死代码（无调用点），直接删除，不接入其比较口径。

    // MARK: - 草稿

    private func scheduleDraftSave() {
        // 审计四轮增量 09：编辑模式不走草稿流，但走独立检查点（防崩溃丢修改，
        // 见 saveEditCheckpointNow；防抖 400ms 与新建态同款）。
        if isEditMode {
            draftTimer?.invalidate()
            draftTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
                guard let self = self else { return }
                self.saveEditCheckpointNow()
            }
            return
        }
        // R14 P1-6：退出保存进行中不另起防抖保存——退出保存已在调用时拍下
        // 最新快照，待保存计时器亦已由 setDraftExitSaving(true) 失效；此处
        // 再排一笔只会多写一轮、并把状态行刷回“保存中…”盖住退出态。
        // 程序性变化（图片上传完成等）仍由退出保存的版本复核兜底重存。
        if isDraftExitSaving { return }
        // 防抖等待期先显“保存中…”（网页 queueSaveDraft 同款），落盘后由保存级别覆盖。
        // D-G14：网页保存中态带 15px beary-loading 转圈图标（queueSaveDraft 的
        // spin 图标 + “保存中…”），原 App 只出文字无图标；此处换 icon_refresh 图并转圈，
        // 落盘后 updateDraftStatusLabel 会停转并换回对勾。
        draftStatusGroup.isHidden = false
        draftStatusIcon.image = BearyIconImages.image(named: "icon_refresh", pointSize: 15)
        draftStatusIcon.tintColor = BearyColors.gray
        draftStatusIcon.isHidden = false
        // 审计二轮 10：该 key 的转圈已在转时不重加——每次输入都删了重起会把
        // 旋转相位反复归零；落盘后 updateDraftStatusLabel 的 stopSpin 不动。
        if draftStatusIcon.layer.animation(forKey: "bearyDraftSavingSpin") == nil {
            BearyIconMotion.startSpin(on: draftStatusIcon, duration: 0.9, key: "bearyDraftSavingSpin")
        }
        draftStatusLabel.text = "保存中…"
        draftStatusLabel.textColor = BearyColors.blue
        draftTimer?.invalidate()
        // 网页 queueSaveDraft 防抖 400ms（原先 500ms）。
        // R14 P1-7：发火即清引用——此前一次性计时器发火后引用仍非空，
        // draftTimer != nil 不能当“有待保存输入”的信号；清掉后它才是
        // 真正的待保存标志（退后台补存只看它，见 flushPendingDraftSaveForBackground）。
        draftTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.draftTimer = nil
            self.saveDraftNow()
        }
    }

    /// Y6：切语言换根前冲刷待保存草稿——与切后台同款路径（新建态 saveDraftNow／
    /// 编辑态 saveEditCheckpointNow）。换根会同步释放编辑器，deinit 只作废 timer
    /// 不落盘；必须在换根前调。写盘已入队 BearyDraftStore.ioQueue，调完即可换根，
    /// 不必等回调。
    func flushDraftBeforeLanguageChange() {
        flushDraftBeforeBackground()
    }

    /// 审计四轮 07：失活/入后台时立即冲刷一次未落盘的草稿——防抖 timer 只有
    /// 400ms，进程若在窗口内被终止，最后输入会丢。防抖本身不动，只在这里把
    /// 待触发的 timer 取消、直接调 saveDraftNow（已有串行队列＋原子写＋失败回传，
    /// 不重做保存链路）。后台执行时间不足时用后台任务兜底：保存完成（或系统
    /// 到期）即结束任务；版本未变说明冲刷后无新输入，不重复写盘。
    @objc private func flushDraftBeforeBackground() {
        // 审计四轮增量 09：编辑模式不写草稿，但冲刷检查点（防最后 400ms
        // 窗口内切后台/被杀丢修改；与新建态同款后台任务兜底）。
        if isEditMode {
            flushEditCheckpointBeforeBackground()
            return
        }
        guard editorEditVersion != lastBackgroundFlushVersion, !backgroundFlushInFlight else { return }
        // 只记“最后成功持久化的版本”：保存前不推进标记，成功后才记下本次
        // 冲刷的版本；失败时标记不动，下次切后台再冲刷同一版本。
        let flushedVersion = editorEditVersion
        backgroundFlushInFlight = true
        draftTimer?.invalidate()
        draftTimer = nil
        if backgroundDraftTask == .invalid {
            backgroundDraftTask = UIApplication.shared.beginBackgroundTask(withName: "draft-flush") { [weak self] in
                guard let self = self else { return }
                self.backgroundFlushInFlight = false
                if self.backgroundDraftTask != .invalid {
                    UIApplication.shared.endBackgroundTask(self.backgroundDraftTask)
                    self.backgroundDraftTask = .invalid
                }
            }
        }
        saveDraftNow { [weak self] result in
            guard let self = self else { return }
            self.backgroundFlushInFlight = false
            if result.succeeded {
                self.lastBackgroundFlushVersion = flushedVersion
            }
            // 失败时标记不动（下次切后台重试）；失败红字已由 saveDraftNow
            // 经 draftStatusLevel 置 0 显示，回前台即见，无需另弹提示。
            if self.backgroundDraftTask != .invalid {
                UIApplication.shared.endBackgroundTask(self.backgroundDraftTask)
                self.backgroundDraftTask = .invalid
            }
        }
    }

    /// 编辑检查点入后台冲刷：取消防抖 timer、直接写一次检查点；版本未变
    /// 说明冲刷后无新输入，不重复写盘（与新建态 flush 同款守卫）。
    private func flushEditCheckpointBeforeBackground() {
        guard editorEditVersion != lastBackgroundFlushVersion, !backgroundFlushInFlight else { return }
        let flushedVersion = editorEditVersion
        backgroundFlushInFlight = true
        draftTimer?.invalidate()
        draftTimer = nil
        if backgroundDraftTask == .invalid {
            backgroundDraftTask = UIApplication.shared.beginBackgroundTask(withName: "beary_edit_checkpoint_flush") { [weak self] in
                guard let self = self else { return }
                self.backgroundFlushInFlight = false
                if self.backgroundDraftTask != .invalid {
                    UIApplication.shared.endBackgroundTask(self.backgroundDraftTask)
                    self.backgroundDraftTask = .invalid
                }
            }
        }
        saveEditCheckpointNow { [weak self] succeeded in
            guard let self = self else { return }
            self.backgroundFlushInFlight = false
            if succeeded {
                self.lastBackgroundFlushVersion = flushedVersion
            } else {
                // 失败时标记不动（下次切后台重试）；编辑模式没有状态行可置红，
                // 记下来回前台时 toast 提示（见 presentBackgroundFlushFailureIfNeeded）。
                self.backgroundFlushFailed = true
            }
            if self.backgroundDraftTask != .invalid {
                UIApplication.shared.endBackgroundTask(self.backgroundDraftTask)
                self.backgroundDraftTask = .invalid
            }
        }
    }

    /// 后台冲刷失败的回前台提示：保存回调在后台触发时 toast 用户看不到，
    /// 只在编辑模式记下来（新建态失败已有失败红字状态行，不重复提示），
    /// 回前台时弹一次；继续编辑会经防抖重存检查点，提示只作告知。
    @objc private func presentBackgroundFlushFailureIfNeeded() {
        guard backgroundFlushFailed else { return }
        backgroundFlushFailed = false
        showToast(message: "修改保存失败，请重试")
    }

    /// saveDraftNow 完成结果（主线程回调）。
    /// - succeeded：本次落盘是否成功。编辑模式走检查点（见 saveEditCheckpointNow），
    ///   检查点写成功/与原文一致无可写均记成功（无新输入待保存，关闭不拦）；
    ///   无内容删篇成功亦记成功；删篇失败、写盘失败、回读不到本篇均记失败。
    /// - hadPreviousSavedVersion：只在失败时用于文案区分——写盘前库里是否已有本篇旧版。
    ///   save 是原子写，失败时旧文件原样保留，故失败后回读仍命中本篇即等价于旧版在；
    ///   成功时该位恒真、无意义，调用方只在失败时读它。
    struct DraftSaveResult {
        let succeeded: Bool
        let hadPreviousSavedVersion: Bool
    }

    /// R14 P1-6：退出保存进行态开关（关闭／保留并新建两路共用）。
    /// 置位：待保存防抖计时器失效（退出保存调用时已拍下最新快照，计时器
    /// 再触发只是重复写同一版），状态行显“保存中…”＋转圈（与
    /// scheduleDraftSave 同款视觉），refreshPublishingInputFreeze 冻住
    /// 全部输入与入口钮；清位：停转、按保存级别刷新状态行、解冻。
    /// 只在终态调用（成功／失败），版本复核的重存中途保持置位。
    private func setDraftExitSaving(_ saving: Bool) {
        guard isDraftExitSaving != saving else { return }
        isDraftExitSaving = saving
        if saving {
            draftTimer?.invalidate()
            draftTimer = nil
            draftStatusGroup.isHidden = false
            draftStatusIcon.image = BearyIconImages.image(named: "icon_refresh", pointSize: 15)
            draftStatusIcon.tintColor = BearyColors.gray
            draftStatusIcon.isHidden = false
            BearyIconMotion.startSpin(on: draftStatusIcon, duration: 0.9, key: "bearyDraftSavingSpin")
            draftStatusLabel.text = "保存中…"
            draftStatusLabel.textColor = BearyColors.blue
        } else {
            BearyIconMotion.stopSpin(on: draftStatusIcon, key: "bearyDraftSavingSpin")
            updateDraftStatusLabel()
        }
        refreshPublishingInputFreeze()
    }

    /// R14 P1-6：带版本＋身份复核的退出保存（保留并新建路径；关闭路径的
    /// 版本复核由 #1002 的 performCloseSave 负责，本支不重复，
    /// 合入 rebase 时把本方法的冻结／状态接入 #1002 的 helper 终态分支）。
    /// 调用前记下 editorEditVersion；身份以调用前确认的 currentDraftId 为
    /// 准（为空时按 saveDraftNow 同款当场生成，事后无法反推）。成功回包时：
    /// 身份变了（已切到另一篇）按失败口径留页，绝不清空别人的篇；身份为空
    /// 是空内容删篇路径的正常终态（saveDraftNow 已清槽位），放行；版本变
    /// 了说明保存期间有新输入，首拍快照已过期，以最新内容再存一轮（冻结
    /// 已拦住手动输入，再存只为兜底程序性变化；最多重存 3 轮，停笔后收敛）。
    /// 失败仍按原口径留页重试；冻结／状态只在终态清，不在重存中途清。
    private func saveDraftVersionedForExit(attempt: Int = 0, completion: @escaping (DraftSaveResult) -> Void) {
        let snapshotVersion = editorEditVersion
        if currentDraftId == nil {
            currentDraftId = BearyDraftStore.newDraftId()
            clearedCurrentDraftId = nil
            // 日记时区：草稿创建时取一次（见 saveDraftNow 同款口径）——退出保存先建 id 时一并取，
            // 之后 saveDraftNow 不再重复取；编辑模式取原日记的时区（编辑不改时区）。
            if draftTimeZoneName == nil {
                draftTimeZoneName = editingEntry?.tzName ?? TimeZone.current.identifier
            }
        }
        let snapshotDraftId = currentDraftId
        setDraftExitSaving(true)
        saveDraftNow { [weak self] result in
            guard let self = self else { return }
            guard result.succeeded else {
                self.setDraftExitSaving(false)
                completion(result)
                return
            }
            // 身份校验：保存期间已切篇时回包属于旧篇，不得按新篇成功处理。
            guard self.currentDraftId == snapshotDraftId || self.currentDraftId == nil else {
                self.setDraftExitSaving(false)
                completion(DraftSaveResult(succeeded: false, hadPreviousSavedVersion: true))
                return
            }
            // 版本校验：保存期间有新输入，再存一轮最新内容再走调用方终态。
            if self.editorEditVersion != snapshotVersion, attempt < 3 {
                self.saveDraftVersionedForExit(attempt: attempt + 1, completion: completion)
                return
            }
            self.setDraftExitSaving(false)
            completion(result)
        }
    }

    /// R14 P1-7：记一笔草稿写盘在途（入队时调）；回包时调 endDraftSaveFlight，
    /// 计数归零即放行排队等候的退后台补存回调。计数只在主线程读写。
    private func beginDraftSaveFlight() {
        draftSaveInFlightCount += 1
    }

    private func endDraftSaveFlight() {
        draftSaveInFlightCount = max(0, draftSaveInFlightCount - 1)
        guard draftSaveInFlightCount == 0 else { return }
        let waiting = draftSaveDrainCompletions
        draftSaveDrainCompletions = []
        waiting.forEach { $0() }
    }

    /// R14 P1-7：退后台前立即提交待保存版本（SceneDelegate 的
    /// sceneWillResignActive / sceneDidEnterBackground 调）。
    /// 只丢最后 400ms 防抖窗口内、计时器还没触发的那一段：计时器待触发
    /// 时当场失效并立即拍快照落盘（快照在 saveDraftNow 调用时主线程同步建，
    /// 已落字全在里面）；计时器已空、但写盘仍在途时不重复写，只等在途那笔
    /// 回包；无待保存内容时同步回调用。完成回调一律主线程。
    /// 注意：计时器发火后 draftTimer 已置 nil（见 scheduleDraftSave），
    /// 故 draftTimer != nil 即等价于“有待保存输入”；编辑模式不走草稿流，
    /// 直接回调用。调用方（SceneDelegate）持后台任务等完成回调，过期
    /// handler 兜底；编辑器已释放时回包不触发、由过期 handler 收尾。
    func flushPendingDraftSaveForBackground(completion: @escaping () -> Void) {
        guard !isEditMode else {
            completion()
            return
        }
        if draftTimer != nil {
            draftTimer?.invalidate()
            draftTimer = nil
            saveDraftNow { _ in completion() }
            return
        }
        if draftSaveInFlightCount > 0 {
            draftSaveDrainCompletions.append(completion)
            return
        }
        completion()
    }

    /// 立即落盘（主线程只拍快照，整库读/写走 BearyDraftStore.ioQueue；写盘本身已是原子替换）。
    /// completion 在主线程回调（存完才开草稿箱 / 保留后才关编辑器等顺序敏感路径用），
    /// 回调带 DraftSaveResult：关闭路径须按 succeeded 决定是否走 onCancelled，
    /// 失败时不关闭、留页提示重试（P0：此前无条件关闭，失败红字随页面消失）。
    private func saveDraftNow(completion: ((DraftSaveResult) -> Void)? = nil) {
        // 审计四轮增量 09：编辑模式不写草稿，但写独立检查点（防崩溃丢修改）。
        // 此处不再假装成功——回传检查点的真实成败，关闭/保留路径按它决定
        // 是否留页重试（新建态同款口径）；写盘按入队账号分桶（见 saveEditCheckpointNow）。
        if isEditMode {
            saveEditCheckpointNow { succeeded in
                completion?(DraftSaveResult(succeeded: succeeded, hadPreviousSavedVersion: false))
            }
            return
        }
        // P1-4：已发布守卫——成功回包后待执行的自动保存若触发，
        // 不得把已发布内容当新草稿落盘；按成功回传（内容已发布，无新输入待保存）。
        if publishedCurrentDraft {
            completion?(DraftSaveResult(succeeded: true, hadPreviousSavedVersion: false))
            return
        }
        // 发布发起账号失配：不写盘、不生成新 draftId/clientReq、不碰
        // 当前账号的草稿桶。旧代码只在入队时捕获账号防“排队期间切号”，
        // 挡不住 401 重登后再次调用 saveDraftNow（此时当前账号已是新号，
        // 捕获到的就是新号，旧内容会原样写进新号文件）。失配时按失败回传，
        // 关闭/保留路径沿旧口径留页重试；状态行置红，不谎称已保存。
        // P0-1：首次发布前 publishOriginAccountId 未定，此时
        // isPublishOriginMismatch 认打开时绑定的 composerOriginAccountId，
        // 同样拦下——重登后自动保存不再把旧内容写进新号桶。
        // hadPreviousSavedVersion 计真：发布起点 didTapPublish 已落盘一次，
        // 原账号桶里已有本次发布前的版本，旧版未被本次调用覆盖。
        if isPublishOriginMismatch() {
            draftStatusLevel = 0
            updateDraftStatusLabel()
            completion?(DraftSaveResult(succeeded: false, hadPreviousSavedVersion: true))
            return
        }
        // clientReq 与 draftId 都是本篇草稿创建时生成一次，之后全程复用（含发布重试），
        // 成功拿到 entry id 前绝不换——服务端靠 clientReq 做发布幂等，本地靠 draftId 分篇。
        if draftClientReq == nil {
            draftClientReq = BearyDraftStore.newClientReq()
        }
        if currentDraftId == nil {
            currentDraftId = BearyDraftStore.newDraftId()
            clearedCurrentDraftId = nil
            // 日记时区：与 draftId 同款创建时取一次——编辑模式取原日记的时区（编辑不改时区）。
            if draftTimeZoneName == nil {
                draftTimeZoneName = editingEntry?.tzName ?? TimeZone.current.identifier
            }
        }
        guard let req = draftClientReq, let draftIdValue = currentDraftId else {
            // 上文刚生成过两者，此分支实际不可达；沿旧口径照常回调，不拦后续流程。
            completion?(DraftSaveResult(succeeded: true, hadPreviousSavedVersion: false))
            return
        }
        // C10 空判定（心情不算内容）：正文 trim 为空、且无图、无天气、无 @、
        // 无引用时，整篇视为空——已有草稿删篇并隐藏状态，不新建空草稿。
        // 审计四轮增量 08（新口径）：本地文件完整的未上传图也算内容、也进草稿
        // （pending 态，重进时续传/重试），故空判定与落盘图片都看“有 key 或有
        // 本地文件”的图；连本地文件都没有的内存项仍不进草稿。
        var hasRealContent = !trimmedContent().isEmpty
            || selectedWeather != nil || selectedRecipient != nil || selectedQuote != nil
            || selectedLocation != nil || !headlineText.isEmpty || videoItem != nil
        if !hasRealContent {
            for item in imageItems {
                if item.key != nil || item.localFile != nil {
                    hasRealContent = true
                    break
                }
            }
        }
        if !hasRealContent {
            let deletingId = draftIdValue
            currentDraftId = nil
            clearedCurrentDraftId = nil
            draftClientReq = nil
            draftTimeZoneName = nil
            // 删篇走 deleteAsyncReporting（ioQueue 内删，完成后回主线程刷新状态与 pill，
            // 并回传成败——此前 deleteAsync 不回传，删篇失败会被关闭路径当成功关掉）。
            // 状态只在仍是空篇时清：删盘期间用户已开始写新篇（currentDraftId 已换）
            // 时不碰新篇的状态行，pill 宽度刷新无妨（审计第 25 项：纯图标固定 44，无计数）；删篇失败时置红，与写盘失败同口径。
            // R14 P1-7：在途计数（回包时 endDraftSaveFlight，退后台补存据此等）。
            self.beginDraftSaveFlight()
            BearyDraftStore.deleteAsyncReporting(draftId: deletingId, forAccount: composerOriginAccountId ?? BearyDraftStore.currentAccountId) { [weak self] deleted in
                guard let self = self else { return }
                if self.currentDraftId == nil {
                    self.draftStatusLevel = deleted ? nil : 0
                    self.updateDraftStatusLabel()
                }
                self.refreshDraftPillWidth()
                // 删篇失败时旧文件原样保留（见 deleteAsyncReporting 注释），
                // 故失败即按“旧版还在”计，关闭文案不夸大成整篇已丢。
                self.endDraftSaveFlight()
                completion?(DraftSaveResult(succeeded: deleted, hadPreviousSavedVersion: !deleted))
            }
            return
        }
        var images: [BearyDraftImageItem] = []
        for item in imageItems {
            guard item.key != nil || item.localFile != nil else { continue }
            // 审计四轮增量 08：已上传图 state .uploaded；本地文件完整、未上传
            // 成功的图 state .pending（失败态 .failed），随 localFile 进草稿，
            // 重进时按 state 续传/重试（见 restoreDraft/loadDraftFromBox）。
            // 实况已上传项随 liveVideoKey 进草稿：杀 App 后恢复仍能重建
            // live_videos 映射；B1：待传实况随 liveVideoFile 进草稿（视频
            // 已落盘），杀 App 后从草稿读回 liveVideoData 再续传（见
            // decodeRestoredImages），不再静默变静态。
            let state: BearyDraftImageState
            if item.key != nil {
                state = .uploaded
            } else if item.failed {
                state = .failed
            } else {
                state = .pending
            }
            images.append(BearyDraftImageItem(localFile: item.localFile, serverKey: item.key, state: state, liveVideoKey: item.liveVideoKey, liveVideoFile: item.liveVideoFile, uploadMode: item.uploadMode?.rawValue, originalFile: item.originalFile, originalBytes: item.originalBytes, originalOversize: item.originalOversize))
        }
        // 内联 GIF 随草稿走：以已上传态追加（无本地文件；恢复时只进
        // inlineGifKeys、不进图片条，见 restoreDraft/loadDraftFromBox）。
        for key in referencedGifKeys() {
            images.append(BearyDraftImageItem(localFile: nil, serverKey: key, state: .uploaded))
        }
        // 视频日记随草稿走（见 BearyDraft.video）：已上传项带 serverKey／
        // posterKey；待传项带 localFile／posterFile／duration／宽高，
        // 恢复时按 state 续传／重试；失败态原样带回。
        let draftVideo: BearyDraftVideoItem?
        if let item = videoItem {
            let videoState: BearyDraftImageState
            if item.serverKey != nil {
                videoState = .uploaded
            } else if item.failed {
                videoState = .failed
            } else {
                videoState = .pending
            }
            draftVideo = BearyDraftVideoItem(localFile: item.localFile, serverKey: item.serverKey, posterKey: item.posterKey, posterFile: item.posterFile, duration: item.duration, width: item.width, height: item.height, state: videoState, isOriginal: item.isOriginal, uploadId: item.uploadId, nextPartIndex: item.nextPartIndex, partSize: item.partSize, totalParts: item.totalParts, partEtags: item.partEtags, fileSize: item.fileSize > 0 ? item.fileSize : nil, mimeType: item.mimeType)
        } else {
            draftVideo = nil
        }
        // @ 展示名口径与 refreshRecipientRow 一致（展示名 / @handle / “用户”兜底），
        // 只为恢复 chip 显示；发布仍以 mentioned_user_id 为准。
        var recipientNameValue: String?
        var recipientUserId: Int?
        if let recipient = selectedRecipient {
            recipientUserId = recipient.id
            if let display = recipient.displayName {
                recipientNameValue = display
            } else if let handle = recipient.handle {
                recipientNameValue = "@" + handle
            } else {
                recipientNameValue = "用户"
            }
        }
        let draft = BearyDraft(
            draftId: draftIdValue,
            // P1-15：草稿快照只存已落字（拼音组词期的未落字拼音不进草稿），
            // textView 本体不动，组词继续。
            content: committedContent(),
            title: headlineForCreate,
            images: images,
            video: draftVideo,
            clientReq: req,
            updatedAt: Date().timeIntervalSince1970,
            weather: selectedWeather,
            temperature: selectedTemperature,
            locationName: selectedLocation?.name,
            locationDistrict: selectedLocation?.district,
            locationLatitude: selectedLocation?.latitude,
            locationLongitude: selectedLocation?.longitude,
            locationCountry: selectedLocation?.country,
            locationRegion: selectedLocation?.region,
            locationCity: selectedLocation?.city,
            locationStreet: selectedLocation?.street,
            visibilitySegmentIndex: selectedVisibilityFriends ? 2 : (selectedVisibilityPublished ? 1 : 0),
            tags: selectedTags,
            ephemeralEnabled: isEditMode ? false : isEphemeral,
            recipientId: recipientUserId,
            recipientName: recipientNameValue,
            recipientAvatar: selectedRecipient?.avatarUrl,
            quoteId: selectedQuote?.entryId,
            quoteAuthorName: selectedQuote?.authorName,
            quoteAuthorAvatar: selectedQuote?.authorAvatar,
            quoteCreatedAt: selectedQuote?.createdAt,
            quoteContent: selectedQuote?.content,
            quoteImages: selectedQuote?.images ?? [],
            quoteIsPublic: selectedQuote?.isPublic,
            quoteVisibility: selectedQuote?.visibility,
            quoteEphemeralUntil: selectedQuote?.ephemeralUntil,
            quoteDeleted: selectedQuote?.isDeleted ?? false,
            tzName: draftTimeZoneName)
        // 快照里的图片在途态拍在主线程（内存态），整库写 + 回读验证走后台队列。
        var hasUnsavedImageSnapshot = false
        for item in imageItems {
            // 新模型：本地文件完整的图是正常态（发布时才上传），不算未保存；
            // 只有既无 key 又无本地文件（仍在读图/编码）的项才算未保存。
            // 编辑模式沿旧口径：无 key 即未上传完。
            if item.key == nil && (isEditMode || item.localFile == nil) {
                hasUnsavedImageSnapshot = true
            }
        }
        // 写 + 回读验证都在 BearyDraftStore.ioQueue 内完成（saveAsync 只管写、不回
        // 传验证结果，故这里直接用同一队列；与草稿箱的写删串行，不会旧读回写复活
        // 已删草稿；快照本身只是单篇 struct，不含整库旧状态）。
        // 审计三轮第 2 项：入队前捕获账号，写与回读一律用捕获值，排队期间切号不串桶。
        // P0-1：优先用打开编辑器时绑定的账号（composerOriginAccountId），
        // 未绑定（老路径/游客）时退回全局当前账号；失配已在函数开头拦下，
        // 到这里的绑定账号与当前账号一致或当前账号未定。
        let saveAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        // 审计二轮 05：保存发起时拍下编辑版本，落盘期间继续输入会使版本 +1；
        // 完成回调须同时校验版本，旧保存不把新内容提前标成“已保存”。
        let saveBaselineVersion = editorEditVersion
        // R14 P1-7：在途计数（回包时 endDraftSaveFlight，退后台补存据此等）。
        beginDraftSaveFlight()
        BearyDraftStore.ioQueue.async { [weak self] in
            let writeSucceeded = BearyDraftStore.save(draft, forAccount: saveAccountId)
            // 保存级别跟随图片状态：有失败/未上传的图 = 1（已保存，图片还没上传完），否则 2；
            // 落盘失败 = 0（失败红字）。saveAll 是原子写，失败时旧库原样保留，
            // 故已有草稿更新失败时回读仍命中旧版本——必须以 save 的 Bool 为准，
            // 回读只作辅助确认（save 成功仍回读不到本篇同样判失败），不得以回读
            // 命中掩盖写失败；多槽下必须按 draftId 查本篇，不能用“库非空”当成功信号。
            // 审计第 25 项：回读循环只确认本篇是否存在（foundCurrentDraft），
            // 不再计总数——总数此前只供已删除的 setDraftPillCount 使用。
            var foundCurrentDraft = false
            for savedDraft in BearyDraftStore.loadAll(forAccount: saveAccountId) {
                if savedDraft.draftId == draftIdValue {
                    foundCurrentDraft = true
                }
            }
            // 成功 = 写盘成功且回读确认本篇存在；任一不成立均为失败。
            let savedCurrentDraft = writeSucceeded && foundCurrentDraft
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 状态只在三项全对时写：仍是本篇、仍是入队时的账号、入队后
                // 无新输入（版本未变）。任一失配都说明这份回包已过期——
                // 新一轮保存已入队/在途，或排队期间已切号；旧回包不碰状态行，
                // “保存中…”留给新一轮的回包去覆盖成“已保存”。
                // pill 宽度刷新与 completion 照常：pill 与内容无关，本次落盘
                // 本身的成败关闭路径仍须知道。
                if self.currentDraftId == draftIdValue,
                   BearyDraftStore.currentAccountId == saveAccountId,
                   self.editorEditVersion == saveBaselineVersion {
                    if savedCurrentDraft == false {
                        self.draftStatusLevel = 0
                    } else {
                        self.draftStatusLevel = hasUnsavedImageSnapshot ? 1 : 2
                    }
                    self.updateDraftStatusLabel(animated: true)
                }
                self.refreshDraftPillWidth()
                // 原子写：失败时旧文件原样保留，故失败后回读仍命中本篇
                // 即等价于写盘前已有旧版；成功时该位恒真、无意义，关闭文案只在失败时读它。
                self.endDraftSaveFlight()
                completion?(DraftSaveResult(succeeded: savedCurrentDraft, hadPreviousSavedVersion: foundCurrentDraft))
            }
        }
    }

    /// FAB 打开时的草稿恢复（E1-3）：整库读 + 无主文件回收走 BearyDraftStore.ioQueue，
    /// 本地图解码走图片后台队列，主线程只填字段与建项；恢复完成 350ms 后 toast（网页同款）。
    private func restoreDraft() {
        // 审计第 26 项：打开编辑器时记下编辑版本与草稿身份基线（主线程、
        // 入队前拍定）。读盘在后台队列，落地时任一基线变化都说明用户已
        // 动过编辑器或已切篇，整单跳过恢复，不覆盖已填字段。
        let restoreBaselineVersion = editorEditVersion
        let restoreBaselineDraftId = currentDraftId
        let restoreBaselineClearedDraftId = clearedCurrentDraftId
        // P0-1：恢复读盘认打开时绑定的账号（入队前捕获，执行中不再重读
        // 全局值，与 saveDraftNow 的捕获口径一致）；两次读都用同一捕获值，
        // 重登后不把新号桶的草稿恢复进旧编辑器。
        let restoreAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        BearyDraftStore.ioQueue.async { [weak self] in
            // P2-10：一次 loadAll 同时取最新草稿与引用集合——旧代码先 load()
            // （内部又是一次完整 loadAll 再取首项）再 loadAll()，两次读盘
            // 两倍成本；且两份结果独立，第二次读失败时 sweep 只保留最新一
            // 篇的图片、误删其他篇图片。恢复与清理现用同一份数据。
            // 第 11 轮审计 02：读失败时直接跳过恢复与清理（loadAllResult 的
            // failure 不得当成“无草稿”，见 loadAll 注释）。
            guard case .success(let allDrafts) = BearyDraftStore.loadAllResult(forAccount: restoreAccountId) else {
                // 读盘失败即按无草稿处理：新编辑器仍自动取当地天气（主线程调，见 autoFillWeatherIfNeeded）。
                DispatchQueue.main.async { [weak self] in self?.autoFillWeatherIfNeeded() }
                return
            }
            guard let draft = allDrafts.first else {
                // 无草稿即新编辑器：自动取当地天气（主线程调，见 autoFillWeatherIfNeeded）。
                DispatchQueue.main.async { [weak self] in self?.autoFillWeatherIfNeeded() }
                return
            }
            // 回收无主文件（杀 App 后、首存前产生的孤文件）：多槽下必须保留全部草稿
            // 与全部编辑检查点的引用并集，只留本篇会误删其他篇与检查点的本地图片。
            // 检查点任一读失败时本轮跳过清理（宁留孤文件、不误删检查点图）。
            if let referenced = BearyDraftStore.referencedLocalFiles(drafts: allDrafts, forAccount: restoreAccountId) {
                BearyDraftImageStore.sweep(keeping: referenced, accountId: restoreAccountId)
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 52 批补充：恢复竞态门——恢复是异步读盘，落地时用户可能已经打过字；
                // 此时整段覆盖会抹掉刚打的字（拼音组词中还会被 attributedText 重设打散）。
                // 用户已打字时整单跳过恢复（旧草稿仍在草稿箱，不丢），只字为空时才应用。
                // 审计第 26 项：正文空门只拦正文——已填标题/天气/位置等此前仍会被
                // 下文整单覆盖，故再加版本与身份双门：读盘期间任何字段变化
                // （didSet/正文/标题/图片入口均已递增版本）或草稿身份变化
                // （切篇、删正在写篇、保存建新篇）都整单跳过；旧草稿仍在箱里，不丢。
                // 2026-11-14 点仍要关闭后已删草稿复活修：再加已删门——
                // 快照是打开时拍的，落地前用户可能已在草稿箱里删了这篇；
                // 落地时它已在已删集合里就整单跳过，不把已删草稿填回来。
                guard self.editorEditVersion == restoreBaselineVersion,
                      self.currentDraftId == restoreBaselineDraftId,
                      self.clearedCurrentDraftId == restoreBaselineClearedDraftId,
                      !self.deletedDraftIdsSinceOpen.contains(draft.draftId) else { return }
                let wasEmptyBeforeRestore = self.textView.text.isEmpty
                guard wasEmptyBeforeRestore else { return }
                self.currentDraftId = draft.draftId
                self.clearedCurrentDraftId = nil
                self.draftClientReq = draft.clientReq
                self.draftTimeZoneName = draft.tzName
                // 内联图预填：先从 draft.images 里分出内联图片键（只进 inlineGifKeys，
                // 不进图片条；[gif:] 记号引用的才是内联图，见 BearyGIF.isInlineImageKey），
                // 再 setBody/setHeadline——否则首渲时 [gif:] 解析不到 key。
                self.inlineGifKeys = draft.images.compactMap { $0.serverKey }.filter { BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }
                for key in self.inlineGifKeys { self.prefetchGIFFirstFrame(key: key) }
                self.setBodyAttributedText(draft.content)
                self.applyBodyLineHeight()
                // 恢复后光标置末尾（接着写）：未出现时由 viewDidAppear 兜底，已聚焦且
                // 恢复前为空时也置末尾；恢复前已有用户输入时不抢光标。
                if self.view.window == nil || (wasEmptyBeforeRestore && self.textView.isFirstResponder) {
                    // 同 viewDidAppear 兜底：selectedRange 用 UTF-16 单位，
                    // 含 emoji 的草稿用 .count 会把光标落在正文中间。
                    self.textView.selectedRange = NSRange(location: self.textView.attributedText.length, length: 0)
                }
                // 109：草稿标题回填进新输入框。
                self.setHeadlineText(draft.title)
                self.selectedWeather = draft.weather
                self.selectedTemperature = draft.temperature
                self.selectedTags = draft.tags ?? []
                // 草稿恢复先赋值后刷新：先刷新时天气还是旧值（nil），步进器与
                // 天气 chip 会被刷成隐藏、随后赋值却不再刷新（与草稿箱打开路径一致）。
                self.refreshSelectedChips()
                self.refreshTagsRow()
                self.restoreVisibility(index: draft.visibilitySegmentIndex, ephemeral: draft.ephemeralEnabled)
                self.selectedRecipient = self.restoredRecipient(from: draft)
                self.selectedQuote = self.restoredQuote(from: draft)
                // 原日记已公开态：同 loadDraftFromBox，只认本篇草稿的持久标记。
                self.sourceAlreadyPublishedQuoteId = draft.sourcePublished ? draft.quoteId : nil
                // 批 E：草稿位置恢复（两段文本＋经纬度，2026-11-14 Li 定改存经纬度）；双空即无位置，不留空行。
                let restoredLocation = DiaryLocation(name: draft.locationName, district: draft.locationDistrict, latitude: draft.locationLatitude, longitude: draft.locationLongitude, country: draft.locationCountry, region: draft.locationRegion, city: draft.locationCity, street: draft.locationStreet)
                self.selectedLocation = restoredLocation.isEmpty ? nil : restoredLocation
                self.refreshRecipientRow()
                self.refreshQuoteSection()
                self.refreshMetaRow()
                // 草稿无已存天气时自动取当地天气（见 autoFillWeatherIfNeeded；有已存天气不重取）。
                self.autoFillWeatherIfNeeded()
                // 视频日记恢复（有 serverKey 即已传、有 localFile 即待传，
                // 见 restoreVideoItem；无视频的草稿不建项）。
                if let draftVideo = draft.video {
                    self.restoreVideoItem(from: draftVideo, accountId: restoreAccountId)
                }
                for img in draft.images {
                    // 内联图不进图片条（只进 inlineGifKeys，见上）。
                    guard img.serverKey.map({ BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }) != true else { continue }
                    // 新模型：旧版存下的 failed 项（上传失败态）归一化为待传——
                    // 本地文件在，发布时由发布中心上传；编辑模式仍按 state 原样建项。
                    let failed = self.isEditMode && (img.state == .failed)
                    let item = self.createImageItem(localImage: nil, key: img.serverKey, uploading: false, localFile: img.localFile, failed: failed)
                    item.liveVideoKey = img.liveVideoKey
                    // B1：待传实况才带本地视频文件名（已上传项只留 liveVideoKey，
                    // 视频已在服务端，不再读本地 mov）；pending/failed 项按
                    // state 原样建项，续传/重试走下文解码后的同一格。
                    if img.liveVideoKey == nil {
                        item.liveVideoFile = img.liveVideoFile
                    }
                    // 上传画质：恢复上传方式标记。老草稿（无方式且无原图文件）
                    // 按压缩计；无方式但有原图文件时按设置走；原图文件已不在
                    // 时按压缩回落，不静默丢图。
                    item.uploadMode = BearyUploadMode(rawValue: img.uploadMode ?? "")
                    item.originalFile = img.originalFile
                    item.originalBytes = img.originalBytes
                    item.originalOversize = img.originalOversize
                    if item.uploadMode == .original, let originalFile = item.originalFile,
                       !BearyDraftImageStore.originalExists(originalFile) {
                        item.uploadMode = .compressed
                        item.originalFile = nil
                        item.originalBytes = nil
                        item.originalOversize = false
                        item.fellBackFromOriginal = true
                    } else if item.uploadMode == nil, item.originalFile == nil {
                        item.uploadMode = .compressed
                    } else if item.uploadMode == nil {
                        item.uploadMode = BearyUploadQuality.modeForNewImage
                    }
                    self.insertImageItem(item)
                    // 只有 key 的老项（v1 迁移而来）走远程缩略图；有本地文件的项等后台解码后填图。
                    if img.localFile == nil, let key = img.serverKey,
                       let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                        item.imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 84 * UIScreen.main.scale)
                    }
                }
                self.updateCountLabel()
                self.refreshToolStrip()
                self.refreshDraftPillWidth()
                self.updateTextViewHeight()
                self.updatePreferredContentSize()
                // 录屏批 (c)：恢复草稿后同步一次发布启用态，且放在全部刷新之后当
                // 最后一句——旧代码的 updatePublishState 在选择条刷新之前，恢复
                // 流程收尾时发布态不是最后一句，恢复后发布钮仍留空态灰，直到用户
                // 重新输入触发 textViewDidChange 才变白；放末尾保证收尾态即终态。
                self.updatePublishState()
                // 本地图后台解码：失败态不解码（重试时再读盘）；解码失败且有 key 时退回远程缩略图。
                // B1：待传实况视频同批读回内存（见 decodeRestoredImages），
                // 读不到的记 liveVideoMissing，续传时跳过、不静默变静态。
                // 内联图不进解码（无本地文件，见上）。
                let decodingImages = draft.images.filter { $0.serverKey.map({ BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }) != true }
                self.decodeRestoredImages(decodingImages, accountId: restoreAccountId) { [weak self] decoded, liveVideos in
                    guard let self = self else { return }
                    self.applyRestoredImages(decoded: decoded, liveVideos: liveVideos)
                    self.resumePendingUploads()
                    self.verifyRestoredQuote()
                    // 录屏批 (c) 同款：异步解码/续传完成后也同步一次发布态，
                    // 续传起的上传态经 startUpload 的同步 + 上传完成回调覆盖，
                    // 这里只保证恢复流程收尾时发布态与当前内容一致。
                    self.updatePublishState()
                }
            }
        }
    }

    /// v3 @ 快照还原为选人对象：id 为空即无 @；展示名/头像只供 chip 显示。
    private func restoredRecipient(from draft: BearyDraft) -> SearchUser? {
        guard let recipientUserId = draft.recipientId else { return nil }
        return SearchUser(id: recipientUserId, displayName: draft.recipientName, handle: nil, avatarUrl: draft.recipientAvatar, coverUrl: nil)
    }

    /// 草稿可见性恢复：index 与 selectedVisibilityPublished 同步写（发布
    /// 即读后者，只写 index 不动它仍会发出私密）；ephemeral=true 时恢复为
    /// 限时态（公开 + 限时标记），老草稿无限时键时缺省 false，走旧私密/公开态；
    /// 好友第一期：index=2 恢复为仅好友档；非法 index 一律按私密兜底。restoreDraft 与 loadDraftFromBox 两路共用。
    /// （旧“限时开时钮锁死”口径随开关删除而作废：恢复后菜单仍可点开重选。）
    private func restoreVisibility(index: Int, ephemeral: Bool = false) {
        if ephemeral {
            selectedVisibilityPublished = true
            selectedVisibilityFriends = false
            isEphemeral = true
        } else if index == 2 {
            selectedVisibilityPublished = false
            selectedVisibilityFriends = true
            isEphemeral = false
        } else {
            let restoredIndex = index == 1 ? 1 : 0
            selectedVisibilityPublished = restoredIndex == 1
            selectedVisibilityFriends = false
            isEphemeral = false
        }
        refreshVisibilityButton()
        refreshMetaRow()
    }

    /// v3 引用快照还原为选引用对象：quoteId 为空即无引用；已删标记照原样带回，
    /// 快照正文在已删态下不展示（见 refreshQuoteSection 的已删行）。
    /// 审计 26-2：非已删快照恢复即带 isPendingVerification 占位标记——
    /// 两条恢复路径（restoreDraft / 草稿箱）共用此处，验权通过前只露占位行，
    /// 不渲染旧正文与缩略图。
    private func restoredQuote(from draft: BearyDraft) -> SelectedQuote? {
        guard let quoteEntryId = draft.quoteId else { return nil }
        // 审计 2026-11-02 第十节：草稿还原同样走有效态——存量限时篇过期后
        // 还原即私密，不再沿用草稿保存时的原始 isPublic。
        let nowMs = Date.nowMs
        let restoredIsPublic: Bool? = {
            guard let pub = draft.quoteIsPublic else { return nil }
            if let until = draft.quoteEphemeralUntil, until <= nowMs { return false }
            return pub
        }()
        return SelectedQuote(entryId: quoteEntryId, content: draft.quoteContent ?? "", createdAt: draft.quoteCreatedAt, authorName: draft.quoteAuthorName, authorAvatar: draft.quoteAuthorAvatar, authorId: nil, isMine: nil, authorHandle: nil, images: draft.quoteImages, isPublic: restoredIsPublic, publishAt: nil, imgDims: nil, isDeleted: draft.quoteDeleted, visibility: draft.quoteVisibility, ephemeralUntil: draft.quoteEphemeralUntil, isPendingVerification: draft.quoteDeleted == false)
    }

    /// 恢复后校验引用是否还在：快照只能证明“选过”，不能证明“还在”。
    /// 只读单篇接口；仅 notFound 才翻为已删态并落盘标记（下次恢复直接显已删，
    /// 不再请求），403（isPermissionDenied）与 404 同等处理为终态——收起引用
    /// 卡并清除旧快照（不是删除，不挂已删行）；其他失败（离线/未登录/服务端
    /// 错）一律保留快照，不误判已删（占位行继续显示，下次恢复重新校验）。
    /// 回包时若引用已被用户换掉或清除，不碰当前引用。
    /// B6：回包占位/明确无权限时收起旧预览（清正文/缩略图，ID 与移除入口保留）。
    private func verifyRestoredQuote() {
        guard let quote = selectedQuote, quote.isDeleted == false else { return }
        let quoteEntryId = quote.entryId
        BearyAPI.shared.fetchEntry(id: quoteEntryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let currentQuote = self.selectedQuote, currentQuote.entryId == quoteEntryId, currentQuote.isDeleted == false else { return }
                switch result {
                case .success(let fetched):
                    // B6：回包占位或明确无权限时收起旧预览；仅好友档走互关校验
                    // （与详情门 / BearyQuoteGate 同口径）；可预览时按 #6 同步
                    // 刷新正文/图片/createdAt（见 applyRestoredQuoteVerified）。
                    let viewerId = SessionManager.shared.currentUser?.id
                    let viewerIsAuthor = fetched.isMine == true || (fetched.authorId != nil && viewerId != nil && fetched.authorId == viewerId)
                    if fetched.placeholder == true || (!viewerIsAuthor && !BearyEphemeral.isEffectivelyPublic(fetched) && !fetched.isFriendsOnly) {
                        self.applyRestoredQuoteUnavailable(currentQuote: currentQuote, fetched: fetched)
                        return
                    }
                    if fetched.isFriendsOnly, !viewerIsAuthor {
                        if SessionManager.shared.isLoggedIn, let authorId = fetched.authorId {
                            BearyAPI.shared.fetchFollowState(userId: authorId) { [weak self] stateResult in
                                DispatchQueue.main.async {
                                    guard let self = self else { return }
                                    guard let currentQuote = self.selectedQuote, currentQuote.entryId == quoteEntryId, currentQuote.isDeleted == false else { return }
                                    let mutual: Bool = {
                                        if case .success(let state) = stateResult {
                                            return (state.mutual ?? false) || ((state.following ?? false) && (state.followedBy ?? false))
                                        }
                                        return false
                                    }()
                                    if mutual {
                                        self.applyRestoredQuoteVerified(currentQuote: currentQuote, fetched: fetched)
                                    } else {
                                        self.applyRestoredQuoteUnavailable(currentQuote: currentQuote, fetched: fetched)
                                    }
                                }
                            }
                        } else {
                            // 未登录看不到仅好友篇（与详情门同口径 fail-closed）。
                            self.applyRestoredQuoteUnavailable(currentQuote: currentQuote, fetched: fetched)
                        }
                        return
                    }
                    self.applyRestoredQuoteVerified(currentQuote: currentQuote, fetched: fetched)
                    return
                case .failure(let fetchError):
                    if case .notFound = fetchError {
                        self.selectedQuote = SelectedQuote(entryId: currentQuote.entryId, content: "", createdAt: nil, authorName: nil, authorAvatar: nil, authorId: nil, isMine: nil, authorHandle: nil, images: [], isPublic: nil, publishAt: nil, imgDims: nil, isDeleted: true)
                        self.refreshQuoteSection()
                        self.refreshToolStrip()
                        self.saveDraftNow()
                    } else if fetchError.isPermissionDenied {
                        // 审计 26-2：403 与 404 同等处理为终态——来源已无权查看，
                        // 收起引用卡并清除旧快照（selectedQuote 置空 + 落盘，
                        // 草稿不再带旧引用 id/正文/缩略图）；不是删除，不挂已删行。
                        self.selectedQuote = nil
                        self.refreshQuoteSection()
                        self.refreshToolStrip()
                        self.saveDraftNow()
                    }
                }
            }
        }
    }

    /// 恢复校验：回包可预览时刷新可见性等字段，并按 #6（第十轮）同步刷新正文/
    /// 图片/createdAt——引用是实时引用，草稿预览与发布后一致；来源后来改了正文
    /// 或图片，草稿里不再留旧预览。占位回包缺省时 ?? 兜底留旧快照；图片尺寸随
    /// 图片同刷（缺省留旧）。notFound→已删、离线→保留快照的口径不动。
    /// 补缺 P3-41：恢复后以最新有效可见性刷新快照并重算角标（原直接 return，快照恒旧）；
    /// 落盘使刷新跨杀 App 生效（已删分支同款 saveDraftNow）。
    private func applyRestoredQuoteVerified(currentQuote: SelectedQuote, fetched: Entry) {
        selectedQuote = SelectedQuote(entryId: currentQuote.entryId, content: fetched.content ?? currentQuote.content, createdAt: fetched.createdAt ?? currentQuote.createdAt, authorName: currentQuote.authorName, authorAvatar: currentQuote.authorAvatar, authorId: fetched.authorId, isMine: fetched.isMine, authorHandle: fetched.authorHandle, images: fetched.images ?? currentQuote.images, isPublic: BearyEphemeral.isEffectivelyPublic(fetched), publishAt: currentQuote.publishAt, imgDims: fetched.imgDims ?? currentQuote.imgDims, isDeleted: false, visibility: fetched.visibility, ephemeralUntil: fetched.ephemeralUntil)
        refreshQuoteSection()
        saveDraftNow()
    }

    /// B6 恢复校验：回包占位或明确无权限时收起旧预览——清掉正文和缩略图，
    /// 保留引用 ID 与移除入口（isDeleted 仍 false，下次恢复重新校验，可恢复）。
    private func applyRestoredQuoteUnavailable(currentQuote: SelectedQuote, fetched: Entry) {
        selectedQuote = SelectedQuote(entryId: currentQuote.entryId, content: "", createdAt: currentQuote.createdAt, authorName: currentQuote.authorName, authorAvatar: currentQuote.authorAvatar, authorId: fetched.authorId, isMine: fetched.isMine, authorHandle: fetched.authorHandle, images: [], isPublic: BearyEphemeral.isEffectivelyPublic(fetched), publishAt: currentQuote.publishAt, imgDims: nil, isDeleted: false, visibility: fetched.visibility, ephemeralUntil: fetched.ephemeralUntil, isUnavailable: true)
        refreshQuoteSection()
        refreshToolStrip()
        saveDraftNow()
    }

    /// 发布成功 / 丢弃草稿时：只清本篇草稿 + 本篇全部本地图片文件 + 换掉 clientReq。
    /// 多槽下绝不能整库清，否则会误删其他篇。服务端孤 key 无删除接口，残留是已知可接受项（见文末注）。
    /// 第九轮 05：删库走带成败回传的 deleteAsyncReporting，确认记录删除成功后
    /// 再清图——删库失败时记录仍在，图片必须保留（未上传的草稿图没有服务端 key，
    /// 删了无法恢复）；清理失败可留孤文件。发布成功路径传 notifyOnDeleteFailure: false：
    /// 发布已成功，失败 toast 会与“已发布”冲突，残留草稿仍在草稿箱可见、可手动删。
    /// P2-11：图片删除同样走 ioQueue——确认记录已删后把删图入队（删前再核对引用），
    /// 退场不再等删图；无记录时同样走后台队列。
    private func clearDraftAndFiles(notifyOnDeleteFailure: Bool = true) {
        // 本地文件名先快照：删库是异步的，回调时 imageItems 可能已被重置。
        let localNames = imageItems.compactMap { $0.localFile }
        // 视频本地文件（mp4＋封面）随丢弃一起清：文件名是本篇专属 UUID，
        // 不会被其他草稿引用；发布成功不走这里（PublishCenter.succeed 清）。
        let discardVideoFile = videoItem?.localFile
        let discardVideoPosterFile = videoItem?.posterFile
        let discardVideoAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        let draftIdValue = currentDraftId
        // 归属账号先捕获再清绑定：删记录与删图须删打开时绑定账号的桶（清绑定后 composerOriginAccountId 已是 nil）。
        let clearAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        currentDraftId = nil
        clearedCurrentDraftId = nil
        draftClientReq = nil
        draftTimeZoneName = nil
        // 发布绑定与打开时绑定随篇清掉：丢弃/发布成功后不再有“本篇发起账号”，
        // 下一篇发布重新捕获，不被旧绑定误拦。原日记已公开态同清。
        publishOriginAccountId = nil
        sourceAlreadyPublishedQuoteId = nil
        composerOriginAccountId = nil
        draftStatusLevel = nil
        updateDraftStatusLabel()
        if let draftIdValue = draftIdValue {
            BearyDraftStore.deleteAsyncReporting(draftId: draftIdValue, forAccount: clearAccountId) { [weak self] deleted in
                guard let self = self else { return }
                if deleted {
                    // P2-11：记录已确认删除，删图走 ioQueue（删前再核对引用），不在主线程同步删。
                    BearyDraftImageStore.deletePairsIfUnreferencedAsync(localNames, excludingDraftId: nil, forAccount: clearAccountId)
                    BearyDraftStore.ioQueue.async {
                        BearyDraftImageStore.deleteDiaryVideo(videoFile: discardVideoFile, posterFile: discardVideoPosterFile, accountId: discardVideoAccountId)
                    }
                } else if notifyOnDeleteFailure {
                    self.showToast(message: "草稿删除失败，草稿仍在草稿箱，图片已保留")
                }
                self.refreshDraftPillWidth()
            }
        } else {
            // 无草稿记录：只有未落盘的本地图，同样走后台队列清掉。
            BearyDraftImageStore.deletePairsIfUnreferencedAsync(localNames, excludingDraftId: nil, forAccount: clearAccountId)
            BearyDraftStore.ioQueue.async {
                BearyDraftImageStore.deleteDiaryVideo(videoFile: discardVideoFile, posterFile: discardVideoPosterFile, accountId: discardVideoAccountId)
            }
            refreshDraftPillWidth()
        }
    }

    // MARK: - 草稿箱（BearyDraftBoxViewController 由草稿箱代理新建文件提供，只调用不定义）

    @objc private func didTapDraftBox() {
        // P3-5：编辑态草稿 pill 仍不开箱（行为不变），给提示不再静默 return。
        if isEditMode {
            showToast(message: "编辑日记时不能打开草稿箱")
            return
        }
        // P1-14：发布在途时不开箱（冻结已禁 pill，此为第二道守卫），
        // 否则切草稿会把在途发布的那篇换掉/删错篇。
        if isPublishing {
            showToast(message: BearyRepeatedCopy.publishing)
            return
        }
        // presented 守卫 + 在途标记（E4-3）：连点不叠开两个草稿箱。
        if presentedViewController != nil || isDraftBoxPresenting { return }
        // 有内容先落盘当前篇，再开箱（箱内计数含当前篇）；空白编辑器不建空草稿。
        // 落盘已走后台队列，开箱等存完回调再 present，计数不滞后。
        let openBox: () -> Void = { [weak self] in
            guard let self = self else { return }
            // P0-2：落盘排队期间用户已点发布（发布在途），此时不开箱——
            // 箱内切篇会换掉在途发布的那篇，之后回包清理就与新篇交错。
            if self.isPublishing {
                self.showToast(message: BearyRepeatedCopy.publishing)
                return
            }
            if self.presentedViewController != nil || self.isDraftBoxPresenting { return }
            self.isDraftBoxPresenting = true
            // 弹窗审计 E1-18：草稿箱内部已统一退场——新建/打开先退场、
            // dismiss 后再调回调，故编辑器侧不再另行 dismiss。
            let box = BearyDraftBoxViewController(
                onNew: { [weak self] in
                    self?.openBlankDraftFromBox()
                },
                onOpen: { [weak self] draft in
                    self?.loadDraftFromBox(draft)
                }
            )
            // DF-2 接线（收尾）：箱内删正在写草稿时通知编辑器，编辑器清 currentDraftId，
            // 下次落盘不再复活已删草稿；箱内“正在写”标记以 currentDraftId 为准。
            box.currentDraftId = self.currentDraftId
            // 无障碍：草稿箱纯关闭后焦点回草稿钮（新建／打开走回调时不发）。
            box.accessibilityFocusReturnElement = self.draftPillButton
            box.onDeleteCurrentDraft = { [weak self] deletedId in
                guard let self = self else { return }
                // 2026-11-14 点仍要关闭后已删草稿复活修：盒子删任何一篇都
                // 通知，先记进已删集合，拦住随后落地的 restoreDraft 快照。
                self.deletedDraftIdsSinceOpen.insert(deletedId)
                if self.currentDraftId == deletedId {
                    // 审计 P1-9：记下被清掉的那篇 id，供撤销恢复时比对绑回。
                    self.clearedCurrentDraftId = deletedId
                    // P1-16：只清 currentDraftId 会让新篇复用旧幂等键——
                    // 删“正在写”草稿时 clientReq 一并清掉，下次落盘重新生成。
                    self.draftClientReq = nil
                    // 2026-11-14：光清槽位不够——编辑器里还留着这篇内容，
                    // 下次落盘会以新 id 把它复活；整页清成空白。打开时绑定
                    // 的原账号不随空白重置（新篇落盘仍走原账号桶）。
                    let originAccount = self.composerOriginAccountId
                    self.resetEditorToBlank()
                    self.composerOriginAccountId = originAccount
                }
            }
            // 审计 P1-9：箱内撤销恢复正在写草稿时绑回编辑器——仅当恢复的正是
            // 刚被清掉的那篇（clearedCurrentDraftId 比对，防串篇）且编辑器未接新篇时；
            // 不满足时恢复的篇仍在箱里，点开即是原有 onOpen 路径，不丢数据。
            box.onUndoCurrentDraft = { [weak self] draft in
                guard let self = self else { return }
                // 2026-11-14：撤销后该篇又活了，从已删集合里摘掉，恢复落地不再拦它。
                self.deletedDraftIdsSinceOpen.remove(draft.draftId)
                if self.currentDraftId == nil, draft.draftId == self.clearedCurrentDraftId {
                    self.currentDraftId = draft.draftId
                    self.clearedCurrentDraftId = nil
                    // 审计 P1-9：幂等键成对绑回——只绑 draftId 不绑 clientReq 时，
                    // 下次自动保存（draftClientReq == nil 即生成新键）会以新键
                    // 落盘，覆盖箱内撤销刚写回的旧键；与 loadDraftFromBox /
                    // restoreDraft 的成对绑回一致。
                    self.draftClientReq = draft.clientReq
                    self.draftTimeZoneName = draft.tzName
                    // 2026-11-14：删时已把编辑器清成空白（防落盘复活），撤销
                    // 后把内容接回来；编辑器已有新内容时不动，恢复的篇仍在
                    // 箱里、点开即是原有 onOpen 路径。
                    if !self.hasEditorContent() {
                        self.loadDraftFromBox(draft)
                    }
                }
            }
            BearySystemSheet.present(box, from: self) { [weak self] in
                self?.isDraftBoxPresenting = false
            }
        }
        if hasEditorContent() {
            // 保存失败时不开箱：失败时当前内容只在内存，箱内切篇
            // （loadDraftFromBox）无脏检查、直接覆盖编辑器，切篇即抹除。
            // 留页提示重试；成功时走原路径不变。
            saveDraftNow { [weak self] result in
                guard let self = self else { return }
                if result.succeeded {
                    openBox()
                }
                // 失败不开箱：失败态已由工具行原位状态行（“草稿保存失败”＋重试钮）
                // 原位提示，不再另弹全局 toast。
            }
        } else {
            openBox()
        }
    }

    /// 草稿箱“新建日记”：有内容先走守卫（继续写 / 保留并新建 / 丢弃并新建），
    /// 无内容直接重置。v3 多槽下“保留并新建”成立：先落盘当前篇，再开空白新篇，
    /// 当前篇留在箱里不删；取消与发布逻辑不在这里，不动。
    private func openBlankDraftFromBox() {
        if isEditMode { return }
        // P0-2：发布在途不切篇，等回包后再切。
        if isPublishing {
            showToast(message: BearyRepeatedCopy.publishing)
            return
        }
        if hasEditorContent() {
            // 原 actionSheet 无标题，底 sheet 标题传空（只显说明＋按钮，不另起文案）。
            BearyConfirmSheet.show(from: self, title: "", message: "当前内容还没发布，换成空白新日记吗？", actions: [
                BearyConfirmSheet.Action(title: "继续写", style: .cancel),
                BearyConfirmSheet.Action(title: "保留并新建", style: .default) { [weak self] in
                    guard let self = self else { return }
                    // 落盘走后台队列：存完回调里再重置（快照在 saveDraftNow 调用时已拍，
                    // 存完前切篇的状态守卫见 saveDraftNow 完成回调）。
                    // R14 P1-6：走带版本＋身份复核的退出保存（saveDraftVersionedForExit）——
                    // 等待期间输入的字若没进首拍快照，回包时版本已变就以最新内容再存一轮
                    // 再清空，清空前再比对 currentDraftId，确认保存的是最新版本才清空；
                    // 等待期间编辑器冻结＋状态行显“保存中…”，冲突操作被锁住。
                    // 完成回调带 DraftSaveResult：失败时不重置、内容原样保留并 toast
                    // 明示重试（关闭路径同款口径：拒绝震动＋拒绝音＋状态行已置红）；
                    // 成功才开空白新篇。
                    self.saveDraftVersionedForExit { [weak self] result in
                        guard let self = self else { return }
                        guard result.succeeded else {
                            BearyIconMotion.playDenyShake(on: self.cancelButton, key: "bearyDenyShake")
                            self.showToast(message: result.hadPreviousSavedVersion
                                ? "草稿保存失败，当前内容仍保留在此页，上次保存的草稿未受影响，再点一次保留并新建重试"
                                : "草稿保存失败，当前内容仍保留在此页，再点一次保留并新建重试")
                            return
                        }
                        self.resetEditorToBlank()
                    }
                },
                BearyConfirmSheet.Action(title: "丢弃并新建", style: .destructive) { [weak self] in
                    guard let self = self else { return }
                    self.clearDraftAndFiles()
                    self.resetEditorToBlank()
                },
            ])
        } else {
            clearDraftAndFiles()
            resetEditorToBlank()
        }
    }

    /// 编辑器有无实质内容（C10：心情是常驻选择、不算内容——纯心情不建草稿；
    /// P2：正文按 trim 后算，纯空格不算有内容，与 saveDraftNow 的落盘口径一致；
    /// trimmedContent 本身已排除拼音组合串，纯组词也不算有内容）。
    private func hasEditorContent() -> Bool {
        if !headlineText.isEmpty { return true }
        if !trimmedContent().isEmpty { return true }
        if selectedWeather != nil { return true }
        if selectedRecipient != nil { return true }
        if selectedQuote != nil { return true }
        // 批 E：只选了位置也算有内容（与天气/@/引用同口径），防丢弃流程把位置篇当空白扔掉。
        if selectedLocation != nil { return true }
        if !imageItems.isEmpty { return true }
        return false
    }

    /// 重置为空白新日记：清字段与图片视图、当前篇槽位与 clientReq（存储删除由调用方决定：
    /// 丢弃路径先调 clearDraftAndFiles 删本篇，保留路径先调 saveDraftNow 落盘本篇，
    /// 这里只清视图与槽位，不重复删存文件）。
    private func resetEditorToBlank() {
        draftTimer?.invalidate()
        setBodyAttributedText("")
        // 空白新日记：标题输入框同清（按无标题处理）。
        setHeadlineText("")
        selectedWeather = nil
        selectedTemperature = nil
        selectedTags = []
        originalTags = []
        // 切空白：上一篇在途自动填天气回包即过期作废，不写进新篇（见 weatherFetchGeneration）。
        weatherFetchGeneration += 1
        selectedRecipient = nil
        selectedQuote = nil
        // 批 E：重置为空白时位置与编辑原快照同清，行随之隐藏。
        selectedLocation = nil
        originalLocation = nil
        refreshMetaRow()
        refreshTagsRow()
        // 112：空白新日记不得继承上一篇的可见性/限时态——编辑器每次
        // 默认私密、不记住上次选择。
        selectedVisibilityPublished = false
        selectedVisibilityFriends = false
        isEphemeral = false
        refreshVisibilityButton()
        setQuotePanelOpen(false)
        removeAllImageViews()
        // 内联 GIF 随篇清掉（首帧缓存同清；上传在途的 GIF 回包后只进库，不插进正文）。
        inlineGifKeys = []
        gifFirstFrames = [:]
        // 只清视图与槽位，不碰存储：删篇由调用方决定（丢弃路径先调 clearDraftAndFiles
        // 删本篇，保留路径先调 saveDraftNow 落盘本篇）；这里再整库清会误删其他篇。
        currentDraftId = nil
        draftClientReq = nil
        draftTimeZoneName = nil
        // P1-4：空白新篇重新计，已发布标记清掉。
        publishedCurrentDraft = false
        // 空白新篇不再继承上一篇的发布绑定与部分成功态。
        publishOriginAccountId = nil
        sourceAlreadyPublishedQuoteId = nil
        composerOriginAccountId = nil
        draftStatusLevel = nil
        updateCountLabel()
        updatePublishState()
        refreshRecipientRow()
        refreshQuoteSection()
        refreshToolStrip()
        updateDraftStatusLabel()
        refreshDraftPillWidth()
        // P1-17：重置为空白后同款同步——正文区回落下限高，缓存同步，
        // 避免残留旧篇高度导致空白编辑器正文区过高/过矮。
        updateTextViewHeight()
        lastTextViewContentHeight = textView.contentSize.height
        updatePreferredContentSize()
        // 空白新篇无天气：自动取当地天气（见 autoFillWeatherIfNeeded）。
        autoFillWeatherIfNeeded()
    }

    /// 草稿箱打开某篇：正文/心情/图片/天气/@/引用按 v3 原样恢复；之后再保存、
    /// 发布、丢弃都只针对这一篇（currentDraftId 已切到该篇）。
    /// 第 25 轮 18 项：容器侧草稿箱选篇后载入——与编辑器内草稿箱 onOpen 同路径。
    func openDraftFromBox(_ draft: BearyDraft) {
        loadDraftFromBox(draft)
    }

    private func loadDraftFromBox(_ draft: BearyDraft) {
        if isEditMode { return }
        // P0-2：发布在途不切篇，等回包后再切——在途发布成功后只清提交的那篇，
        // 切篇本身须等回包，否则清理与新篇状态交错。
        if isPublishing {
            showToast(message: BearyRepeatedCopy.publishing)
            return
        }
        // 发布后台化：本篇正在发布中心跑发布（编辑器已退场），同样不切篇，
        // 等发布结束后再打开重发；否则新编辑器会与在途任务抢同一篇草稿。
        if BearyPublishCenter.shared.isPublishing(draftId: draft.draftId) {
            showToast(message: BearyRepeatedCopy.publishing)
            return
        }
        // 109：切篇先重置草稿状态——此前全程不碰 draftStatusLevel、不调
        // updateDraftStatusLabel()，工具栏状态行残留上一篇文案；对照组
        // resetEditorToBlank()/clearDraftAndFiles() 都会清状态并刷新。
        // 只清状态行，不改草稿保存逻辑（currentDraftId 等恢复原样走下文）。
        draftStatusLevel = nil
        updateDraftStatusLabel()
        draftTimer?.invalidate()
        removeAllImageViews()
        // 切篇即换发布绑定：上一篇的发起账号不带到新篇，新篇首次点发布时
        // 重新捕获；原日记已公开态例外——下文按新篇草稿持久标记重读
        // （见 selectedQuote 恢复处的 sourceAlreadyPublishedQuoteId）。
        publishOriginAccountId = nil
        sourceAlreadyPublishedQuoteId = nil
        // P0-1：切篇即按箱内草稿所属的当前账号重绑打开时绑定——箱内
        // 草稿来自当前账号桶，之后自动保存写该账号的桶，不沿用旧绑定。
        composerOriginAccountId = currentAccountIdForPublish()
        // P1-4：切到新篇，已发布标记清掉。
        publishedCurrentDraft = false
        currentDraftId = draft.draftId
        draftClientReq = draft.clientReq
        draftTimeZoneName = draft.tzName
        // 内联图预填：先从 draft.images 里分出内联图片键（只进 inlineGifKeys，
        // 不进图片条；[gif:] 记号引用的才是内联图，见 BearyGIF.isInlineImageKey），
        // 再 setBody/setHeadline——否则首渲时 [gif:] 解析不到 key。
        inlineGifKeys = draft.images.compactMap { $0.serverKey }.filter { BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }
        for key in inlineGifKeys { prefetchGIFFirstFrame(key: key) }
        setBodyAttributedText(draft.content)
        applyBodyLineHeight()
        // 草稿续写：标题回填进新输入框。
        setHeadlineText(draft.title)
        selectedTags = draft.tags ?? []
        selectedWeather = draft.weather
        selectedTemperature = draft.temperature
        // 切草稿：上一篇在途自动填天气回包即过期作废，不覆盖新篇天气（见 weatherFetchGeneration）。
        weatherFetchGeneration += 1
        refreshSelectedChips()
        refreshTagsRow()
        restoreVisibility(index: draft.visibilitySegmentIndex, ephemeral: draft.ephemeralEnabled)
        selectedRecipient = restoredRecipient(from: draft)
        selectedQuote = restoredQuote(from: draft)
        // 原日记已公开态：只认本篇草稿的持久标记，引用仍是同一篇原日记
        // 时点发布跳过门禁、只发新篇（见 didTapPublish）。
        sourceAlreadyPublishedQuoteId = draft.sourcePublished ? draft.quoteId : nil
        // 批 E：草稿箱打开某篇时位置同款恢复。
        let boxLocation = DiaryLocation(name: draft.locationName, district: draft.locationDistrict, latitude: draft.locationLatitude, longitude: draft.locationLongitude, country: draft.locationCountry, region: draft.locationRegion, city: draft.locationCity, street: draft.locationStreet)
        selectedLocation = boxLocation.isEmpty ? nil : boxLocation
        refreshMetaRow()
        setQuotePanelOpen(false)
        // 视频日记恢复（草稿箱切篇：旧项已由上方的 removeAllImageViews 清掉，
        // 见 restoreVideoItem；无视频的草稿不建项）。
        if let draftVideo = draft.video {
            restoreVideoItem(from: draftVideo, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
        }
        for img in draft.images {
            // 内联图不进图片条（只进 inlineGifKeys，见上）。
            guard img.serverKey.map({ BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }) != true else { continue }
            // 新模型：旧版存下的 failed 项（上传失败态）归一化为待传——
            // 本地文件在，发布时由发布中心上传；编辑模式仍按 state 原样建项。
            let failed = isEditMode && (img.state == .failed)
            let item = createImageItem(localImage: nil, key: img.serverKey, uploading: false, localFile: img.localFile, failed: failed)
            item.liveVideoKey = img.liveVideoKey
            // B1：待传实况才带本地视频文件名（已上传项只留 liveVideoKey，
            // 视频已在服务端，不再读本地 mov）；pending/failed 项按
            // state 原样建项，续传/重试走下文解码后的同一格。
            if img.liveVideoKey == nil {
                item.liveVideoFile = img.liveVideoFile
            }
            // 上传画质：恢复上传方式标记（与 restoreDraft 同款口径）。
            // 老草稿（无方式且无原图文件）按压缩计；无方式但有原图文件时按设置走；
            // 原图文件已不在时按压缩回落，不静默丢图。
            item.uploadMode = BearyUploadMode(rawValue: img.uploadMode ?? "")
            item.originalFile = img.originalFile
            item.originalBytes = img.originalBytes
            item.originalOversize = img.originalOversize
            if item.uploadMode == .original, let originalFile = item.originalFile,
               !BearyDraftImageStore.originalExists(originalFile) {
                item.uploadMode = .compressed
                item.originalFile = nil
                item.originalBytes = nil
                item.originalOversize = false
                item.fellBackFromOriginal = true
            } else if item.uploadMode == nil, item.originalFile == nil {
                item.uploadMode = .compressed
            } else if item.uploadMode == nil {
                item.uploadMode = BearyUploadQuality.modeForNewImage
            }
            insertImageItem(item)
            // 只有 key 的老项走远程缩略图；有本地文件的项等后台解码后填图。
            if img.localFile == nil, let key = img.serverKey,
               let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                item.imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 84 * UIScreen.main.scale)
            }
        }
        refreshImageStripVisibility()
        // 本地图后台解码（失败态不解码，重试点图时再读盘），解完再续传。
        // B1：待传实况视频同批读回内存（见 decodeRestoredImages），
        // 读不到的记 liveVideoMissing，续传时跳过、不静默变静态。
        // 内联图不进解码（无本地文件，见上）。
        let decodingImages = draft.images.filter { $0.serverKey.map({ BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }) != true }
        decodeRestoredImages(decodingImages, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId) { [weak self] decoded, liveVideos in
            guard let self = self else { return }
            self.applyRestoredImages(decoded: decoded, liveVideos: liveVideos)
            self.resumePendingUploads()
            // 录屏批 (c) 同款：草稿箱恢复的异步解码收尾时同步一次发布态。
            self.updatePublishState()
        }
        updateCountLabel()
        refreshRecipientRow()
        refreshQuoteSection()
        refreshToolStrip()
        refreshDraftPillWidth()
        verifyRestoredQuote()
        // 录屏批 (c) 同款：草稿箱恢复后同步一次发布启用态，放全部刷新之后。
        updatePublishState()
        // P1-17：切草稿后正文区高度同步（先按新正文定高、再同步高度缓存、
        // 最后按新高重算 sheet 高，避免正文区停在旧篇高度）。
        updateTextViewHeight()
        lastTextViewContentHeight = textView.contentSize.height
        updatePreferredContentSize()
        // 箱内草稿无已存天气时自动取当地天气（见 autoFillWeatherIfNeeded；有已存天气不重取）。
        autoFillWeatherIfNeeded()
    }

    /// 只拆视图不删文件（切草稿时旧篇文件仍归旧篇所有，删文件只在丢弃/发布成功时做）。
    private func removeAllImageViews() {
        // 切篇时在途的选图准备一并作废——旧批的项不再记入待定集
        //（其后台回调仍会走 stillThere 门，不再收尾旧批）。
        pendingChoiceAwaiting = []
        pendingChoiceBatchItems = []
        // 切草稿/重置时撤销缓冲一并提交（旧缓冲项不跟进新篇，见 commitPendingRemoval）。
        commitPendingRemoval()
        for item in imageItems {
            imageStackView.removeArrangedSubview(item.container)
            item.container.removeFromSuperview()
        }
        imageItems = []
        refreshImageStripVisibility()
        // 视频同款：切篇／重置时行撤下、在途上传取消（不删本地文件——
        // 文件仍属旧篇草稿记录，sweep 按引用保留，见 referencedLocalFiles）。
        if let item = videoItem {
            cancelVideoUpload(for: item)
        }
        setVideoItem(nil)
    }

    // MARK: - 编辑检查点（审计四轮增量 09）

    /// 当前编辑与服务端原文是否不一致（正文/标题/心情/天气/气温/位置/图片/实况/标签/引用/@）。
    /// 与原文一致时不写检查点（已有的也清掉），避免无意义的恢复提示；
    /// 编辑态保存钮的启用态也复用本口径（见 updatePublishState）。
    /// 编辑期 @ 生效值三态折算（与 performUpdate 的 PUT 口径同款）：
    /// 已改选 → 新 id；已清除 → nil；未动 → 原 @ id。
    private func currentMentionedUserId() -> Int? {
        if let recipient = selectedRecipient { return recipient.id }
        if editMentionCleared { return nil }
        return lockedMentionedUserId
    }

    private func isEditDirtyVsOriginal() -> Bool {
        guard let entry = editingEntry else { return false }
        if committedContent() != (entry.content ?? "") { return true }
        if headlineText != (entry.title ?? "") { return true }
        if selectedWeather != entry.weather { return true }
        if selectedTemperature != entry.temperatureC { return true }
        if selectedLocation != originalLocation { return true }
        if uploadedImageKeys() != (entry.images ?? []) { return true }
        if imageItems.contains(where: { $0.key == nil && $0.localFile != nil }) { return true }
        if uploadedLiveVideos() != (entry.liveVideos ?? [:]) { return true }
        // 视频：已上传 key 与原篇 video_key 比对；上传中／失败／未上传的
        // 视频行本身即改动（保存门已拦住上传中态，这里只判脏）。
        if uploadedVideo()?.key != entry.videoKey { return true }
        if videoItem != nil && uploadedVideo() == nil { return true }
        if selectedTags != originalTags { return true }
        // 引用：补拉在途/失败时 lockedQuote 尚未回填（nil），此时不判脏——
        // 否则打开即误判改过，退出会误弹丢弃提示；重试成功回填后即恢复准确。
        if !editQuoteFetchInFlight && !editQuoteFetchFailed && lockedQuote?.entryId != originalQuoteId() { return true }
        if currentMentionedUserId() != entry.mentionedUserId { return true }
        return false
    }

    /// 按当前编辑器状态拍检查点快照（图片条按 08 同款口径：有 key 或有本地文件
    /// 的项都进快照，未上传图 pending 态、失败图 failed 态）。
    private func buildEditCheckpoint(entryId: String, accountId: Int) -> BearyDraftStore.BearyEditCheckpoint {
        var images: [BearyDraftImageItem] = []
        for item in imageItems {
            guard item.key != nil || item.localFile != nil else { continue }
            let state: BearyDraftImageState
            if item.key != nil {
                state = .uploaded
            } else if item.failed {
                state = .failed
            } else {
                state = .pending
            }
            // B1：待传实况随 liveVideoFile 进检查点（与草稿保存同款）；不带它，
            // 恢复时视频读不回、续传只剩静图，实况静默变静态。
            images.append(BearyDraftImageItem(localFile: item.localFile, serverKey: item.key, state: state, liveVideoKey: item.liveVideoKey, liveVideoFile: item.liveVideoFile, uploadMode: item.uploadMode?.rawValue, originalFile: item.originalFile, originalBytes: item.originalBytes, originalOversize: item.originalOversize))
        }
        return BearyDraftStore.BearyEditCheckpoint(
            entryId: entryId,
            accountId: accountId,
            content: committedContent(),
            title: headlineText.isEmpty ? nil : headlineText,
            weather: selectedWeather,
            temperature: selectedTemperature,
            tags: selectedTags,
            locationName: selectedLocation?.name,
            locationDistrict: selectedLocation?.district,
            locationLatitude: selectedLocation?.latitude,
            locationLongitude: selectedLocation?.longitude,
            locationCountry: selectedLocation?.country,
            locationRegion: selectedLocation?.region,
            locationCity: selectedLocation?.city,
            locationStreet: selectedLocation?.street,
            images: images,
            quoteId: lockedQuote?.entryId,
            mentionedUserId: currentMentionedUserId(),
            mentionCleared: selectedRecipient == nil && editMentionCleared,
            updatedAt: Date().timeIntervalSince1970)
    }

    /// 立即写检查点（主线程只拍快照，写盘走 BearyDraftStore.ioQueue，主线程回传
    /// 真实成败）。与原文一致时不写盘、清掉旧检查点并回传成功。
    private func saveEditCheckpointNow(completion: ((Bool) -> Void)? = nil) {
        guard let entryId = editingEntry?.id, !entryId.isEmpty else {
            completion?(false)
            return
        }
        // 第三轮审计第 5 项：切到另一账号后不写检查点——不把原账号的修改
        // 写进新号桶，内容仍在内存与原号检查点里；按失败回传，关闭／冲刷
        // 路径沿旧口径留页重试。
        guard !isEditOriginMismatch() else {
            completion?(false)
            return
        }
        guard isEditDirtyVsOriginal() else {
            // 冲突后留住检查点（见 editConflictCheckpointKept）：当前版已存盘，
            // 回填后现场与新版一致即判不脏，旧口径会清掉刚存的版。
            if !editConflictCheckpointKept {
                BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: editCheckpointAccountId())
            }
            completion?(true)
            return
        }
        guard let accountId = editCheckpointAccountId() else {
            completion?(false)
            return
        }
        let checkpoint = buildEditCheckpoint(entryId: entryId, accountId: accountId)
        // 空检查点（标题正文双空）不存盘：正文空时发布被禁、提交不到 PUT，
        // 快照无可恢复的修改；有旧检查点一并清掉，防它留到下次打开误弹恢复框。
        guard !checkpoint.isEmptyText else {
            BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: editCheckpointAccountId())
            completion?(true)
            return
        }
        BearyDraftStore.ioQueue.async {
            let ok = BearyDraftStore.saveEditCheckpoint(checkpoint, forAccount: accountId)
            DispatchQueue.main.async {
                completion?(ok)
            }
        }
    }

    /// 编辑器回填完成后查一次检查点（每实例只弹一次；补拉二次调用时回填
    /// 未完成不查，末尾钩子天然只在完整回填后跑）。检查点与服务端原文
    /// 一致时不提示、直接清掉；不一致才挂起提示（viewDidAppear 后弹）。
    /// 回包时若用户已开始改（editorEditVersion 已变），不再提示——新改动
    /// 已由防抖检查点接管，旧检查点已被覆盖，提示只会问用户自己的新输入。
    private func maybeOfferEditCheckpointRestore() {
        guard isEditMode, !editCheckpointPromptShown, pendingEditCheckpoint == nil,
              let entryId = editingEntry?.id, !entryId.isEmpty else { return }
        // 第三轮审计第 5 项：恢复读盘认打开时绑定的原账号，不随重登改读新号桶。
        let accountId = editCheckpointAccountId()
        let baselineVersion = editorEditVersion
        BearyDraftStore.ioQueue.async { [weak self] in
            let checkpoint = BearyDraftStore.loadEditCheckpoint(entryId: entryId, forAccount: accountId)
            let checkpointError = BearyDraftStore.lastEditCheckpointError
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard let checkpoint = checkpoint else {
                    // 审计三轮 03：检查点已损坏——原始文件与备份都保留，告诉用户，
                    // 只有明确放弃才清掉，不自动删、不静默丢。
                    if let error = checkpointError, error.entryId == entryId {
                        self.editCheckpointPromptRetries = 0
                        self.maybePresentCorruptCheckpointPrompt(error: error, entryId: entryId)
                    }
                    return
                }
                guard self.isEditMode, self.editingEntry?.id == entryId,
                      self.editorEditVersion == baselineVersion,
                      self.pendingEditCheckpoint == nil else { return }
                // 空检查点（标题正文双空）直接丢弃、不弹恢复框：它是更早一次
                // 删光正文后防抖存下的快照，恢复只会把原文盖空；正文空本就发不出去。
                if checkpoint.isEmptyText {
                    BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: accountId)
                    return
                }
                guard self.editCheckpointDiffersFromOriginal(checkpoint) else {
                    BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: accountId)
                    return
                }
                self.editCheckpointPromptRetries = 0
                self.pendingEditCheckpoint = checkpoint
                self.maybePresentEditCheckpointPrompt()
            }
        }
    }

    /// 检查点与当前服务端原文是否不一致（与 isEditDirtyVsOriginal 同口径，
    /// 只是比对对象是检查点快照而非编辑器现场值）。
    private func editCheckpointDiffersFromOriginal(_ checkpoint: BearyDraftStore.BearyEditCheckpoint) -> Bool {
        guard let entry = editingEntry else { return false }
        if checkpoint.content != (entry.content ?? "") { return true }
        if (checkpoint.title ?? "") != (entry.title ?? "") { return true }
        if checkpoint.weather != entry.weather { return true }
        if checkpoint.temperature != entry.temperatureC { return true }
        let checkpointLocation = DiaryLocation(name: checkpoint.locationName, district: checkpoint.locationDistrict, latitude: checkpoint.locationLatitude, longitude: checkpoint.locationLongitude, country: checkpoint.locationCountry, region: checkpoint.locationRegion, city: checkpoint.locationCity, street: checkpoint.locationStreet)
        let checkpointLocationValue: DiaryLocation? = checkpointLocation.isEmpty ? nil : checkpointLocation
        if checkpointLocationValue != originalLocation { return true }
        let checkpointKeys = checkpoint.images.compactMap { $0.serverKey }
        if checkpointKeys != (entry.images ?? []) { return true }
        if checkpoint.images.contains(where: { $0.serverKey == nil && $0.localFile != nil }) { return true }
        let checkpointLiveVideos = Dictionary(checkpoint.images.compactMap { img -> (String, String)? in
            guard let key = img.serverKey, let liveKey = img.liveVideoKey else { return nil }
            return (key, liveKey)
        }, uniquingKeysWith: { first, _ in first })
        if checkpointLiveVideos != (entry.liveVideos ?? [:]) { return true }
        if checkpoint.quoteId != originalQuoteId() { return true }
        if checkpoint.mentionedUserId != entry.mentionedUserId { return true }
        if checkpoint.mentionCleared, entry.mentionedUserId != nil { return true }
        return false
    }

    /// 弹恢复提示（viewDidAppear 后；存量引用提示在上时等 1 秒重试、最多 3 次，
    /// 仍被挡时放弃本次提示、检查点留盘，下次进编辑器再问）。
    private func maybePresentEditCheckpointPrompt() {
        guard isEditMode, !editCheckpointPromptShown, let checkpoint = pendingEditCheckpoint else { return }
        guard composerDidAppear else { return }
        guard presentedViewController == nil else {
            guard editCheckpointPromptRetries < 3 else { return }
            editCheckpointPromptRetries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self else { return }
                self.maybePresentEditCheckpointPrompt()
            }
            return
        }
        editCheckpointPromptShown = true
        pendingEditCheckpoint = nil
        let message = NSLocalizedString("composer.edit_checkpoint.restore_message", comment: "")
        // 底部弹窗口径（#932）：新弹窗一律走通用确认底 sheet，不再新写居中 Alert。
        BearyConfirmSheet.show(from: self, title: "恢复未提交的修改？", message: message, actions: [
            BearyConfirmSheet.Action(title: "恢复", style: .default, handler: { [weak self] in
                guard let self = self else { return }
                self.applyEditCheckpoint(checkpoint)
            }),
            BearyConfirmSheet.Action(title: "放弃", style: .destructive, handler: { [weak self] in
                guard let self = self else { return }
                if let entryId = self.editingEntry?.id, !entryId.isEmpty {
                    BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: self.editCheckpointAccountId())
                }
            }),
        ])
    }

    /// 损坏检查点提示（审计三轮 03）：解码失败或身份不符时弹一次——原始文件与
    /// 损坏备份都保留在盘上，用户明确点“放弃并清除”才清掉；点“暂不处理”则留盘，
    /// 下次进编辑器再问。弹层被挡时与恢复提示同款 1 秒重试、最多 3 次。
    private func maybePresentCorruptCheckpointPrompt(error: BearyDraftStore.EditCheckpointLoadError, entryId: String) {
        guard isEditMode, !editCheckpointPromptShown else { return }
        guard composerDidAppear else { return }
        guard presentedViewController == nil else {
            guard editCheckpointPromptRetries < 3 else { return }
            editCheckpointPromptRetries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self else { return }
                self.maybePresentCorruptCheckpointPrompt(error: error, entryId: entryId)
            }
            return
        }
        editCheckpointPromptShown = true
        let message: String
        switch error {
        case .corrupt:
            message = "修改已损坏，无法在这里恢复（原始副本仍在手机里，可在反馈时附上）。"
        case .identityMismatch:
            message = NSLocalizedString("account.changed_checkpoint", comment: "")
        }
        BearyConfirmSheet.show(from: self, title: "上次的修改无法恢复", message: message, actions: [
            BearyConfirmSheet.Action(title: "放弃并清除", style: .destructive, handler: { [weak self] in
                guard let self = self else { return }
                BearyDraftStore.clearEditCheckpointAsync(entryId: entryId)
            }),
            BearyConfirmSheet.Action(title: "暂不处理", style: .cancel, handler: nil),
        ])
    }

    /// 把检查点内容应用回编辑器（正文/标题/天气/气温/位置/图片条）。
    /// 编辑永久可改，不再按期限冻结；检查点本身不清——仍是未提交的修改，
    /// 再崩溃仍可恢复；提交成功（performUpdate）或取消时才清。
    private func applyEditCheckpoint(_ checkpoint: BearyDraftStore.BearyEditCheckpoint) {
        setBodyAttributedText(checkpoint.content)
        setHeadlineText(checkpoint.title)
        selectedWeather = checkpoint.weather
        selectedTemperature = checkpoint.temperature
        selectedTags = checkpoint.tags ?? []
        // 原快照仍以服务端原篇为准（不是检查点值），否则恢复后的标签改动
        // 与原快照相同、PUT 漏发 tags，改动丢了。
        originalTags = editingEntry?.tags ?? []
        let checkpointLocation = DiaryLocation(name: checkpoint.locationName, district: checkpoint.locationDistrict, latitude: checkpoint.locationLatitude, longitude: checkpoint.locationLongitude, country: checkpoint.locationCountry, region: checkpoint.locationRegion, city: checkpoint.locationCity, street: checkpoint.locationStreet)
        selectedLocation = checkpointLocation.isEmpty ? nil : checkpointLocation
        // 引用/写给恢复（审计 #47）：写给已清除 → 记 cleared；改选 → 按 id 重建
        // chip（名未知时显“用户”，PUT 值正确）；未动不碰。引用被删 → 清
        // lockedQuote；引用换成别篇 → 按 id 拉回被引篇重建（见 restoreCheckpointQuote）。
        if checkpoint.mentionCleared {
            selectedRecipient = nil
            editMentionCleared = true
        } else if let mentionedId = checkpoint.mentionedUserId, mentionedId != editingEntry?.mentionedUserId {
            selectedRecipient = SearchUser(id: mentionedId, displayName: nil, handle: nil, avatarUrl: nil, coverUrl: nil)
            editMentionCleared = false
        }
        refreshRecipientRow()
        if checkpoint.quoteId != lockedQuote?.entryId {
            if checkpoint.quoteId == nil {
                lockedQuote = nil
                refreshQuoteSection()
            } else if let quoteId = checkpoint.quoteId {
                restoreCheckpointQuote(quoteId: quoteId)
            }
        }
        refreshSelectedChips()
        refreshTagsRow()
        refreshMetaRow()
        rebuildImageItemsFromCheckpoint(checkpoint.images, accountId: checkpoint.accountId)
        refreshImageStripVisibility()
        updateTextViewHeight()
        updatePublishState()
        // 检查点无已存天气时自动取当地天气（见 autoFillWeatherIfNeeded；有已存天气不重取）。
        autoFillWeatherIfNeeded()
    }

    /// 检查点引用换篇恢复：按 id 拉被引篇，按选引用页同款字段重建 lockedQuote；
    /// 失败时立 editQuoteFetchFailed 禁发（防 PUT 误清引用），检查点留盘不删，
    /// 下次重进编辑器可再问恢复。
    private func restoreCheckpointQuote(quoteId: String) {
        editQuoteFetchInFlight = true
        refreshQuoteSection()
        updatePublishState()
        BearyAPI.shared.fetchEntry(id: quoteId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.editQuoteFetchInFlight = false
                switch result {
                case .success(let entry):
                    guard let entryId = entry.id, let content = entry.content else {
                        self.editQuoteFetchFailed = true
                        self.pendingCheckpointQuoteId = quoteId
                        self.refreshQuoteSection()
                        self.updatePublishState()
                        return
                    }
                    self.editQuoteFetchFailed = false
                    self.pendingCheckpointQuoteId = nil
                    self.lockedQuote = SelectedQuote(entryId: entryId, content: content, createdAt: entry.createdAt, authorName: entry.authorName, authorAvatar: entry.authorAvatar, authorId: entry.authorId, isMine: entry.isMine, authorHandle: entry.authorHandle, images: entry.images ?? [], isPublic: BearyEphemeral.isEffectivelyPublic(entry), publishAt: entry.publishAt, imgDims: entry.imgDims, isDeleted: false, visibility: entry.visibility, ephemeralUntil: entry.ephemeralUntil)
                    self.refreshQuoteSection()
                    self.updatePublishState()
                case .failure:
                    self.editQuoteFetchFailed = true
                    self.pendingCheckpointQuoteId = quoteId
                    self.refreshQuoteSection()
                    self.updatePublishState()
                }
            }
        }
    }

    /// 按检查点重建图片条：原图与未上传本地图都建项；本地缩略图后台解码后
    /// 贴回，随后按草稿恢复同款 resumePendingUploads（有本地文件、无 key、
    /// 非失败态自动重传；失败态等用户点图重试）。
    private func rebuildImageItemsFromCheckpoint(_ images: [BearyDraftImageItem], accountId: Int? = nil) {
        removeAllImageViews()
        for img in images {
            let item = createImageItem(localImage: nil, key: img.serverKey, uploading: false, localFile: img.localFile, failed: img.state == .failed)
            item.liveVideoKey = img.liveVideoKey
            // B1：待传实况才带本地视频文件名（已上传项只留 liveVideoKey，
            // 视频已在服务端，不再读本地 mov）；pending/failed 项按
            // state 原样建项，续传/重试走下文解码后的同一格（与草稿恢复同款）。
            if img.liveVideoKey == nil {
                item.liveVideoFile = img.liveVideoFile
            }
            // 上传画质：恢复上传方式标记。老草稿（无方式且无原图文件）
            // 按压缩计；无方式但有原图文件时按设置走；原图文件已不在
            // 时按压缩回落，不静默丢图。
            item.uploadMode = BearyUploadMode(rawValue: img.uploadMode ?? "")
            item.originalFile = img.originalFile
            item.originalBytes = img.originalBytes
            item.originalOversize = img.originalOversize
            if item.uploadMode == .original, let originalFile = item.originalFile,
               !BearyDraftImageStore.originalExists(originalFile) {
                item.uploadMode = .compressed
                item.originalFile = nil
                item.originalBytes = nil
                item.originalOversize = false
                item.fellBackFromOriginal = true
            } else if item.uploadMode == nil, item.originalFile == nil {
                item.uploadMode = .compressed
            } else if item.uploadMode == nil {
                item.uploadMode = BearyUploadQuality.modeForNewImage
            }
            insertImageItem(item)
            if img.localFile == nil, let key = img.serverKey, let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                item.imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 84 * UIScreen.main.scale)
            }
        }
        // 本地图后台解码与草稿恢复共用 decodeRestoredImages：待传实况视频同批
        // 读回内存，读不到的记 liveVideoMissing 并提示重选，不静默变静态。
        let decodingImages = images
        decodeRestoredImages(decodingImages, accountId: accountId) { [weak self] decoded, liveVideos in
            guard let self = self else { return }
            self.applyRestoredImages(decoded: decoded, liveVideos: liveVideos)
            self.resumePendingUploads()
            self.updatePublishState()
        }
    }

    // MARK: - 取消与发布

    /// 边缘右滑开拖前的预检谓词（与 didTapCancel 的三道即时拒绝门控同口径，
    /// 供 BearyEdgeDismiss 在手势 .began 调用）：发布/保存进行中、引用面板
    /// 开着、已有弹层在上时都返回 false，此时手势不启动跟手。
    /// 草稿保存失败只能在松手走原流程时才知道，预检拦不住——松手时被拒，
    /// 视图滑回原位（见 didTapCancel 保存失败分支的 transform 复位）。
    func canBeginEdgeCancel() -> Bool {
        // B2：关闭已在途时不启动第二段边缘关闭（与 didTapCancel 的守卫同口径）。
        if isClosing { return false }
        if isPublishing { return false }
        // R14 P1-6：退出保存进行中不另起一条边缘退出——第一笔退出已在等
        // 写盘回包，新手势进来只会与它抢同一篇快照；返回 false 让手势
        // 把视图滑回原位，第一笔退出照常走完。
        if isDraftExitSaving { return false }
        if quotePanelOpen { return false }
        if presentedViewController != nil { return false }
        return true
    }

    /// R14 P2-13：边缘返回的保存等待反馈入口（SceneDelegate 的
    /// onEdgeSwipeCompleted 改走这里，不再直调 didTapCancel）。
    /// 松手过阈值后编辑器维持偏移等写盘回包，旧流程等待期无任何可读反馈；
    /// 等待期的冻结＋状态行“保存中…”＋转圈由 didTapCancel 自身在新建态
    /// 调 performCloseSave 之前立态（setDraftExitSaving），
    /// 成功时随关页消失，失败时由 performCloseSave 的终态分支
    /// 清态、按保存级别刷新状态行（停转、红字“草稿保存失败”）；多轮重存
    /// （#1002 式版本复核）的等待同样覆盖，因为状态只在最终回包时才被刷新。
    /// 注意：这里不预立退出保存态——预立会在 didTapCancel 里撞上 P1-6
    /// 守卫（isDraftExitSaving 时只 toast、直接返回 true），保存根本没跑、
    /// 清态分支又因 proceeding 为 true 不触发，编辑器卡死在偏移位置
    /// （只能强退）。
    /// 编辑态取消是同步的（清临时文件后立即 onCancelled），无等待、不立反馈。
    /// 被拒（发布在途／面板开着／已有弹层）时没进保存流程，清态、不留反馈。
    @objc func didTapCancelFromEdgeSwipe() -> Bool {
        let proceeding = didTapCancel()
        if !proceeding && isDraftExitSaving {
            // 被拒（发布在途／面板开着／已有弹层）：没进保存流程，不留反馈。
            setDraftExitSaving(false)
        }
        return proceeding
    }

    /// 供容器边缘手势调用：与取消钮同一流程（发布在途只 toast、引用面板
    /// 开着只退面板、其余存草稿/清临时文件后经 onCancelled 关页），不得另起
    /// 一条直接 dismiss 的关闭路径。
    /// 返回值：true 表示退出已在进行（即将关页，或草稿保存已提交、关页随后发生），
    /// false 表示本次取消被拒，边缘手势应在 false 时把跟手滑走的视图滑回原位。
    /// 审计 M2：三道即时拒绝门控另见 canBeginEdgeCancel（手势 .began 预检同口径）。
    /// B2：关闭进行中守卫（isClosing）与 canBeginEdgeCancel 同口径。
    @objc func didTapCancel() -> Bool {
        // B2：关闭进行中守卫（取消钮与边缘关闭共用同一入口）：快速连点
        // 只接一次关闭流程；在途关闭再次点按直接忽略，不重走保存、
        // 不重复调 onCancelled。成功关闭随编辑器消失，不复位；失败或
        // 留页时由 performCloseSave 复位，之后再点关闭可重走流程。
        if isClosing { return false }
        // P1-7：发布/保存进行中时取消键不走取消流程，给进行中提示（与 didTapPublish
        // 首行 isPublishing 守卫同口径；真取消在途请求属结构改动，本批不做）。
        // 发布后台化：isPublishing 在交接给发布中心瞬间即置，随后编辑器
        // 直接退出；在途 setVisibility 在发布中心内跑，编辑器已不在场，
        // 不存在“关编辑器后原日记已公开、本篇未发”的半截退出。
        // 编辑器现为底 sheet（试效果）：抓手下滑与左边缘右滑都经
        // didTapCancelFromEdgeSwipe 走本函数，容器侧 onCancelled 在新建态
        // 只从本函数触发，故不存在另一条在途关闭路径。
        if isPublishing {
            showToast(message: isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing)
            return false
        }
        // R14 P1-6：退出保存进行中再点取消不重走取消流程——第一笔退出已在
        // 等写盘回包，重入只会多写一轮、并可能把 onCancelled 调两次；只给
        // 进行中提示（状态行已显“保存中…”＋转圈）。返回 true 表示退出已在
        // 进行，边缘手势不复位、等第一笔走完。
        if isDraftExitSaving {
            showToast(message: "保存中…")
            return true
        }
        // qp-mode 下取消键是“返回”，只退面板，不走整编取消流程（网页同款）。
        if quotePanelOpen {
            setQuotePanelOpen(false)
            return false
        }
        // presented 守卫（选人器/裁剪/草稿箱同款）：已有弹层在上时不动作。
        if presentedViewController != nil { return false }
        // B2：到此已确定退出，立下进行中标记（编辑态同步关、新建态异步
        // 保存关，两分支都走本标记）。
        isClosing = true
        if isEditMode {
            // A2（Notion 2026-11-10）：取消时有未保存修改先确认；无修改按旧口径直接关。
            // 旧「决议第 4 项 B：取消直接关，不弹确认」已由 Li 2026-11-10 授权作废。
            // 脏判断用 isEditDirtyVsOriginal（现场值比原文，与检查点版同口径）。
            // 变基并集：清检查点走主线 forAccount 口径（#1215 第三轮审计第 5 项），
            // 切号后清原号文件、不误删新号文件。
            guard isEditDirtyVsOriginal() else {
                commitPendingRemoval()
                deleteEditLocalFiles()
                // 冲突后留住检查点（见 editConflictCheckpointKept）：看完另一版
                // 直接退出时不删刚存的当前版，下次打开经恢复提示找回。
                if let entryId = editingEntry?.id, !entryId.isEmpty, !editConflictCheckpointKept {
                    BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: editCheckpointAccountId())
                }
                onCancelled?()
                return true
            }
            // 有未保存修改：弹确认才丢弃；继续编辑／叉叉／遮罩／下滑关闭都留在编辑器。
            // B2：isClosing 已在上文立下，留页路径必须复位＋解冻，否则取消钮再也点不动。
            BearyConfirmSheet.show(from: self, title: "丢弃未保存的修改？", message: "现在退出，这次的修改就没了，原日记不受影响。", actions: [
                BearyConfirmSheet.Action(title: "丢弃修改", style: .destructive, handler: { [weak self] in
                    guard let self = self else { return }
                    self.commitPendingRemoval()
                    self.deleteEditLocalFiles()
                    self.editConflictCheckpointKept = false
                    if let entryId = self.editingEntry?.id, !entryId.isEmpty {
                        BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: self.editCheckpointAccountId())
                    }
                    self.onCancelled?()
                }),
                BearyConfirmSheet.Action(title: "继续编辑", style: .cancel, handler: { [weak self] in
                    guard let self = self else { return }
                    self.isClosing = false
                    self.updatePublishState()
                }),
            ], onDismissWithoutAction: { [weak self] in
                guard let self = self else { return }
                self.isClosing = false
                self.updatePublishState()
            })
            return false
        }
        // 决议第 4 项 B：取消不再弹三选、无丢弃路径，直接关 + 静默存草稿。
        // 草稿规则不动：saveDraftNow 原样走分级保存、纯心情不保存的现有逻辑。
        // C10：关闭时仍有 key 为空的图片（上传中／失败同算）——toast 挂 presenting 方，
        // 关编辑器后仍可见。审计四轮增量 08：本地文件完整的未上传图已随 localFile
        // 进草稿（pending／failed 态，重进续传／重试），故文案不说“没存进草稿”；
        // 新文案按未上传完的图数提示（见成功分支，P1-8：失败图计入，有失败图时
        // 指到点图重试上传）。
        // 该 toast 只在真正关闭时发（见成功分支）：保存失败留页时不发到
        // 看不见的 presenting 方，失败提示另由本页 toast 给。
        // 关闭即提交缓冲删除（草稿随即按删除后状态落盘，见 saveDraftNow）。
        commitPendingRemoval()
        // R14 P1-6：等待期间冻结输入＋状态行显“保存中…”；终态在
        // performCloseSave 的失败分支与版本复核通过后清，
        // 不在版本复核的重存中途清（重存期间用户已冻住）。
        // B2：关闭绑定当前内容版本并冻结输入（updatePublishState 施加冻结，
        // 见 refreshPublishingInputFreeze）：保存期间输入框不再可输入，
        // 发布钮同禁；版本核对与续存在 performCloseSave 里。
        setDraftExitSaving(true)
        updatePublishState()
        performCloseSave(closeVersion: editorEditVersion, retriesLeft: Self.closeSaveMaxRetries)
        return true
    }

    /// 审计 R13-02：取消退出保存草稿前复核编辑版本。
    /// 取消保存是异步落盘（快照主线程拍、写盘走 ioQueue），写盘期间编辑器
    /// 未冻结，用户继续输入会使首拍快照过期；旧代码成功回包即 onCancelled，
    /// 期间的新输入既没进快照、又随关页丢失。
    /// 修法以版本复核为主：每次保存前记下 editorEditVersion（正文/标题/
    /// 心情/天气/位置/@/引用/可见性/图片变化均已递增，见第 26 项；saveDraftNow
    /// 自身只改无 didSet 的草稿身份与状态字段，不递增、不误触发），成功回包
    /// 时再比对；版本变了说明保存期间有新输入，以最新内容再存一次再关；
    /// 失败仍留页，拒绝动效 + toast 不变（再点关闭即重试）。
    /// 再存只发生在异步完成回调里，不占调用栈；用户停笔后即收敛关页。
    /// 发布冻结逻辑不动：本方法不碰 refreshPublishingInputFreeze。
    /// B2：关闭保存重试上限——保存期间内容连续变化时最多再保存 3 次；
    /// 超过即留页（不再无声关掉丢新输入），由用户确认后再关。
    private static let closeSaveMaxRetries = 3

    /// B2：关闭流程的版本绑定保存。saveDraftNow 的快照在调用时拍下，
    /// 完成时 editorEditVersion 变了说明保存期间有新内容到达（键盘输入
    /// 已由冻结拦住，但上传完成回写 key、引用校验回填、天气自动填等
    /// 异步回包仍会递增版本），接着保存最新版，直到版本稳定才走
    /// onCancelled；失败沿旧口径留页重试；重试耗尽同样留页。
    /// 留页分支一律复位 isClosing 并调 updatePublishState() 解冻输入，
    /// 否则再点关闭会被守卫挡住；成功关闭随编辑器消失，不复位。
    private func performCloseSave(closeVersion: Int, retriesLeft: Int) {
        saveDraftNow { [weak self] result in
            guard let self = self else { return }
            guard result.succeeded else {
                self.setDraftExitSaving(false)
                // P0：保存失败不再无条件走 onCancelled——编辑器与输入原样保留，
                // 状态行已由 saveDraftNow 置红（level 0），这里补拒绝动效 + toast
                // 明示重试（再点一次关闭即重走保存）；文案按原子写语义区分，
                // 旧版在时只说“本次修改没存上”，不夸大成整篇已丢。
                // 拒绝动效口径与详情页/卡片一致：摇头 + warning 震动 + refuse 音，
                // 减动效只跳过视觉抖动，震动与音照常。
                // B2：留页即复位关闭标记并解冻输入（见函数头）。
                self.isClosing = false
                self.updatePublishState()
                BearyIconMotion.playDenyShake(on: self.cancelButton, key: "bearyDenyShake")
                // 审计 M2：保存失败留页——边缘跟手若已把视图滑出，滑回原位
                //（与 BearyEdgeDismiss 的复位同口径：拖拽收尾统一弹簧 0.26s／
                // damping 0.7；保存回调里无松手速度可传，初速度取 0；减动效瞬时归位）。
                if self.view.transform != .identity {
                    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0, options: [], animations: {
                        self.view.transform = .identity
                    })
                }
                self.showToast(message: result.hadPreviousSavedVersion
                    ? "草稿保存失败，本次修改没存上，旧版还在，再点一次关闭重试"
                    : "草稿保存失败，这篇草稿还没存上，再点一次关闭重试")
                return
            }
            if self.editorEditVersion != closeVersion {
                if retriesLeft > 0 {
                    self.performCloseSave(closeVersion: self.editorEditVersion, retriesLeft: retriesLeft - 1)
                    return
                }
                // 上限耗尽：留在编辑器，解冻输入，让用户确认后再关。
                // A1：与保存失败分支同口径——清退出保存态（解冻输入＋发布钮，
                // 否则再点关闭撞 isDraftExitSaving 守卫只 toast“保存中…”）、
                // 边缘滑入时把视图滑回原位。
                self.setDraftExitSaving(false)
                self.isClosing = false
                self.updatePublishState()
                if self.view.transform != .identity {
                    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0, options: [], animations: {
                        self.view.transform = .identity
                    })
                }
                self.showToast(message: "关闭时内容还在变化，已留在编辑器，再点一次关闭重试")
                return
            }
            // P1-8：按未上传完的图片数提示。编辑模式沿旧口径：key 为空的图
            // 都还没上传完（本地文件完整的图已随 localFile 进草稿，
            // pending／failed 态，重进续传／重试，见 saveDraftNow 组装处）；
            // 失败图与上传中图同计；有失败图时指到页内现有重试入口
            // （点失败的图重传，见 didTapImageItem），纯上传中时只说还没传完
            // （上传中点图不可重试）。
            // 新模型：本地图是正常态、已随草稿落盘，不提示“还没上传完”；
            // 只有仍在读图/编码、无本地文件的占位项才提示不会存进草稿。
            if isEditMode {
                let unsavedImageCount = self.unsavedImageCount()
                if unsavedImageCount > 0 {
                    if self.hasFailedImage() {
                        self.showToastAfterClose(message: "有 \(unsavedImageCount) 张图片上传失败，点图片可重试上传")
                    } else if self.imageItems.contains(where: { $0.uploading && $0.localFile == nil })
                        && !self.imageItems.contains(where: { $0.uploading && $0.localFile != nil }) {
                        // B1：只有连本地文件都没有的占位项（仍在读图/编码）才存不进
                        // 草稿，文案不说“已存进草稿”，仍走旧文案。
                        self.showToastAfterClose(message: "图片还没上传完，不会存进草稿")
                    } else {
                        self.showToastAfterClose(message: "有 \(unsavedImageCount) 张图片还没上传完，已存进草稿")
                    }
                }
            } else if self.imageItems.contains(where: { $0.key == nil && $0.localFile == nil }) {
                self.showToastAfterClose(message: "图片还没加载好，不会存进草稿")
            }
            // R14 P1-6：版本复核通过后、关页前清退出保存态（解冻＋状态行
            // 按保存级别刷新）；重存走递归 performCloseSave 提前
            // return，不会在此清冻结。
            self.setDraftExitSaving(false)
            self.onCancelled?()
        }
    }

    @objc private func didTapPublish() {
        if isPublishing {
            return
        }
        // R14 P1-6：退出保存进行中不发发布——发布钮已由 updatePublishState
        // 禁用，此处再拦一道（防启用态竞态），免得发布流与退出保存抢同一篇。
        if isDraftExitSaving {
            showToast(message: "保存中…")
            return
        }
        // 补拉在途/失败：保存钮已由 updatePublishState 禁用，此处再拦一道
        // （防按钮态竞态），不发 PUT——此时回填未完成，发 PUT 会误清原引用与原图。
        if isEditMode && (editQuoteFetchFailed || editQuoteFetchInFlight) {
            showToast(message: editQuoteFetchFailed ? "引用的日记还没加载成功，点引用区“重试”后再保存" : "引用的日记正在加载，稍后再保存")
            return
        }
        if !SessionManager.shared.isLoggedIn {
            // G26：登录态未知（网络失败）时不弹登录页，改给网络不稳定提示。
            if SessionManager.shared.authUnknown {
                showToast(message: NSLocalizedString("common.network_unstable", comment: ""))
                return
            }
            onRequireLogin?()
            return
        }
        let trimmed = trimmedContent()
        if trimmed.isEmpty {
            // 空正文安全网：按钮现为真禁用（见 updatePublishState），正常流程到不了
            // 这里；仅防启用态竞态下仍能点到，拦住不发请求。
            showToast(message: "先写点什么")
            updatePublishState()
            return
        }
        // D-G5：网页发布先 trim 再量长（editorText.value.trim() 后 c.length>2000）；
        // 此处原用未 trim 长度，首尾空白会误判超长。改用已 trim 的 trimmed 计长。
        // 扫查组：c.length 是 UTF-16 码元数，Swift .count 是字素簇数，
        // 此处改 utf16.count，与服务端 400 口径一致（见 committedTextCount 注释）。
        if BearyComposerViewController.bodyLimit.isOverLimit(trimmed) {
            showToast(message: String(format: NSLocalizedString("composer.over_limit_toast", comment: ""), BearyComposerViewController.bodyLimit.value, trimmed.utf16.count))
            return
        }
        // 决议第 5 项 A：有上传失败的图片时拦截不发（网页 beary.html 编辑器发布口径，
        // 文案逐字取自网页拦截 toast），出 toast 并停留在编辑器，不发请求。
        if hasFailedImage() {
            showToast(message: "有图片上传失败，点失败的图重试或移除后再发布")
            return
        }
        // 视频日记发布门（仿失败图口径）：视频上传中／失败时拦截不发
        //（视频不走发布中心后台上传，须等传完再发；失败点视频行重试或移除后再发布）。
        if hasVideoUploading() {
            showToast(message: NSLocalizedString("composer.video.uploading_block_publish", comment: ""))
            return
        }
        if hasFailedVideo() {
            showToast(message: NSLocalizedString("composer.video.failed_block_publish", comment: ""))
            return
        }
        // B1：实况视频已丢的图拦截不发（与失败图同口径）：视频不在了还发，
        // 等于把用户明确选中的实况静默降级为静态图；须重新选择后再发布。
        if hasLiveVideoMissingImage() {
            showToast(message: NSLocalizedString("composer.livephoto.lost_reselect", comment: ""))
            return
        }
        // 上传画质：选图准备未完成时方式未定，先提示准备中，不直接发布。
        if !pendingChoiceAwaiting.isEmpty {
            showToast(message: NSLocalizedString("composer.photo_preparing", comment: ""))
            return
        }
        // 上传画质 Plus 过期兜底：设置仍是原图但已非 Plus 时，发布静默按
        // 压缩走，不改设置值（发布中心按快照里的 uploadMode 起传）。
        if !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            for item in imageItems where item.uploadMode == .original {
                item.uploadMode = .compressed
            }
        }
        // 决议第 3 项 B：去掉发布/保存确认弹框，点发布/保存直接发（网页口径：
        // 网页 editorPublish 直接走校验与请求，无确认弹框）。
        if isEditMode {
            performUpdate(trimmed: trimmed)
            return
        }
        // quote-freeze：新建发布先拍完整快照（校验失败即返回，不进门禁）。
        // 快照后落盘一次草稿（clientReq 落盘，现移到
        // 请求链起点）；P1-5：等落盘成功回调再走请求链，使门禁路径的
        // setVisibility 之前幂等键已持久化（不只是入队）。
        guard let snapshot = makePublishSnapshot(trimmed: trimmed) else { return }
        // 发布发起账号校验（本支新增，须在落盘与代次递增之前）：已有发起
        // 绑定且当前账号已变时，中止发布、不落盘、不递增代次——旧弹框的
        // “只重试新篇”回调仍认旧代次，不会被本次递增作废；同账号重登
        // id 不变，直接通过。首次发布在此定下绑定，之后重试不改写。
        if isPublishOriginMismatch() {
            showPublishAccountMismatchAlert()
            return
        }
        if publishOriginAccountId == nil {
            publishOriginAccountId = snapshot.originAccountId
        }
        publishGeneration += 1
        let generation = publishGeneration
        let snapshotVersion = editorEditVersion
        // #43：拍完快照立即冻结输入——写盘窗口内正文/标题/图片增删/
        // 可见性全不可改（performUpdate 同款：进函数即立 isPublishing）。
        // 冻结经 updatePublishState 施加；落盘失败回包时复位解冻
        //（见 persistPublishSnapshot 失败分支），交接失败分支同款复位。
        // 待触发的防抖保存一并失效：本次落盘即存最新内容，不再另起一笔。
        isPublishing = true
        updatePublishState()
        draftTimer?.invalidate()
        draftTimer = nil
        // P1-5：等本次快照的 clientReq 确认落盘，再发首个会改变服务端状态
        // 的请求（发布中心的 setVisibility / publishEntry）。
        // 落盘失败就停在编辑器、保留输入并提示重试，不发请求。
        let proceedAfterPersist: (PublishSnapshot) -> Void = { [weak self] snapshot in
            guard let self = self else { return }
            // 引用规则简化（2026-10-31）：新建将公开且含私密引用时先拦截，不直接发。
            // 自己来源三选一、他人来源两项（见 BearyQuoteGate.gateEditorPublish）；
            // 一并公开由发布中心先发原日记 visibility=1，成功才发本篇；
            // 失败停在发布中心、草稿保留，pill 给失败文案。
            // 保持私密发布即把本篇改回私密再发（引用保留）；删除引用即清引用再公开。
            // 门禁弹框本身是模态 alert，框在时编辑器动不了；三条出路提交的都是
            // 本快照（删除/保持私密只改快照副本对应字段，现场值改动不进载荷）。
            // 部分成功后重试：首选发布中心一键重试（pill 状态表／草稿箱重试钮，
            // 跳过 setVisibility 只发新篇）；从草稿箱重开再点发布也行——编辑器
            // 读草稿持久标记后跳过门禁、只发新篇，不再重发 setVisibility。
            // #43：门禁弹框是模态 sheet，框在时编辑器动不了；先解冻，
            // 否则点「取消」回编辑器时会一直冻着（门禁无取消回调）。
            // 任一出路都走 handOver，交接时重新冻结。
            if self.selectedVisibilityPublished, let pendingQuote = self.selectedQuote, pendingQuote.isDeleted == false, pendingQuote.isPublic != true, !self.isSourceAlreadyPublished(pendingQuote) {
                self.isPublishing = false
                self.updatePublishState()
                let mine = BearyQuoteGate.sourceIsMine(isMine: pendingQuote.isMine, authorId: pendingQuote.authorId)
                BearyQuoteGate.gateEditorPublish(from: self, sourceIsMine: mine, sourceIsFriendsOnly: BearyVisibility.isFriendsOnlyValue(pendingQuote.visibility), onPublishTogether: { [weak self] in
                    guard let self = self else { return }
                    self.handOverToPublishCenter(snapshot: snapshot, generation: generation, publishTogether: true)
                }, onDeleteQuote: { [weak self] in
                    guard let self = self else { return }
                    self.selectedQuote = nil
                    self.refreshQuoteSection()
                    var gated = snapshot
                    gated.quoteId = nil
                    // 第 25 轮 12 项：门禁最终选择先写回草稿再交接——否则发布
                    // 失败重开时恢复的仍是门禁前的引用。落盘失败则留页解冻、
                    // 提示重试，不交接。
                    self.saveDraftNow { [weak self] result in
                        guard let self = self else { return }
                        guard result.succeeded else {
                            self.unfreezePublish(for: generation)
                            self.showAlert(message: "草稿保存失败，本篇未发布，请重试")
                            return
                        }
                        self.handOverToPublishCenter(snapshot: gated, generation: generation, publishTogether: false)
                    }
                }, onKeepPrivate: { [weak self] in
                    guard let self = self else { return }
                    self.selectedVisibilityPublished = false
                    self.selectedVisibilityFriends = false
                    self.isEphemeral = false
                    self.refreshVisibilityButton()
                    var gated = snapshot
                    gated.published = 0
                    gated.visibility = "private"
                    gated.ephemeral = nil
                    // 第 25 轮 12 项：同上，门禁改档先写回草稿再交接。
                    self.saveDraftNow { [weak self] result in
                        guard let self = self else { return }
                        guard result.succeeded else {
                            self.unfreezePublish(for: generation)
                            self.showAlert(message: "草稿保存失败，本篇未发布，请重试")
                            return
                        }
                        self.handOverToPublishCenter(snapshot: gated, generation: generation, publishTogether: false)
                    }
                }, onCancel: { [weak self] in
                    // 第 25 轮 11 项：门禁取消／无选择关闭时解冻，留页继续写。
                    self?.unfreezePublish(for: generation)
                })
                // 门禁没弹出来（present 守卫拦下）时无任何回调会来：不等，立即解冻留页。
                if !(self.presentedViewController is BearyConfirmSheetViewController) {
                    self.unfreezePublish(for: generation)
                }
                return
            }
            self.handOverToPublishCenter(snapshot: snapshot, generation: generation, publishTogether: false)
        }
        persistPublishSnapshot(snapshot: snapshot, generation: generation, snapshotVersion: snapshotVersion, attempt: 0, proceedAfterPersist: proceedAfterPersist)
    }

    /// #43：发布写盘＋版本复核（saveDraftVersionedForExit 同款模式）：
    /// 调用前须已立 isPublishing 冻结输入（见 didTapPublish）。
    /// 成功回包时比对 editorEditVersion：写盘期间有程序性变化
    /// （图片上传完成写 key、失败置态等仍会递增版本）时重拍快照、
    /// 重存一轮再交接，最多 3 轮；失败时复位解冻、留页提示重试。
    private func persistPublishSnapshot(snapshot: PublishSnapshot, generation: Int, snapshotVersion: Int, attempt: Int, proceedAfterPersist: @escaping (PublishSnapshot) -> Void) {
        saveDraftNow { [weak self] result in
            guard let self = self else { return }
            guard result.succeeded else {
                self.unfreezePublish(for: generation)
                BearyHaptics.rejectionWarning()
                self.isPublishing = false
                self.updatePublishState()
                self.showAlert(message: "草稿保存失败，本篇未发布，请重试")
                return
            }
            if self.editorEditVersion != snapshotVersion, attempt < 3,
               let fresh = self.makePublishSnapshot(trimmed: self.trimmedContent()) {
                self.persistPublishSnapshot(snapshot: fresh, generation: generation, snapshotVersion: self.editorEditVersion, attempt: attempt + 1, proceedAfterPersist: proceedAfterPersist)
                return
            }
            proceedAfterPersist(snapshot)
        }
    }

    /// 原日记是否已公开（部分成功后重试）：持久标记的引用 id 与当前引用一致才认；
    /// 换引用／删引用即失效，门禁重走；无引用（entryId 为空）时不认。
    private func isSourceAlreadyPublished(_ quote: SelectedQuote) -> Bool {
        guard let quoteId = sourceAlreadyPublishedQuoteId else { return false }
        return quoteId == quote.entryId
    }

    /// 第 25 轮 11 项：发布冻结的留页解冻（落盘失败／门禁取消／门禁未弹出）。
    /// 只解本轮代次——新一轮发布已开始时旧回调不碰新冻结。
    private func unfreezePublish(for generation: Int) {
        guard generation == publishGeneration else { return }
        isPublishing = false
        updatePublishState()
    }

    /// 发布后台化交接（新建发布专用）：快照与图片清单交给发布中心，
    /// 编辑器立即退出，发布在后台继续跑。调用前须已落盘成功
    /// （saveDraftNow 回调里调）。代次过期（新一轮发布已开始）
    /// 的调用直接丢弃。
    /// 交接失败（同一草稿已有在途任务）时留页、解冻并 toast「发布中…」，
    /// 不退出编辑器。
    private func handOverToPublishCenter(snapshot: PublishSnapshot, generation: Int, publishTogether: Bool) {
        guard generation == publishGeneration else { return }
        // 交接即冻结发布钮（防交接窗口内二次点按），编辑器随即退出，
        // 不再复位 isPublishing（编辑器析构即清态）。
        isPublishing = true
        updatePublishState()
        // P1-4：先使待执行的自动保存失效，再交接——否则退出动画期间
        // 计时器触发会把已交接的内容当全新草稿落盘。
        draftTimer?.invalidate()
        draftTimer = nil
        publishedCurrentDraft = true
        // P0-2：只提交快照记录的那一篇的待撤销删图；切篇后 pending
        // 撤销属于新篇，不在此提交。
        if currentDraftId == snapshot.draftId {
            commitPendingRemoval()
        }
        // #43：图片清单用点按时刻拍进快照的那份，不再从当前 imageItems
        // 现场组装——写盘窗口内新增/删除的图片不得混进本次发布。
        var images = snapshot.images
        // 审计 #45：新建发布也要把正文/标题实际引用的内联 GIF / 自定义心情图 key 带上——
        // 它们只存 [gif:<rand>] 记号、完整 key 随日记 images 走；只收图片条会漏 key，
        // 服务端收不到、渲染时 [gif:...] 留原文。已上传态（无本地文件），中心直接记结果；
        // 条内已有同 key 的不重复。
        var seenKeys = Set(images.compactMap { $0.serverKey })
        for key in referencedGifKeys() where !seenKeys.contains(key) {
            seenKeys.insert(key)
            images.append(BearyPublishImage(localFile: nil, serverKey: key, liveVideoKey: nil, liveVideoFile: nil, liveVideoData: nil))
        }
        // 2026-11-14：交接前取消编辑器侧在途上传——中心是唯一上传方。
        // 不取消时，编辑器在途的上传与中心对同一张图的上传会各落一个 key，
        // 多一个孤儿图（且浪费一份上行流量）；取消只 bump 代次（迟到回包由
        // 代次守卫丢弃），本地文件与已落盘的 prepared JPEG 不动，中心照常
        // 读盘上传；已传完的项 key 已定，中心直接跳过、不受影响。
        for item in imageItems where item.uploading {
            cancelUpload(for: item)
        }
        // onPublished/onRequireLogin 只取闭包值、不持有编辑器本身：
        // 编辑器退出后析构，发布中心仍能经闭包值调容器接线。
        let job = BearyPublishJob(
            snapshot: snapshot,
            images: images,
            publishTogether: publishTogether,
            publishToken: publishToken,
            // 原日记已公开时只发新篇：标记须与本次快照的引用一致才带
            // （两边同为 nil 即无引用时不认，见 isSourceAlreadyPublished）。
            sourceAlreadyPublished: sourceAlreadyPublishedQuoteId != nil && sourceAlreadyPublishedQuoteId == snapshot.quoteId,
            hostView: presentingViewController?.view,
            onPublished: onPublished,
            onRequireLogin: onRequireLogin,
            onOpenDraft: onOpenDraft)
        guard BearyPublishCenter.shared.start(job: job) else {
            // 同一草稿已有在途任务：留页、解冻，提示发布中。
            isPublishing = false
            updatePublishState()
            publishedCurrentDraft = false
            showToast(message: BearyRepeatedCopy.publishing)
            return
        }
        // 编辑器退出：presenting 方（Chrome）关页，连同其上可能残留的
        // 门禁弹层一并收掉；发布中心已持有快照与闭包，退出不丢流程。
        if let presenter = presentingViewController {
            presenter.dismiss(animated: BearyMotion.animated(true))
        } else {
            dismiss(animated: BearyMotion.animated(true))
        }
    }

    private func hasFailedImage() -> Bool {
        for item in imageItems {
            if item.failed {
                return true
            }
        }
        return false
    }

    /// B1：条里是否有实况视频已丢的图（草稿里有 liveVideoFile 但磁盘文件
    /// 不在）：发布须拦截，不静默降级为静态（见 didTapPublish）。
    private func hasLiveVideoMissingImage() -> Bool {
        for item in imageItems {
            if item.liveVideoMissing {
                return true
            }
        }
        return false
    }

    /// B1：实况视频已丢的提示——恢复流程的“已恢复上次的草稿”toast 在
    /// 0.35s 后才发，直接当场发会被它盖掉，故延后 0.5s 再发；草稿箱
    /// 打开路径无此竞争，同款延后无害。
    private func showLiveVideoMissingToast() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self, self.view.window != nil else { return }
            self.showToast(message: NSLocalizedString("composer.livephoto.reselect", comment: ""))
        }
    }

    // MARK: - 编辑保存（PUT；编辑永久可改，App 只展示与转文案）

    private func performUpdate(trimmed: String, force: Bool = false) {
        guard let entryId = editingEntry?.id, !entryId.isEmpty else {
            showAlert(message: "找不到要编辑的日记")
            return
        }
        // 第三轮审计第 5 项：编辑 PUT 发前校验原账号——打开后切到另一账号时
        // 不发请求，内容保留在原账号，提示切回原账号（冻结态的提示同款文案）。
        guard !isEditOriginMismatch() else {
            editOriginMismatchAlertRetries = 0
            presentEditOriginMismatchAlert()
            return
        }
        // PUT 按原账号发出；回包清理检查点时认它，不认回包时刻的当前账号。
        let requestOriginAccountId = editCheckpointAccountId()
        isPublishing = true
        updatePublishState()
        // 109：编辑 PUT 带输入框标题（清空发显式空串，服务端归一化为 NULL 即清标题；
        // 有值发值；本支不再用“nil 省略保留原值”绕过清空——清空就是清标题）。
        // iCity：编辑 @ 三态——已改选发新 id；已清除发 clearMentioned；未动则两者皆空、服务端保留原值。
        let updateMentionedId: Int? = selectedRecipient?.id
        let updateClearMentioned: Bool = (selectedRecipient == nil && editMentionCleared)
        // 批 E：编辑位置——与原快照比对，未动省略、改选两键算清（有值发值、无值发 null）、清除两键皆 null。
        let locationChanged = selectedLocation != originalLocation
        // 标签完整版（2026-11-18）：编辑标签——与原篇比对，未动省略（服务端保留原值）、
        // 动了发整组（空数组 = 清掉全部标签）。
        let tagsChanged = selectedTags != originalTags
        // 编辑实况映射：新映射非空即发；新映射为空但原篇有实况时发显式
        // 空映射清掉原实况；原篇本就无实况且新映射为空时省略（纯静态编辑
        // body 不变）。uploadedLiveVideos() 算两次是同一内存快照，无副作用。
        let editLiveVideos: [String: String]? = uploadedLiveVideos().isEmpty
            ? ((editingEntry?.liveVideos?.isEmpty == false) ? [:] : nil)
            : uploadedLiveVideos()
        // 编辑视频三态：新视频已上传完即发对象（设置/替换）；行已移除且
        // 原篇有视频时发显式 null 清掉；原篇本就无视频且行无视频时省略
        //（纯静态编辑 body 不变，与 liveVideos 同款口径）。
        let editVideo: EntryVideo? = uploadedVideo()
        let editClearVideo: Bool = editVideo == nil && editingEntry?.videoKey != nil && videoItem == nil
                BearyAPI.shared.updateEntry(id: entryId, content: trimmed, images: uploadedImageKeys(), weather: selectedWeather, quoteId: lockedQuote?.entryId, title: headlineText, mentionedUserId: updateMentionedId, clearMentioned: updateClearMentioned, locationName: locationChanged ? selectedLocation?.name : nil, locationDistrict: locationChanged ? selectedLocation?.district : nil, clearLocationName: locationChanged && selectedLocation?.name == nil, clearLocationDistrict: locationChanged && selectedLocation?.district == nil, locationLatitude: locationChanged ? selectedLocation?.latitude : nil, locationLongitude: locationChanged ? selectedLocation?.longitude : nil, clearLocationCoords: locationChanged && selectedLocation?.latitude == nil, locationCountry: locationChanged ? selectedLocation?.country : nil, locationRegion: locationChanged ? selectedLocation?.region : nil, locationCity: locationChanged ? selectedLocation?.city : nil, locationStreet: locationChanged ? selectedLocation?.street : nil, clearLocationDetail: locationChanged, temperature: selectedTemperature, liveVideos: editLiveVideos, tags: tagsChanged ? selectedTags : nil, baselineUpdatedAt: editBaselineUpdatedAt, force: force, video: editVideo, clearVideo: editClearVideo) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isPublishing = false
                self.updatePublishState()
                switch result {
                case .success:
                    self.deleteEditLocalFiles()
                    self.commitPendingRemoval()
                    // 审计四轮增量 09：提交成功，检查点已无意义，清掉。第三轮审计
                    // 第 5 项：按发出 PUT 时的原账号清，不按回包时刻的当前账号。
                    self.editConflictCheckpointKept = false
                    BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: requestOriginAccountId)
                    // 在途切号：PUT 已按原账号落盘，不把结果回传给容器（当前账号
                    // 已不是原账号），冻结编辑器并提示切回原账号查看。
                    if self.isEditOriginMismatch() {
                        self.refreshEditOriginFreeze()
                        return
                    }
                    // D2：把编辑器终态写回原 Entry 副本传给容器（引用已清时 quoteId/quote
                    /// 均为 nil，容器据此清行内引用卡；已删引用不按正常 quote 回传）。
                    if var updated = self.editingEntry {
                        updated.content = trimmed
                        // 冲突清单第 4 条：编辑成功即本地记一笔编辑时刻（服务端 PUT 同步写
                        // updated_at；列表行不靠重拉即显「编辑于 X」，重拉后以服务端值为准）。
                        updated.updatedAt = Date.nowMs
                        // 编辑冲突基线随成功同步刷新：同一会话内再保存时按新版比对。
                        self.editBaselineUpdatedAt = updated.updatedAt
                        // 109：本地副本跟随输入框标题（空 = nil，与服务端归一化一致）。
                        updated.title = self.headlineText.isEmpty ? nil : self.headlineText
                        updated.images = self.uploadedImageKeys()
                        updated.liveVideos = self.uploadedLiveVideos().isEmpty ? nil : self.uploadedLiveVideos()
                        updated.weather = self.selectedWeather
                        // 标签完整版（2026-11-18）：编辑成功后本地副本跟随标签终态。
                        updated.tags = self.selectedTags
                        updated.temperatureC = self.selectedTemperature
                        // 批 E：编辑成功后本地副本跟随位置终态，列表行不靠重拉才变。
                        updated.locationName = self.selectedLocation?.name
                        updated.locationDistrict = self.selectedLocation?.district
                        updated.locationLatitude = self.selectedLocation?.latitude
                        updated.locationLongitude = self.selectedLocation?.longitude
                        updated.quoteId = self.lockedQuote?.entryId
                        // iCity：编辑回传的 @ 终态同步进本地副本（改选→新 id/名，清除→nil，未动→保留原值）。
                        if let picked = self.selectedRecipient {
                            updated.mentionedUserId = picked.id
                            if let display = picked.displayName {
                                updated.mentionedName = display
                            } else if let handle = picked.handle {
                                updated.mentionedName = handle
                            }
                        } else if self.editMentionCleared {
                            updated.mentionedUserId = nil
                            updated.mentionedName = nil
                        }
                        if let locked = self.lockedQuote, locked.isDeleted == false {
                            updated.quote = Quote(
                                id: locked.entryId,
                                content: locked.content,
                                images: locked.images,
                                imgDims: locked.imgDims,
                                createdAt: locked.createdAt,
                                isPublic: locked.isPublic,
                                gone: nil,
                                locked: nil,
                                authorName: locked.authorName,
                                authorAvatar: locked.authorAvatar,
                                authorPlus: nil,
                                authorId: locked.authorId,
                                isMine: locked.isMine,
                                authorHandle: locked.authorHandle
                            )
                        } else {
                            updated.quote = nil
                        }
                        self.onUpdated?(updated)
                    }
                case .failure(let error):
                    // 编辑冲突先分流（见 presentEditConflictSheet）：409 edit_conflict
                    // 弹底 sheet 让用户选，不走通用「保存失败」。
                    if Self.isEditConflict(error) {
                        self.presentEditConflictSheet()
                        return
                    }
                    if case .unauthorized = error {
                        self.onRequireLogin?()
                    } else if case .network = error {
                        self.showAlert(message: "网络不可用，修改未保存，请联网后重试")
                    } else {
                        self.showAlert(message: self.message(forUpdateError: error))
                    }
                }
            }
        }
    }

    private func message(forUpdateError error: APIError) -> String {
        if case .server(let code, _) = error {
            if let shared = BearyServerErrorMessages.sharedMessage(forServerCode: code) {
                return shared
            }
            switch code {
            case "invalid image ownership":
                return "图片归属异常，请重新添加"
            case "edit_expired":
                // 编辑时限（2026-11-18 Li 定版）：编辑器打开时在 1 小时内、保存时已过 1 小时，
                // 服务端 PUT 同样校验并回本码，按此码弹 Plus 提示，不走通用「保存失败」。
                return "发布超过 1 小时，仅 Plus 会员可继续编辑"
            default:
                return "保存失败，请重试"
            }
        }
        return "保存失败，请重试"
    }

    // MARK: - 编辑冲突（另一台设备先改过）

    /// 服务端 409 edit_conflict：保存时基线 updated_at 已与服务端不一致，
    /// 说明另一台设备先改过本篇。服务端未上线前不回本码，平时走不到；
    /// 其他 409（如 update failed／image unavailable）不进这里。
    private static func isEditConflict(_ error: APIError) -> Bool {
        switch error {
        case .server(let code, _):
            return code == "edit_conflict"
        case .http(let status, let snippet):
            return status == 409 && (snippet?.contains("edit_conflict") == true)
        default:
            return false
        }
    }

    /// 409 冲突底 sheet：标题即提示，两个钮——覆盖（带 force 重发本台版本；
    /// 服务端写新版前会把另一版文字存为快照）／看另一版（当前版先存检查点，
    /// 再拉新版重填；当前版下次打开经恢复提示找回）。
    private func presentEditConflictSheet() {
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("composer.edit_conflict.title", comment: ""), message: nil, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.edit_conflict.overwrite", comment: ""), style: .default, handler: { [weak self] in
                guard let self = self else { return }
                self.performUpdate(trimmed: self.trimmedContent(), force: true)
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.edit_conflict.view_other", comment: ""), style: .default, handler: { [weak self] in
                guard let self = self else { return }
                self.viewOtherVersionAfterConflict()
            }),
        ])
    }

    /// “先看看另一版”：有改动时先把当前版存进编辑检查点（防抖同款），
    /// 再拉服务端新版重填；无改动时没有可存的版，直接拉。
    private func viewOtherVersionAfterConflict() {
        guard let entryId = editingEntry?.id, !entryId.isEmpty else { return }
        guard isEditDirtyVsOriginal() else {
            fetchOtherVersion(entryId: entryId)
            return
        }
        saveEditCheckpointNow { [weak self] ok in
            guard let self = self else { return }
            if ok { self.editConflictCheckpointKept = true }
            self.fetchOtherVersion(entryId: entryId)
        }
    }

    private func fetchOtherVersion(entryId: String) {
        BearyAPI.shared.fetchEntry(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let fetched):
                    self.editingEntry = fetched
                    self.editBaselineUpdatedAt = fetched.updatedAt
                    self.refillWithOtherVersion()
                case .failure:
                    self.showToast(message: NSLocalizedString("composer.edit_conflict.load_failed", comment: ""))
                }
            }
        }
    }

    /// 以另一版重填编辑器：先清图片条（只拆视图、不删本地文件——当前版的图
    /// 随检查点留盘，恢复时还要用），再把 @／引用／首填旗标复位到新版，
    /// 最后走正常回填（回填会重拍原快照、重算脏检查）。
    /// 恢复提示只弹一次：本实例打开时已查过检查点，此处直接置旗标，
    /// 免得回填末尾的检查点钩子就地弹出恢复框、盖住刚换上的另一版。
    private func refillWithOtherVersion() {
        for item in imageItems {
            cancelUpload(for: item)
            imageStackView.removeArrangedSubview(item.container)
            item.container.removeFromSuperview()
        }
        imageItems = []
        selectedRecipient = nil
        editMentionCleared = false
        lockedQuote = nil
        inlineGifKeys = []
        editQuoteFetchAttempted = false
        editQuoteFetchFailed = false
        editQuoteFetchInFlight = false
        editCheckpointPromptShown = true
        setupEditContent()
    }

    // MARK: - 键盘

    /// 2026-10-29 第 28 项：焦点切换时（键盘已在上、无键盘通知）立即做最小滚动修正；
    /// 键盘刚弹出时的修正走 applyKeyboard 动画完成回调（inset 落定后再算，不与
    /// 系统自动 caret 滚动打架；已在位时修正为 no-op）。
    func textViewDidBeginEditing(_ textView: UITextView) {
        if textView === headlineField {
            headlineDidBeginEditing()
            return
        }
        lastFocusedComposerInput = .body
        if currentKeyboardHeight > 0 {
            // 键盘动画在途时不另起一路滚动：系统 caret 滚动＋键盘 inset
            // 动画＋本回调三路抢偏移正是闪回的来源之一；只记 pending，
            // 由 applyKeyboard 完成回调统一做一次带键盘曲线的修正。
            if keyboardAnimationInFlight {
                pendingFocusScrollAfterKeyboard = true
                return
            }
            _ = scrollFocusedFieldIntoView(animated: BearyMotion.animated(true))
        }
    }

    // 标题行已去掉：ensureTitleRowVisibleOnEntry（进页拉回）已整段删除，
    // 不再为不存在的标题行做进页滚动；焦点滚动只剩正文 caret 口径（见下）。
    // 2026-11-01：标题行已退出滚动口径（点标题只聚焦、不滚动），
    // 焦点滚动只剩正文口径（见 scrollFocusedFieldIntoView）。

    /// 可见性滚动留白：目标离可视区顶的距离（2026-10-30 滚动留白口径，
    /// 贴边改留白；已完整可见时仍不动）。
    private static let focusVisibleTopMargin: CGFloat = 16

    /// 2026-10-29 第 28 项：只滚到刚好让焦点框完整可见的最小滚动——焦点框在可视区
    /// 上方时上滚到其顶离可视区顶留 16pt（绝不顶出顶部），在可视区下方时下滚到其底恰贴
    /// 键盘顶；已完整可见时不动。109 改口径（见函数内注释）：焦点框改取正文帧
    /// 本身（不再取 caretRect），可视底不再减键盘 inset；目标偏移 clamp 到
    /// 内容合法范围。
    /// duration/curveRaw 非空时按给定键盘曲线做动效（applyKeyboard 完成
    /// 回调专用）；否则走默认 UIView 动画。animated:false 的瞬时修正是
    /// 闪回的另一来源——键盘动画刚把内容顶上去，完成回调又无动效地
    /// 把偏移改回去，看起来就是“上滑后闪回来”，故此处不再有无动效修正。
    /// 返回值：是否实际动了外层偏移（标题聚焦的默认滚动抵消逻辑凭它判定 no-op）。
    private func scrollFocusedFieldIntoView(animated: Bool, duration: TimeInterval? = nil, curveRaw: UInt? = nil) -> Bool {
        // 109：输入时去掉外层自动上滑。根因两处重复计算（2026-10-31 真机报
        // “输入上滑就看不到光标和打的文字”）：
        // ① 旧口径以 caretRect（内层 textView 内容坐标，长文时内层已滚动）
        //    直接换算到外层 contentView——内层滚动被重复计入外层偏移，
        //    长文末行时外层被多滚一段，正文整体被顶出顶栏上方，光标与
        //    正在打的字随之出可视区。
        // ② 外层 scrollView 底已锚工具栏顶（工具栏底锚键盘顶，即滚动区帧底
        //    本就在键盘上方），旧口径又在可视底再减一份 contentInset.bottom
        //    （= 键盘高），可视底被低估约一个键盘高——正文帧底恒被判定
        //    “在可视区下方”，键盘弹起完成回调几乎每次都触发一次外层上滑。
        // 修法（只改本函数，不动键盘 inset 动画、可见性三态、字数圆环等）：
        // 外层只负责“正文帧本身是否在可视区内”，光标在帧内的可见性交
        // 给内层 textView 自身滚动（isScrollEnabled=true、高度封顶在键盘
        // 上方，系统标准 caret 滚动只在打到帧内可视区外时动内层）。
        // 正常输入时正文帧恒在可视区内 → 本函数 no-op，外层不再上滑，
        //    光标与文字始终留在帧内可见；手动把外层滑走后，焦点/键盘
        //    事件仍按帧顶/帧底最小量把帧拉回可视区，不丢光标。
        // 2026-11-01 Li 定：标题聚焦不滚动——本函数只守正文，
        // 标题为焦点方时直接返回 false（键盘完成回调、焦点回调
        // 走到这里都不再为标题动外层偏移）。
        guard !headlineField.isFirstResponder else { return false }
        let fieldFrameInContent: CGRect
        if textView.isFirstResponder {
            // textView 是 contentStack 的 arranged 子视图：frame 在 contentStack
            // 坐标系内，经 superview 换算到 contentView 才是外层滚动的坐标口径；
            // 不直接用 caretRect，避免内层滚动被重复计入外层偏移。
            fieldFrameInContent = contentView.convert(textView.frame, from: textView.superview ?? contentView)
        } else {
            return false
        }
        let topInset = scrollView.contentInset.top
        let bottomInset = scrollView.contentInset.bottom
        let visibleTop = scrollView.contentOffset.y + topInset
        // 滚动区帧底已在键盘上方（底锚工具栏顶），可视底不再减键盘 inset；
        // bottomInset 只保留在下方 maxY 合法范围计算里，不参与可见判定。
        let visibleBottom = scrollView.contentOffset.y + scrollView.bounds.height
        var targetY = scrollView.contentOffset.y
        if fieldFrameInContent.minY < visibleTop {
            targetY = fieldFrameInContent.minY - topInset - Self.focusVisibleTopMargin
        } else if fieldFrameInContent.maxY > visibleBottom {
            targetY = fieldFrameInContent.maxY - scrollView.bounds.height
        } else {
            return false
        }
        let minY = -topInset
        let maxY = max(minY, scrollView.contentSize.height + bottomInset - scrollView.bounds.height)
        targetY = min(max(targetY, minY), maxY)
        // 2pt 死区：目标与现偏移差不到 2pt 时不动，防键盘帧微变、
        // 内层 caret 微移引发的反复微跳（视觉上也是闪）。
        if abs(targetY - scrollView.contentOffset.y) < 2 { return false }
        if animated, let duration = duration, let curveRaw = curveRaw {
            let options = UIView.AnimationOptions(rawValue: curveRaw << 16)
            UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState], animations: {
                self.scrollView.setContentOffset(CGPoint(x: self.scrollView.contentOffset.x, y: targetY), animated: false)
            })
        } else if animated {
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: targetY), animated: BearyMotion.animated(true))
        } else {
            // 仅内部调用方明确要求时才瞬时改（现行调用方已全部改为动效，
            // 本分支保留作兜底，不再是键盘路径的默认行为）。
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: targetY), animated: false)
        }
        return true
    }

    @objc private func keyboardWillShow(_ notification: Notification) {
        BearyLog.debug(tag: "Diag", message: "composer-keyboard-willShow")
        applyKeyboard(notification, showing: true)
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        applyKeyboard(notification, showing: false)
    }

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        // 旋转、表情/听写键盘高度变化、悬浮键盘拖动只发 WillChangeFrame，不发 WillShow：
        // 同一套 inset 计算跟随最终帧；出现时与 WillShow 同值、beginFromCurrentState 保证幂等，不叠加；
        // 键盘收起时最终帧在屏外，算出的高度为 0，与 WillHide 一致。
        applyKeyboard(notification, showing: true)
    }

    /// 52 批收键盘：点编辑器空白处收键盘（手势挂在 scrollView 上；正文区点按由下方代理排除，不干扰聚焦）。
    @objc private func dismissKeyboardTap() {
        view.endEditing(true)
    }

    /// 手势代理：落在正文 textView（含占位 label 子视图）内的点按
    /// 不触发收键盘，交给输入框正常聚焦/选区；其余空白与控件点按照常收键盘
    /// （cancelsTouchesInView=false，控件自身点按不受影响）。
    /// 109：标题输入框（headlineField）点按同样排除，见函数内分支。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let touchedView = touch.view, touchedView.isDescendant(of: textView) || touchedView === textView {
            return false
        }
        // 109：标题输入框点按同样不触发收键盘，交给输入框正常聚焦。
        if let touchedView = touch.view, touchedView.isDescendant(of: headlineWrap) || touchedView === headlineField {
            return false
        }
        return true
    }

    private func applyKeyboard(_ notification: Notification, showing: Bool) {
        var height: CGFloat = 0
        if showing {
            if let userInfo = notification.userInfo {
                if let frameValue = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue {
                    let frame = view.convert(frameValue.cgRectValue, from: nil)
                    // iPad 浮动键盘：键盘框底未贴到视图底边时，底部并未被遮挡，
                    // 旧口径 view 底减键盘顶会把键盘下方的空隙也算成遮挡，工具栏
                    // 被多顶一截；只有键盘贴底（框底到达或超出视图底边）时，才按
                    // 旧口径算遮挡高度，贴底键盘行为与现行一致；1pt 容差防浮点
                    // 舍入把贴底误判成浮动（真浮动悬空都是几十 pt 以上的间隙）。
                    if frame.maxY >= view.bounds.maxY - 1 {
                        height = max(0, view.bounds.maxY - frame.minY)
                    } else {
                        height = 0
                    }
                }
            }
        }
        var duration: TimeInterval = 0.25
        var curveRaw: UInt = 0
        if let userInfo = notification.userInfo {
            if let d = userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double {
                duration = d
            }
            if let c = userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber {
                curveRaw = c.uintValue
            }
        }
        // 2026-10-31 闪回去重：WillShow 与 WillChangeFrame 对同一次出现
        // 各发一次，高度与可见态都未变时第二遍直接跳过——不重跑 inset
        // 动画、不重跑完成回调的偏移修正，否则两遍动画＋瞬时修正打架。
        if showing && height > 0 && keyboardVisible && (height == lastAppliedKeyboardHeight || height == currentKeyboardHeight) {
            return
        }
        keyboardAnimationInFlight = true
        // 编辑器批第 5 项：键盘高度存属性供 updateTextViewHeight 封顶扣减。
        currentKeyboardHeight = height
        // 2026-10-29 第 28 项：弹出跃迁（此前不可见 → 现在有高度）时保存原位；
        // 帧变化不重复保存；收起时在同一动画周期内恢复原位（clamp 到收起后的
        // 合法范围；键盘显示期间用户主动拖动后快照作废、不恢复）。
        let wasVisible = keyboardVisible
        let isHiding = !showing || height == 0
        if showing && height > 0 && !wasVisible {
            keyboardSavedContentOffset = scrollView.contentOffset
            keyboardVisible = true
        } else if isHiding && wasVisible {
            keyboardVisible = false
        }
        // 2026-11-01：标题抵消逻辑已随标题滚动链删除，弹出前原位
        // 不再单独取一份；收起恢复仍走 keyboardSavedContentOffset 原逻辑。
        let options = UIView.AnimationOptions(rawValue: curveRaw << 16)
        UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState], animations: { [weak self] in
            guard let self = self else { return }
            // 2026-11-10 审计 A3：不再手动加键盘底 inset——scrollView 底已锚
            // 工具栏顶、工具栏底锚 keyboardLayoutGuide 顶，滚动区帧底本就在
            // 键盘上方；再加一份等于键盘高的底 inset 只会多出一段空白可滚
            // 区、指示条上抬。contentInset.bottom / scrollIndicatorInsets.bottom
            // 恒为 0（contentInsetAdjustmentBehavior = .never，系统也不补）。
            // 封顶重算走同一键盘曲线；layoutIfNeeded 使高度约束变化随键盘动画走，
            // 而非下一布局帧跳变。
            // 6-3 例外：本 layoutIfNeeded 在键盘动画内、duration/curve 均取键盘通知，
            // 属系统曲线同步，保留不重写（不要当作通用约束动画口径扩散）。
            // 审计 7-9：先布局、再算高——工具栏底锚 keyboardLayoutGuide，键盘帧变后
            // 须先跑一轮 layoutIfNeeded 让滚动区帧落到新高，updateTextViewHeight 读到的
            // scrollView.bounds.height 才是新视口高；旧顺序（先算高、后布局）读到旧高，
            // 正文先按旧高撑开、下一布局帧再缩回。曲线/时长不动，两次 layoutIfNeeded
            // 同在键盘动画块内、随同一曲线走。
            self.view.layoutIfNeeded()
            self.updateTextViewHeight()
            self.view.layoutIfNeeded()
            // 2026-11-16 跳动审计第三批第 3 条：收起恢复并进同一动画周期——
            // 按收起后合法范围 clamp 弹出前存的旧位置，随键盘动画一起回位，
            // 不再在完成回调里另起一段动画（收起时内容先跟布局走、动画结束
            // 后再动一次，就是报的“又移动一次”）。键盘显示期间用户主动拖过，
            // 快照已在 scrollViewWillBeginDragging 里作废，这里不恢复。
            if isHiding, let saved = self.keyboardSavedContentOffset {
                self.keyboardSavedContentOffset = nil
                let minY = -self.scrollView.contentInset.top
                let maxY = max(minY, self.scrollView.contentSize.height + self.scrollView.contentInset.bottom - self.scrollView.bounds.height)
                let restoredY = min(max(saved.y, minY), maxY)
                if abs(restoredY - self.scrollView.contentOffset.y) >= 2 {
                    self.scrollView.setContentOffset(CGPoint(x: self.scrollView.contentOffset.x, y: restoredY), animated: false)
                }
            }
            // 64 包反馈修（第 13 项）：不再给 textView 内层加键盘底 inset——旧代码内外两层
            // 同加 keyboardHeight，空态下内层可视高 =  bounds 高 − 键盘高成负值，caret
            // 可见性计算退化、contentOffset 自己往上跳（占位 label 随之下滑），即 Li 报的
            // “什么都没写也会往上滑一下”。滚动区帧底已在键盘上方，内层 inset
            // 是冗余的；去掉后空态 caret 本就在可视区内，打开与空态 contentOffset 全程不动，
            // 长文 caret 仍走系统标准 caret 可见滚动（只在用户打到可视区外时动）。
        }, completion: { [weak self] _ in
            guard let self = self else { return }
            self.keyboardAnimationInFlight = false
            if showing && height > 0 {
                self.lastAppliedKeyboardHeight = height
            } else if isHiding {
                self.lastAppliedKeyboardHeight = -1
            }
            // 2026-10-31：inset 落定后的修正只做一次、且一律带键盘曲线
            // 动效——旧代码这里是 animated:false 的瞬时修正，键盘动画刚
            // 把内容顶上去、完成回调又无动效改回去，就是“上滑后闪回来”。
            // 2026-11-16 跳动审计第三批第 3 条：收起恢复已并进键盘动画
            // 本身（见动画块），完成回调不再另起一段滚动；这里只剩弹出
            // 后的焦点滚动消化。
            if !isHiding {
                // 光标已在可视区时 scrollFocused 内部 no-op；键盘在途
                // 中点按记下的 pending 在此统一消化，只做一次。
                self.pendingFocusScrollAfterKeyboard = false
                // 2026-11-01：标题抵消与守卫复查已随标题滚动链删除；
                // 标题为焦点方时 scrollFocusedFieldIntoView 直接返回 false，
                // 这里只剩正文路径。
                _ = self.scrollFocusedFieldIntoView(animated: BearyMotion.animated(true), duration: duration, curveRaw: curveRaw)
            }
        })
    }

    // MARK: - 通用

    /// 关编辑器后仍可见的 toast：挂在 presenting 方视图上（网页 toast 在页面层、
    /// 不随编辑器关闭而消失的等价处理），调用方随后走 onCancelled 关闭本页。
    /// 若无 presenting 方（如已被 dismiss），退回本页 toast。落点由组件按
    /// 呈现方实际 chrome 算：呈现方是 Chrome 容器时落 FAB／底栏之上，
    /// 其他呈现方（详情等）落 -32。
    private func showToastAfterClose(message: String) {
        if let parent = presentingViewController {
            BearyToast.show(in: parent.view, message: message)
        } else {
            showToast(message: message)
        }
    }

    private func showAlert(message: String) {
        // 原 alert 无标题，底 sheet 标题传空（只显说明＋按钮，不另起文案）。
        BearyConfirmSheet.show(from: self, title: "", message: message, actions: [
            BearyConfirmSheet.Action(title: "确定", style: .default),
        ])
    }
}

// MARK: - 图片条单项（class，便于上传回调按身份认领，不受数组顺序变化影响）

/// 视频日记编辑器项（单段）：serverKey/posterKey = 已上传后的服务端
/// key；localFile/posterFile = 待传的压缩 mp4 与封面 JPEG 本地文件名
/// （草稿图片目录，见 BearyDraftImageStore.saveDiaryVideo）；duration 秒数、
/// width/height 像素（上传 body 用）；uploading/failed 与图片项同款；
/// 上传代次＋在途任务＋发起账号仿 ComposerImageItem 的令牌门控
/// （见 startVideoUpload/cancelVideoUpload）。
private final class ComposerVideoItem {
    var serverKey: String?
    var posterKey: String?
    var duration: Int
    var width: Int
    var height: Int
    var localFile: String?
    var posterFile: String?
    var uploading: Bool
    var failed: Bool
    var uploadGeneration = 0
    var uploadAccountId: Int?
    var uploadTask: URLSessionTask?
    /// 原图标记（true=原图直通，false=720p 压缩）；分片续传态
    /// （uploadId／nextPartIndex／partSize／totalParts／partEtags／
    /// fileSize／mimeType）见 BearyDraftVideoItem。
    var isOriginal = false
    var uploadId: String?
    var nextPartIndex = 0
    var partSize = 0
    var totalParts = 0
    var partEtags: [Int: String] = [:]
    var fileSize = 0
    var mimeType: String?
    let posterView: UIImageView
    let durationLabel: UILabel
    let statusLabel: UILabel
    let spinner: UIActivityIndicatorView
    let retryButton: UIButton
    let removeButton: UIButton
    let textStack: UIStackView

    init(duration: Int, width: Int, height: Int, localFile: String?, posterFile: String?, serverKey: String?, posterKey: String?, uploading: Bool, failed: Bool, posterView: UIImageView, durationLabel: UILabel, statusLabel: UILabel, spinner: UIActivityIndicatorView, retryButton: UIButton, removeButton: UIButton, textStack: UIStackView) {
        self.duration = duration
        self.width = width
        self.height = height
        self.localFile = localFile
        self.posterFile = posterFile
        self.serverKey = serverKey
        self.posterKey = posterKey
        self.uploading = uploading
        self.failed = failed
        self.posterView = posterView
        self.durationLabel = durationLabel
        self.statusLabel = statusLabel
        self.spinner = spinner
        self.retryButton = retryButton
        self.removeButton = removeButton
        self.textStack = textStack
    }
}

private final class ComposerImageItem {
    var key: String?
    var uploading: Bool
    /// 审计-编辑器详情：上传代次 + 在途任务 + 发起账号。每次发起上传
    /// （编码开始）代次 +1 并绑定当前鉴权账号，由回包认领；取消/删图
    /// 时再 +1 并 cancel 任务，过期回包（代次不符或已不在条里）一律丢弃，
    /// 不得覆盖更新的上传态。代次与发起账号只在上传锁内读写（见
    /// BearyComposerViewController.uploadStateLock），编码完成后的起传
    /// 门控只认发起时捕获的（代次，账号），两者任一不符即不起传。
    var uploadGeneration = 0
    /// 本次上传发起时绑定的鉴权账号（BearyAPI.authAccountId 快照）；
    /// 取消时清掉。只在上传锁内读写。
    var uploadAccountId: Int?
    var uploadTask: URLSessionTask?
    var localFile: String?
    var failed: Bool
    /// 实况（待传视频已落盘 + 已上传 key）：
    /// liveVideoData = 本轮新选实况待上传的 mov（上传成功后清掉，只留 key）；
    /// liveVideoKey = 服务端视频 key（上传回包 live_key，或编辑回填的原实况）。
    /// liveVideoFile = 待传 mov 的本地文件名（<uuid>.mov，静图同 stem，
    /// B1：随静图一起落盘，杀 App 后从草稿读回 liveVideoData 再续传）；
    /// 上传成功/裁剪/删图时随静图一起清（见 deletePair）。
    /// liveVideoMissing = 草稿里有 liveVideoFile 但磁盘文件不在：静图预览
    /// 保留，不自动续传、不随发布静默降级为静态，须用户重新选择。
    var liveVideoData: Data?
    var liveVideoKey: String?
    var liveVideoFile: String?
    var liveVideoMissing = false
    /// 原图确认（2026-11-12 Li 定）：本次新选图的上传方式，nil=未确认。
    /// 原图/压缩二选一，按本次选的这批图生效；关闭弹窗后留待确认条重开；
    /// 发布时有未确认项先弹确认弹窗。设计上让 #1451（发布时统一上传）
    /// 合入后变基好接：届时发布中心按本标记逐项取原图或压缩字节上传。
    var uploadMode: BearyUploadMode?
    /// 原图本地文件名（与静图同 stem 的 <uuid>.orig）；nil=无原图
    ///（压缩项/裁剪项/老草稿/未取到原图时）。
    var originalFile: String?
    /// 原图字节数（弹窗展示用；恢复时读持久化值，不重读文件）。
    var originalBytes: Int?
    /// 原图是否超 5MB 已自动回落压缩（弹窗脚注与 toast 计数用）。
    var originalOversize = false
    /// 是否曾从原图回落压缩（超限/剥 GPS 失败/格式不明任一；提示去重用）。
    var fellBackFromOriginal = false
    let container: UIView
    let imageView: UIImageView
    let spinner: BearyWebRingSpinnerView
    /// F7：缩略图底边上传进度条（3pt 橙条，F9 同款）＋已展示到的最大进度
    ///（单调递增，防回包抖动回退；新一轮起传由 markUploading 清零）。
    let progressView: UIProgressView
    var uploadProgressValue: Float = 0
    let failView: UIView
    let removeButton: UIButton

    init(key: String?, uploading: Bool, localFile: String?, failed: Bool, container: UIView, imageView: UIImageView, spinner: BearyWebRingSpinnerView, progressView: UIProgressView, failView: UIView, removeButton: UIButton) {
        self.key = key
        self.uploading = uploading
        self.localFile = localFile
        self.failed = failed
        self.container = container
        self.imageView = imageView
        self.spinner = spinner
        self.progressView = progressView
        self.failView = failView
        self.removeButton = removeButton
    }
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
//    保存走 PUT，编辑时限按 2026-11-18 定版（非 Plus 发布后 1 小时内可改，超过 1 小时
//    只能 Plus 改；服务端 PUT 同样校验，超限回 edit_expired），与可见性无关；
//    成功后删本轮新选图的本地文件（原日记的图 localFile 为 nil，不受影响），失败不删、留着重试。
// 4. 草稿 v3 多槽：正文/心情/图片/天气/@/引用全部进草稿，杀 App 后原样恢复；
//    发布成功与丢弃只清本篇（currentDraftId），不碰其他篇。
// 5. 发布/保存无确认弹框（决议第 3 项 B）：点发布/保存直接发；有失败图时 toast 拦截不发（决议第 5 项 A）。
// 6. 超 2000 字红字提示用 BearyColors.destructiveText，字数圆环仍走 BearyColors.red 同步变红；
//    图片 × 衬底用 BearyColors.scrim（固定深色半透明，深色下 ink 是近白、白字会看不清）；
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

// MARK: - 112 引用列表 v2 状态 pill（预览 preview-quote-list-status-v2-20261031.html）
//
// 裸字 + 细边、无底色块：公开橙实线、私密蓝实线、限时橙虚线；字 12、内边距 2/8。
// 虚线用 CAShapeLayer 自画（1.5pt、dash [4, 3]），
// 布局时按当前 bounds 重画；深浅切换时重解动态蓝（orange 为固定色，无需重解）。
// 仅展示、不拦截点按（行按钮的点按选引用行为不动）。
private final class BearyQuoteStatusPillView: UIView {

    enum Style {
        case `public`
        case `private`
        case limited
        case friends
    }

    private let label = UILabel()
    private let dashedLayer = CAShapeLayer()
    private var style: Style = .public

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.translatesAutoresizingMaskIntoConstraints = false
        // 第一轮 11：裸 12pt 改 scaledFont，跟随系统字号。
        label.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 12))
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 1
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
        layer.cornerRadius = 999
        layer.masksToBounds = true
        dashedLayer.fillColor = UIColor.clear.cgColor
        dashedLayer.lineWidth = 1.5
        dashedLayer.lineDashPattern = [4, 3]
        layer.addSublayer(dashedLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(text: String, style: Style) {
        self.style = style
        label.text = text
        applyColors()
        setNeedsLayout()
    }

    private func applyColors() {
        if style == .friends {
            // 仅好友与搜索页同口径：墨字灰底（黑白灰新标准），与私密蓝档区分。
            label.textColor = BearyColors.ink
            backgroundColor = BearyColors.surface2
            dashedLayer.isHidden = true
            layer.borderWidth = 0
            return
        }
        backgroundColor = .clear
        let color: UIColor = (style == .public) ? BearyColors.orange : BearyColors.blue
        label.textColor = (style == .public) ? BearyColors.deepOrangeText : BearyColors.blue
        if style == .limited {
            layer.borderWidth = 0
            dashedLayer.strokeColor = color.cgColor
            dashedLayer.isHidden = false
        } else {
            dashedLayer.isHidden = true
            layer.borderWidth = 1.5
            layer.bearyDynamicBorderColor = color
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if style == .limited {
            dashedLayer.frame = bounds
            // 与草稿箱虚线钮（#2019）同病：描边以 path 为中心，path 贴 bounds 边时
            // 外侧一半落在 layer 外被裁掉（本 pill 另有 masksToBounds，必裁），
            // 顶边只剩一半粗、底边却近全粗，上下不一。path 内缩半个线宽，
            // 整条描边落进 layer 内，四边同粗；外沿仍贴 bounds、圆角同步减半个
            // 线宽（height / 2 - 0.75），外形不动。线宽 1.5、pattern [4, 3] 不动。
            let halfLine = dashedLayer.lineWidth / 2
            dashedLayer.path = UIBezierPath(
                roundedRect: bounds.insetBy(dx: halfLine, dy: halfLine),
                cornerRadius: bounds.height / 2 - halfLine
            ).cgPath
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColors()
    }
}
