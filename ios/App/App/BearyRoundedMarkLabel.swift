import UIKit
import CoreText

// O-2 拆分：圆角 mark label（CoreText 排版画圆角底）（自 BearySearchViewController.swift 纯搬移，零行为变化）


// MARK: - 圆角 mark label（网页 mark 圆角 3 的原生等价）
//
// NSAttributedString 的 .backgroundColor 是直角底，画不出圆角；本 label 在
// drawText 前用 CoreText 对 attributedText 做一次同字体/同段落样式的排版，
// 对带 markColorKey 属性的 run 逐段画圆角 3 填充（左右各扩 1px，
// 对应网页 mark padding 0 1px），再由 super 画文字。
// 约束与取舍：排版宽度取 drawText 的 rect，与 UILabel 自身布局同宽；
// 只画落入 rect 前 numberOfLines 行内的片段（截断行外的命中不画，
// 与 UILabel 截断后不可见一致）；单行截断尾部的省略号区若恰有命中，
// 底色可能盖到省略号上——属极少数长文本尾部命中，接受该偏差。

final class BearyRoundedMarkLabel: UILabel {

    static let markColorKey = NSAttributedString.Key("BearyRoundedMarkColor")

    override func drawText(in rect: CGRect) {
        guard let attributed = attributedText else {
            super.drawText(in: rect)
            return
        }
        var hasMark = false
        attributed.enumerateAttribute(Self.markColorKey, in: NSRange(location: 0, length: attributed.length), options: []) { value, _, stop in
            if value != nil {
                hasMark = true
                stop.pointee = true
            }
        }
        if !hasMark {
            super.drawText(in: rect)
            return
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, nil)
        guard let lines = CTFrameGetLines(frame) as? [CTLine] else {
            super.drawText(in: rect)
            return
        }
        let maxLines = numberOfLines == 0 ? lines.count : min(numberOfLines, lines.count)
        var origins = [CGPoint](repeating: CGPoint.zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRangeMake(0, 0), &origins)
        for lineIndex in 0..<maxLines {
            let line = lines[lineIndex]
            let origin = origins[lineIndex]
            guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else {
                continue
            }
            for run in runs {
                let rawAttributes = CTRunGetAttributes(run) as NSDictionary
                guard let markColor = rawAttributes[Self.markColorKey.rawValue] as? UIColor else {
                    continue
                }
                let runRange = CTRunGetStringRange(run)
                let offset = CTLineGetOffsetForStringIndex(line, runRange.location, nil)
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                let runWidth = CTRunGetTypographicBounds(run, CFRangeMake(0, 0), &ascent, &descent, nil)
                if runWidth <= 0 {
                    continue
                }
                // CoreText 坐标 y 向上、原点在 path 底部；UIKit 坐标 y 向下。
                let runTop = origin.y + ascent
                var runRect = CGRect(
                    x: rect.minX + origin.x + offset,
                    y: rect.minY + rect.height - runTop,
                    width: runWidth,
                    height: ascent + descent
                )
                if runRect.maxY < rect.minY || runRect.minY > rect.maxY {
                    continue
                }
                runRect = runRect.insetBy(dx: -1, dy: 0)
                markColor.setFill()
                UIBezierPath(roundedRect: runRect, cornerRadius: 3).fill() // beary-lint: allow
            }
        }
        super.drawText(in: rect)
    }
}
