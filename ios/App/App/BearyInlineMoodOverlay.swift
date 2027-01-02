import UIKit

// MARK: - 内联心情表情动画覆盖层（编辑器 / 详情 / 卡片）

/// 正文/标题里 [mood:] 附件只画静态图（小熊 PNG／节日 Lottie
/// 静态帧），动画靠本覆盖层贴 BearyEmoteView 在附件矩形上播，与
/// BearyInlineGIFOverlay 同机制。宿主二选一：编辑器 UITextView（滚出
/// 可见区停播、滚回恢复）或详情/卡片 UILabel（整 label 一起显隐，
/// 复用/离屏由调用方 clear/setVisible）。覆盖视图不收触摸；减动效
/// 由 BearyEmoteView 自身处理（静帧）。
final class BearyInlineMoodOverlay {
    private weak var textView: UITextView?
    private weak var label: UILabel?
    private var views: [String: BearyEmoteView] = [:]
    private var dark: Bool?
    private var visible = true
    private var lastLabelSignature = ""

    func attach(to textView: UITextView, dark: Bool) {
        if self.textView !== textView || self.dark != dark {
            clear()
            self.textView = textView
            self.label = nil
            self.dark = dark
        }
        update()
    }

    /// 绑 UILabel（详情/卡片正文与标题）；宽变/文本重建/深浅切换后
    /// 重复调，签名未变时内部短路（layoutSubviews 每帧调也不重算）。
    func attach(to label: UILabel, dark: Bool) {
        if self.label !== label || self.dark != dark {
            clear()
            self.label = label
            self.textView = nil
            self.dark = dark
        }
        update()
    }

    func clear() {
        for view in views.values {
            view.stop()
            view.removeFromSuperview()
        }
        views.removeAll()
        lastLabelSignature = ""
    }

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        if visible {
            updateVisibility()
        } else {
            for view in views.values { view.stop() }
        }
    }

    func update() {
        if label != nil {
            updateLabel()
            return
        }
        if let textView = textView {
            BearyInlineAttachmentHider.hideStaticImages(in: textView, attribute: BearyText.inlineMoodKeyAttribute)
        }
        guard let textView = textView, let attributed = textView.attributedText,
              attributed.length > 0, textView.bounds.width > 0 else {
            clear()
            return
        }
        let layout = textView.layoutManager
        let container = textView.textContainer
        let inset = textView.textContainerInset
        var seen: Set<String> = []
        var occurrence: [String: Int] = [:]
        // 逐字扫：enumerateAttribute 会把相邻同 key 合并成一段，两个
        // 相同表情挨着会算成双宽矩形只剩一个；id 按同 key 出现序编，
        // 前文增删移位时复用同一视图、不重建 Lottie。
        var index = 0
        while index < attributed.length {
            var effective = NSRange(location: index, length: 0)
            let value = attributed.attribute(BearyText.inlineMoodKeyAttribute, at: index, effectiveRange: &effective)
            guard let key = value as? String, !key.isEmpty else {
                index = max(effective.location + effective.length, index + 1)
                continue
            }
            let range = NSRange(location: index, length: 1)
            index += 1
            let glyphRange = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.location != NSNotFound, glyphRange.length > 0 else { continue }
            var rect = layout.boundingRect(forGlyphRange: glyphRange, in: container)
            rect = rect.offsetBy(dx: inset.left, dy: inset.top)
            guard rect.width > 0, rect.height > 0 else { continue }
            // 附件图是正方形（字号×1.875），行片段矩形更高：按宽取方、
            // 垂直居中，与静态附件图重合。
            let side = rect.width
            let frame = CGRect(x: rect.minX, y: rect.midY - side / 2, width: side, height: side)
            let nth = occurrence[key, default: 0]
            occurrence[key] = nth + 1
            let id = "\(key)#\(nth)"
            seen.insert(id)
            if let view = views[id] {
                if view.frame != frame { view.frame = frame }
                textView.bringSubviewToFront(view)
                continue
            }
            let view = BearyEmoteView(key: key, animated: true)
            view.isUserInteractionEnabled = false
            view.frame = frame
            textView.addSubview(view)
            views[id] = view
        }
        for (id, view) in views where seen.contains(id) == false {
            view.stop()
            view.removeFromSuperview()
            views.removeValue(forKey: id)
        }
        updateVisibility()
    }

    /// UILabel 宿主版 update：label 无公开 layoutManager，自建
    /// NSTextStorage 按 label 实际排版（宽/行数/截断）算附件矩形，
    /// 与 BearyInlineGIFOverlay 的 label 版同口径；折叠行外、截断掉
    /// 的表情不贴。签名（文本/宽/行数/深浅）未变直接返回。
    private func updateLabel() {
        if let label = label {
            BearyInlineAttachmentHider.hideStaticImages(in: label, attribute: BearyText.inlineMoodKeyAttribute)
        }
        guard let label = label, let attributed = label.attributedText,
              attributed.length > 0, label.bounds.width > 0 else {
            clear()
            return
        }
        let signature = "\(attributed.string.hashValue)#\(label.bounds.width)#\(label.bounds.height)#\(label.numberOfLines)#\(label.font.pointSize)#\(dark == true)"
        if signature == lastLabelSignature { return }
        lastLabelSignature = signature
        let storage = NSTextStorage(attributedString: attributed)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: label.bounds.width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = label.numberOfLines
        container.lineBreakMode = label.lineBreakMode
        layout.addTextContainer(container)
        let textRect = label.textRect(forBounds: label.bounds, limitedToNumberOfLines: label.numberOfLines)
        var seen: Set<String> = []
        var occurrence: [String: Int] = [:]
        var index = 0
        while index < attributed.length {
            var effective = NSRange(location: index, length: 0)
            let value = attributed.attribute(BearyText.inlineMoodKeyAttribute, at: index, effectiveRange: &effective)
            guard let key = value as? String, !key.isEmpty else {
                index = max(effective.location + effective.length, index + 1)
                continue
            }
            let range = NSRange(location: index, length: 1)
            index += 1
            let glyphRange = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.location != NSNotFound, glyphRange.length > 0 else { continue }
            var rect = layout.boundingRect(forGlyphRange: glyphRange, in: container)
            rect = rect.offsetBy(dx: textRect.origin.x, dy: textRect.origin.y)
            guard rect.width > 0, rect.height > 0, textRect.intersects(rect) else { continue }
            let side = rect.width
            let frame = CGRect(x: rect.minX, y: rect.midY - side / 2, width: side, height: side)
            let nth = occurrence[key, default: 0]
            occurrence[key] = nth + 1
            let id = "\(key)#\(nth)"
            seen.insert(id)
            if let view = views[id] {
                if view.frame != frame { view.frame = frame }
                continue
            }
            let view = BearyEmoteView(key: key, animated: true)
            view.isUserInteractionEnabled = false
            view.frame = frame
            label.addSubview(view)
            views[id] = view
        }
        for (id, view) in views where seen.contains(id) == false {
            view.stop()
            view.removeFromSuperview()
            views.removeValue(forKey: id)
        }
        updateVisibility()
    }

    /// 滚动时刷：可见区内播、区外停；顺带置顶（UITextView 内部画布
    /// 布局后可能盖住覆盖层，静态附件图不透明会遮住动画）。
    /// UILabel 宿主整 label 一起显隐：visible 时全播、否则全停。
    func updateVisibility() {
        if label != nil {
            for view in views.values {
                if visible {
                    if !view.isPlayingNow { view.play() }
                } else if view.isPlayingNow {
                    view.stop()
                }
            }
            return
        }
        guard let textView = textView else { return }
        let visibleRect = CGRect(origin: textView.contentOffset, size: textView.bounds.size).insetBy(dx: 0, dy: -80)
        for view in views.values {
            textView.bringSubviewToFront(view)
            if visible && visibleRect.intersects(view.frame) {
                if !view.isPlayingNow { view.play() }
            } else if view.isPlayingNow {
                view.stop()
            }
        }
    }
}
