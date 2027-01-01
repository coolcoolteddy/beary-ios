import UIKit
import CoreText
import ImageIO

struct BearyPDFOptions: Equatable, Sendable {
    enum Layout: Int, CaseIterable, Sendable { case poster, collage, margin, reading }
    var layout: Layout = .poster
    var collection = false
    var letter = false
    var size = 1
    var compact = false
    var cover = false
    var metadata = true
    var numbers = true
    var stickers = true
    var selected: String?

}

struct BearyPDFOutput: Sendable {
    let bytes: Data
    let summaries: [String]
    let options: BearyPDFOptions
}

enum BearyPDFEngine {
    typealias Source = BearyEntrySyncStore.PDFSource
    private static let ink = UIColor(red:41/255,green:40/255,blue:34/255,alpha:1)
    private static let muted = UIColor(red:107/255,green:103/255,blue:93/255,alpha:1)
    private static let accent = UIColor(red:191/255,green:80/255,blue:42/255,alpha:1)
    // Original R6.2 numerals: this is the approved hand-drawn geometry,
    // not a system font approximation. Coordinates use the HTML's 282×110 viewBox.
    private static let numerals = [
        "M 35 7 C 13 5 7 29 8 54 C 9 81 17 95 34 94 C 54 93 60 71 59 46 C 58 22 51 8 35 7 Z",
        "M 12 26 Q 25 18 35 7 Q 37 46 36 93 M 15 94 Q 34 93 55 94",
        "M 9 26 C 13 1 53 0 56 24 C 60 47 24 62 9 88 Q 5 95 16 94 L 59 93",
        "M 10 18 C 20 2 54 3 53 25 Q 53 43 29 47 C 69 45 66 94 32 94 Q 15 94 8 81",
        "M 39 8 Q 25 28 7 64 Q 30 66 62 63 M 48 27 Q 47 58 48 94",
        "M 54 8 Q 29 7 14 9 L 11 45 C 30 35 56 39 57 64 C 59 94 25 104 8 83",
        "M 51 11 C 26 -4 5 25 8 64 C 10 107 60 102 58 67 C 57 39 23 35 9 58",
        "M 7 10 Q 30 6 59 9 Q 31 54 24 94",
        "M 33 49 C 1 39 7 7 33 7 C 61 7 63 37 33 49 C -3 62 3 95 34 94 C 65 94 67 62 33 49 Z",
        "M 14 89 C 38 106 61 80 57 39 C 56 -4 7 -1 8 34 C 9 62 42 66 57 43"
    ]
    private static func serif(_ size: CGFloat) -> UIFont {
        let base = UIFont.systemFont(ofSize:size,weight:.semibold)
        return UIFont(descriptor:base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor,size:size)
    }
    private static func dateInk(_ date: Date, calendar: Calendar, in rect: CGRect, context: CGContext) {
        let digits = String(format:"%02d%02d",calendar.component(.month,from:date),calendar.component(.day,from:date))
        guard digits.count == 4 else { return }
        context.saveGState()
        context.translateBy(x:rect.minX,y:rect.minY)
        let scale = rect.width/282
        context.scaleBy(x:scale,y:scale)
        context.setStrokeColor(accent.cgColor)
        context.setFillColor(accent.cgColor)
        context.setLineWidth(9.8)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for (i,digit) in digits.enumerated() {
            guard let number = digit.wholeNumberValue, numerals.indices.contains(number) else { continue }
            context.saveGState()
            context.translateBy(x:[CGFloat(0),64,148,212][i],y:5)
            // Commands are statically supplied above; each has a fixed arity.
            let words = numerals[number].split(separator:" ").map(String.init)
            var cursor = 0
            func point() -> CGPoint {
                defer { cursor += 2 }
                return CGPoint(x:Double(words[cursor]) ?? 0,y:Double(words[cursor+1]) ?? 0)
            }
            context.beginPath()
            while cursor < words.count {
                let command = words[cursor]
                cursor += 1
                switch command {
                case "M": context.move(to:point())
                case "L": context.addLine(to:point())
                case "Q": let control=point(), end=point(); context.addQuadCurve(to:end,control:control)
                case "C": let c1=point(), c2=point(), end=point(); context.addCurve(to:end,control1:c1,control2:c2)
                case "Z": context.closePath()
                default: break
                }
            }
            context.strokePath()
            context.restoreGState()
        }
        context.fillEllipse(in:CGRect(x:132.8,y:87.8,width:8.4,height:8.4))
        context.restoreGState()
    }
    private static func wax(_ rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x:rect.minX,y:rect.minY)
        context.scaleBy(x:rect.width/120,y:rect.height/12)
        context.setStrokeColor(UIColor(red:200/255,green:103/255,blue:46/255,alpha:1).cgColor)
        context.setLineWidth(3.2); context.setLineCap(.round)
        context.move(to:CGPoint(x:2,y:8))
        context.addQuadCurve(to:CGPoint(x:29,y:4),control:CGPoint(x:17,y:3))
        context.addLine(to:CGPoint(x:42,y:6))
        context.addQuadCurve(to:CGPoint(x:68,y:4),control:CGPoint(x:53,y:8))
        context.addQuadCurve(to:CGPoint(x:94,y:4),control:CGPoint(x:83,y:0))
        context.addQuadCurve(to:CGPoint(x:118,y:4),control:CGPoint(x:109,y:1))
        context.strokePath(); context.restoreGState()
    }

    // Rasterize only a 96×96 alpha silhouette for wrapping. The printed
    // sticker itself is the verified original PDF page, drawn as a vector.
    private struct StampShape {
        let document: CGPDFDocument
        let page: CGPDFPage
        let pose: DiaryStamp
        let box: CGRect
        let runs: [CGRect]

        init?(_ stamp: BearyDiaryAttachmentStore.PDFSticker) {
            guard let provider = CGDataProvider(data:stamp.bytes as CFData),
                  let document = CGPDFDocument(provider), document.numberOfPages == 1,
                  let page = document.page(at:1) else { return nil }
            let box = page.getBoxRect(.mediaBox)
            guard box.origin == .zero, min(box.width,box.height) >= 1,
                  max(box.width,box.height) <= 1024 else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.opaque = false; format.scale = 1
            let raster = UIGraphicsImageRenderer(size:CGSize(width:96,height:96),format:format).image { output in
                let cg = output.cgContext
                cg.translateBy(x:0,y:96)
                cg.scaleBy(x:96/box.width,y:-96/box.height)
                cg.drawPDFPage(page)
            }
            guard let image = raster.cgImage else { return nil }
            var rgba = [UInt8](repeating:0,count:96*96*4)
            let valid = rgba.withUnsafeMutableBytes { bytes -> Bool in
                guard let cg = CGContext(data:bytes.baseAddress,width:96,height:96,bitsPerComponent:8,
                    bytesPerRow:96*4,space:CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return false }
                cg.draw(image,in:CGRect(x:0,y:0,width:96,height:96)); return true
            }
            guard valid else { return nil }
            var runs: [CGRect] = []
            for row in 0..<96 {
                var x = 0
                while x<96 {
                    if rgba[(row*96+x)*4+3]<48 { x+=1; continue }
                    let first = x
                    while x<96 && rgba[(row*96+x)*4+3]>=48 { x+=1 }
                    runs.append(CGRect(x:first,y:row,width:x-first,height:1))
                }
            }
            guard !runs.isEmpty else { return nil }
            self.document = document; self.page = page; self.pose = stamp.pose
            self.box = box; self.runs = runs
        }
    }

    private struct PlacedStamp {
        let shape: StampShape
        let center: CGPoint
        let size: CGSize
        let bounds: CGRect
        func draw(_ context: CGContext) {
            context.saveGState()
            context.translateBy(x:center.x,y:center.y)
            context.rotate(by:shape.pose.angle)
            context.translateBy(x:-size.width/2,y:size.height/2)
            context.scaleBy(x:size.width/shape.box.width,y:-size.height/shape.box.height)
            context.clip(to: shape.box)
            context.drawPDFPage(shape.page)
            context.restoreGState()
        }
        func addExclusions(to bands: inout [Int:[CGRect]]) {
            let transform = CGAffineTransform(translationX:center.x,y:center.y)
                .rotated(by:shape.pose.angle).translatedBy(x:-size.width/2,y:-size.height/2)
                .scaledBy(x:size.width/96,y:size.height/96)
            for strip in shape.runs {
                let step: CGFloat = abs(sin(shape.pose.angle)) < 0.01 ? 96 : 4
                for x in stride(from:strip.minX,to:strip.maxX,by:step) {
                    let run = CGRect(x:x,y:strip.minY,width:min(step,strip.maxX-x),height:1)
                        .applying(transform).insetBy(dx:-6.75,dy:-6.75)
                    for band in Int(floor(run.minY/4))...Int(floor(run.maxY/4)) {
                        bands[band,default:[]].append(run)
                    }
                }
            }
        }
    }

    static func render(_ options: BearyPDFOptions, source: Source) throws -> BearyPDFOutput {
        let rows = options.collection ? source.rows : source.rows.filter { $0.id == options.selected }
        guard !rows.isEmpty, source.includesMetadata == options.metadata,
              source.includesStickers == options.stickers else { throw PDFIssue.unavailable }
        guard rows.count <= 500 - (options.collection && options.cover ? 1 : 0),
              (0...2).contains(options.size) else { throw PDFIssue.size }
        let bounds = CGRect(x:0,y:0,width:options.letter ? 612 : 595.275,height:options.letter ? 792 : 841.89)
        let left: CGFloat = 48, right: CGFloat = 48, top: CGFloat = 36.75
        let width = bounds.width-left-right, bottom = bounds.height-40.5
        let bodySize = [CGFloat(11.025),12.225,13.8][options.size]
        let bodyFont = UIFont.systemFont(ofSize:bodySize)
        let titleFont = serif([CGFloat(34.5),30,29.25,26.25][options.layout.rawValue])
        // R6.2 uses physical print sizes; the device text scale must not repaginate a saved file.
        enum PrintType {
            static let date: CGFloat = 9
            static let metadata: CGFloat = 9.75
            static let folio: CGFloat = 8.25
        }
        let dateFont = UIFont.systemFont(ofSize: PrintType.date)
        let folioFont = UIFont.systemFont(ofSize: PrintType.folio)
        let metaFont = UIFont.systemFont(ofSize: PrintType.metadata)
        var summaries = [String](), failure: Error?
        let bytes = UIGraphicsPDFRenderer(bounds:bounds).pdfData { renderer in
            let cg = renderer.cgContext
            var y = top, pageHasContent = false
            var photos = 0, stampCount = 0
            func check() throws {
                guard !Task.isCancelled, source.current() else { throw PDFIssue.unavailable }
            }
            func label(_ value: String, _ rect: CGRect, _ font: UIFont, color: UIColor = BearyPDFEngine.muted,
                       alignment: NSTextAlignment = .natural) {
                let para = NSMutableParagraphStyle(); para.alignment = alignment
                (value as NSString).draw(with:rect,options:[.usesLineFragmentOrigin,.usesFontLeading],
                    attributes:[.font:font,.foregroundColor:color,.paragraphStyle:para],context:nil)
            }
            func begin(_ summary: String) throws {
                try check()
                guard summaries.count < 500 else { throw PDFIssue.size }
                summaries.append(summary)
                renderer.beginPage()
                cg.setFillColor(UIColor.white.cgColor); cg.fill(bounds)
                if options.numbers {
                    label(String(summaries.count),CGRect(x:0,y:bounds.height-25,width:bounds.width,height:14),
                          folioFont,alignment:.center)
                }
                y = top; pageHasContent = false
            }
            func attributed(_ text: String, font: UIFont, lineRatio: CGFloat) -> NSAttributedString {
                let style = NSMutableParagraphStyle()
                style.alignment = .natural
                style.lineBreakMode = .byWordWrapping
                style.minimumLineHeight = font.pointSize*lineRatio
                return NSAttributedString(string:text,attributes:[.font:font,.foregroundColor:ink,.paragraphStyle:style])
            }
            func height(_ text: String, font: UIFont, width: CGFloat, lineRatio: CGFloat) -> CGFloat {
                guard !text.isEmpty else { return 0 }
                let value = attributed(text,font:font,lineRatio:lineRatio)
                let setter = CTFramesetterCreateWithAttributedString(value)
                return ceil(CTFramesetterSuggestFrameSizeWithConstraints(setter,CFRange(location:0,length:value.length),nil,
                            CGSize(width:width,height:CGFloat.greatestFiniteMagnitude),nil).height)
            }
            func continuation(_ summary: String) throws {
                try begin(summary)
                // Continuation markers never repeat the title/body or read additional metadata.
                label("↳",CGRect(x:left,y:y,width:width,height:14),dateFont)
                y += 17
            }
            func flow(_ text: String, font: UIFont, x: CGFloat, w: CGFloat, ratio: CGFloat,
                      summary: String, gap: CGFloat) throws {
                guard !text.isEmpty else { return }
                let value = attributed(text,font:font,lineRatio:ratio)
                let setter = CTFramesetterCreateWithAttributedString(value)
                var offset = 0
                while offset < value.length {
                    try check()
                    if bottom-y < font.pointSize*ratio { try continuation(summary) }
                    let path = CGPath(rect:CGRect(x:x,y:bounds.height-bottom,width:w,height:bottom-y),transform:nil)
                    let frame = CTFramesetterCreateFrame(setter,CFRange(location:offset,length:0),path,nil)
                    let visible = CTFrameGetVisibleStringRange(frame)
                    guard visible.length > 0 else { throw PDFIssue.size }
                    cg.saveGState(); cg.textMatrix = .identity
                    cg.translateBy(x:0,y:bounds.height); cg.scaleBy(x:1,y:-1)
                    CTFrameDraw(frame,cg); cg.restoreGState()
                    pageHasContent = true
                    offset += visible.length
                    if offset < value.length { try continuation(summary) }
                    else {
                        let actual = CTFramesetterSuggestFrameSizeWithConstraints(setter,visible,nil,
                            CGSize(width:w,height:CGFloat.greatestFiniteMagnitude),nil).height
                        y += ceil(actual)+gap
                    }
                }
            }
            func fitted(_ image: UIImage, width: CGFloat, maxHeight: CGFloat) -> CGSize {
                let scale = min(width/image.size.width,maxHeight/image.size.height)
                return CGSize(width:image.size.width*scale,height:image.size.height*scale)
            }
            func load(_ photo: Source.Photo) throws -> UIImage {
                try check()
                guard let image = BearyImageLoader.shared.privatePDFImage(photo),
                      image.size.width > 0, image.size.height > 0 else { throw PDFIssue.photo }
                try check(); return image
            }
            func drawPhoto(_ image: UIImage, x: CGFloat, width: CGFloat, maxHeight: CGFloat,
                           summary: String) throws {
                let size = fitted(image,width:width,maxHeight:maxHeight)
                if y+size.height > bottom { try continuation(summary) }
                try check()
                image.draw(in:CGRect(x:x+(width-size.width)/2,y:y,width:size.width,height:size.height))
                pageHasContent = true; y += size.height+14
            }
            let formatter = DateFormatter()
            // Freeze the same original day zone that produced the source's
            // row.date; never re-interpret the cover using the device zone.
            let coverCalendar = BearyBeijingDay.calendar(tzName:rows[0].tzName)
            formatter.calendar = coverCalendar
            do {
                if options.collection && options.cover {
                    let title = NSLocalizedString("pdf.r62.coverTitle", comment:"PDF")
                    try begin(title)
                    let date = Date(timeIntervalSince1970:Double(rows[0].time)/1000)
                    dateInk(date,calendar:coverCalendar,in:CGRect(x:left+16,y:bounds.height*0.27,width:width*0.8,height:110),context:cg)
                    y = bounds.height*0.45
                    try flow(title,font:serif(43.5),x:left+16,w:width-32,ratio:1.3,summary:title,gap:24)
                    label("\(rows.count) · Beary",CGRect(x:left+16,y:y,width:width-32,height:25),metaFont)
                    label(rows.first!.date+" — "+rows.last!.date,CGRect(x:left+16,y:y+28,width:width-32,height:44),metaFont)
                    wax(CGRect(x:left+16,y:y+78,width:127.5,height:9),context:cg)
                    y = bottom
                }
                try source.forEachEntry(rows) { row,entry,imagesForRow,stickersForRow in
                    try check()
                    guard imagesForRow.count <= 200-photos else { throw PDFIssue.size }
                    photos += imagesForRow.count
                    let title = entry.title ?? "", body = entry.content ?? ""
                    guard !(title+body).trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
                            || !imagesForRow.isEmpty || !stickersForRow.isEmpty else { throw PDFIssue.unavailable }
                    let summary = options.metadata ? row.date : String(rows.count)
                    let date = Date(timeIntervalSince1970:Double(row.time)/1000)
                    formatter.timeZone = entry.diaryTimeZone
                    formatter.dateFormat = "yyyy.MM.dd EEEE"
                    let dateText = formatter.string(from:date)
                    formatter.dateFormat = "HH:mm"
                    let time = formatter.string(from:date)
                    let metaWidth: CGFloat
                    switch options.layout {
                    case .poster: metaWidth = width
                    case .collage: metaWidth = imagesForRow.isEmpty ? width : width*(options.compact ? 0.54 : 0.43)-18
                    case .margin: metaWidth = width-99.75
                    case .reading: metaWidth = width*0.38
                    }
                    // Keep the full time first; the book-name prefix is
                    // bounded by the actual column width, not character count.
                    func fitsMeta(_ value: String) -> Bool {
                        (value as NSString).size(withAttributes:[.font:metaFont]).width <= metaWidth
                    }
                    let meta: String
                    if !options.metadata { meta = "" }
                    else if let book = row.bookName, fitsMeta(book+" · "+time) { meta = book+" · "+time }
                    else if let book = row.bookName {
                        let letters = Array(book)
                        var low = 0, high = letters.count, fit = ""
                        while low<=high {
                            let mid = (low+high)/2
                            let candidate = String(letters.prefix(mid))+"… · "+time
                            if fitsMeta(candidate) { fit = candidate; low = mid+1 }
                            else { high = mid-1 }
                        }
                        meta = fit.isEmpty ? time : fit
                    } else { meta = time }
                    let first = try imagesForRow.first.map(load)
                    let firstParagraph = body.components(separatedBy:"\n").first ?? ""
                    let bodyInset: CGFloat = options.layout == .margin ? 43.5 : 0
                    let textWidth = width-bodyInset
                    let firstPhotoHeight = first.map { fitted($0,width:width,maxHeight:bounds.height*0.30).height } ?? 0
                    let openingEstimate = min(bottom-top,
                        height(title,font:titleFont,width:options.layout == .margin ? width-100 : width,lineRatio:1.29)
                        + firstPhotoHeight+120
                        + min(120,height(firstParagraph,font:bodyFont,width:textWidth,lineRatio:1.86)))
                    if summaries.isEmpty || y+openingEstimate+(pageHasContent ? 25.5 : 0) > bottom { try begin(summary) }
                    else if pageHasContent { y += 25.5 }
                    let openingTop = y, openingPage = summaries.count
                    let inkWidth: CGFloat = options.layout == .poster ? min(width*0.60,261) : min(width*0.50,198.75)
                    switch options.layout {
                    case .poster:
                        cg.saveGState()
                        cg.setFillColor(UIColor(red:1,green:228/255,blue:166/255,alpha:1).cgColor)
                        cg.translateBy(x:left+6,y:y+39); cg.rotate(by:-0.087)
                        cg.fillEllipse(in:CGRect(x:0,y:0,width: min(width*0.52,240),height:32))
                        cg.restoreGState()
                        dateInk(date,calendar:entry.diaryCalendar,in:CGRect(x:left,y:y,width:inkWidth,height:inkWidth/282*110),context:cg)
                        label(dateText,CGRect(x:left+inkWidth+10,y:y+inkWidth/282*110-24,width:width-inkWidth-10,height:24),dateFont)
                        y += inkWidth/282*110+9
                        if !meta.isEmpty { label(meta,CGRect(x:left,y:y,width:width,height:15),metaFont); y += 15 }
                        try flow(title,font:titleFont,x:left,w:width,ratio:1.29,summary:summary,gap:13.5)
                        if let first { try drawPhoto(first,x:left+46.5,width:options.compact ? width*0.65 : width-46.5,maxHeight:bounds.height*0.30,summary:summary) }
                    case .collage:
                        let imageWidth = width*(options.compact ? 0.46 : 0.57)
                        let titleX = first == nil ? left : left+imageWidth+18
                        let titleWidth = left+width-titleX
                        let titleHeight = height(title,font:titleFont,width:titleWidth,lineRatio:1.29)
                        if let first, titleHeight<bounds.height*0.40 {
                            let photo = fitted(first,width:imageWidth,maxHeight:bounds.height*0.26)
                            let band = max(photo.height,titleHeight+(meta.isEmpty ? 0 : 16))
                            if y+band+90>bottom { try begin(summary) }
                            let start = y
                            try check()
                            first.draw(in:CGRect(x:left+(imageWidth-photo.width)/2,y:start+(band-photo.height)/2,width:photo.width,height:photo.height))
                            y = start+max(0,(band-titleHeight-(meta.isEmpty ? 0 : 16))/2)
                            try flow(title,font:titleFont,x:titleX,w:titleWidth,ratio:1.29,summary:summary,gap:0)
                            if !meta.isEmpty { label(meta,CGRect(x:titleX,y:y,width:titleWidth,height:16),metaFont) }
                            y = max(y,start+band)+9
                        } else {
                            try flow(title,font:titleFont,x:left,w:width,ratio:1.29,summary:summary,gap:8)
                            if !meta.isEmpty { label(meta,CGRect(x:left,y:y,width:width,height:16),metaFont); y += 16 }
                            if let first { try drawPhoto(first,x:left,width:width,maxHeight:bounds.height*0.26,summary:summary) }
                        }
                        if y+inkWidth/282*110+12>bottom { try continuation(summary) }
                        dateInk(date,calendar:entry.diaryCalendar,in:CGRect(x:left,y:y,width:inkWidth,height:inkWidth/282*110),context:cg)
                        label(dateText,CGRect(x:left+inkWidth+10,y:y+inkWidth/282*110-18,width:width-inkWidth-10,height:20),dateFont)
                        y += inkWidth/282*110+9
                        wax(CGRect(x:left+width-75,y:y,width:75,height:7.5),context:cg); y += 12
                    case .margin:
                        let markWidth:CGFloat = 86.25, contentX = left+markWidth+13.5
                        let contentWidth = left+width-contentX
                        dateInk(date,calendar:entry.diaryCalendar,in:CGRect(x:left,y:y+9,width:79.5,height:31),context:cg)
                        label(dateText,CGRect(x:left,y:y+50,width:markWidth-8,height:40),folioFont)
                        wax(CGRect(x:left,y:y+92,width:65,height:7.5),context:cg)
                        if !meta.isEmpty { label(meta,CGRect(x:contentX,y:y,width:contentWidth,height:16),metaFont); y += 16 }
                        try flow(title,font:titleFont,x:contentX,w:contentWidth,ratio:1.29,summary:summary,gap:10.5)
                        if let first { try drawPhoto(first,x:contentX+7.5,width:options.compact ? contentWidth*0.72 : contentWidth-7.5,maxHeight:bounds.height*0.29,summary:summary) }
                        let markBottom = max(y,openingTop+104)
                        if summaries.count == openingPage && markBottom<=bottom {
                            cg.saveGState()
                            cg.setStrokeColor(UIColor(red:225/255,green:175/255,blue:139/255,alpha:1).cgColor)
                            cg.setLineWidth(1.5); cg.setLineDash(phase:0,lengths:[4,3])
                            cg.move(to:CGPoint(x:left+markWidth,y:openingTop)); cg.addLine(to:CGPoint(x:left+markWidth,y:markBottom))
                            cg.strokePath(); cg.restoreGState(); y=markBottom
                        }
                    case .reading:
                        label(dateText,CGRect(x:left,y:y,width:width*0.60,height:18),dateFont)
                        if !meta.isEmpty { label(meta,CGRect(x:left+width*0.62,y:y,width:width*0.38,height:18),metaFont) }
                        y += 19
                        try flow(title,font:titleFont,x:left,w:width,ratio:1.29,summary:summary,gap:13.5)
                        if let first {
                            let imgWidth = width*(options.compact ? 0.72 : 0.84)
                            try drawPhoto(first,x:left+(width-imgWidth)/2,width:imgWidth,maxHeight:bounds.height*0.29,summary:summary)
                        }
                    }
                    pageHasContent = true
                    y += 10
                    if stickersForRow.isEmpty {
                    for paragraph in body.components(separatedBy:"\n") {
                        if paragraph.isEmpty { y += bodySize*0.75; continue }
                        let need = height(paragraph,font:bodyFont,width:textWidth,lineRatio:1.86)
                        if need<=bottom-top-17 && y+need>bottom { try continuation(summary) }
                        try flow(paragraph,font:bodyFont,x:left+bodyInset,w:textWidth,ratio:1.86,summary:summary,gap:10.5)
                    }
                    } else {
                        // Map the editor's original normalized center, scale,
                        // angle and z-order to the PDF body. Do not crop or
                        // insert the sticker's original source photo.
                        guard stickersForRow.count <= 200-stampCount else { throw PDFIssue.size }
                        stampCount += stickersForRow.count
                        let lineHeight = bodySize*1.86
                        if bottom-y < lineHeight { try continuation(summary) }
                        let bodyStart = y, bodyX = left+bodyInset
                        let firstCapacity = bottom-bodyStart, subsequentTop = top+17
                        let pageCapacity = bottom-subsequentTop
                        var pageStamps: [Int:[PlacedStamp]] = [:]
                        for original in stickersForRow {
                            try check()
                            guard let shape = StampShape(original) else { throw PDFIssue.photo }
                            let aspect = shape.box.height/shape.box.width
                            var w = min(textWidth*shape.pose.width,textWidth*0.95/aspect)
                            var h = w*aspect
                            let rotation = CGAffineTransform(rotationAngle:shape.pose.angle)
                            func rotatedBounds() -> CGRect {
                                CGRect(x:-w/2,y:-h/2,width:w,height:h).applying(rotation)
                            }
                            var frame = rotatedBounds()
                            let shrink = min(1,min((textWidth-13.5)/frame.width,(pageCapacity-13.5)/frame.height))
                            w *= shrink; h *= shrink; frame = rotatedBounds()
                            guard w>0,h>0,w.isFinite,h.isFinite else { throw PDFIssue.photo }
                            let requestedY = shape.pose.y*textWidth
                            guard requestedY.isFinite,
                                  requestedY <= CGFloat(500-summaries.count)*pageCapacity+firstCapacity else { throw PDFIssue.size }
                            var pageIndex = 0
                            var localY = bodyStart+requestedY
                            if requestedY>firstCapacity {
                                let remaining = requestedY-firstCapacity
                                pageIndex = 1+Int(remaining/pageCapacity)
                                localY = subsequentTop+remaining.truncatingRemainder(dividingBy:pageCapacity)
                            }
                            if pageIndex==0 && frame.height+13.5>firstCapacity {
                                pageIndex = 1; localY = subsequentTop-frame.minY+6.75
                            }
                            guard pageIndex<500-summaries.count else { throw PDFIssue.size }
                            let pageTop = pageIndex==0 ? bodyStart : subsequentTop
                            let center = CGPoint(
                                x:min(bodyX+textWidth-frame.maxX-6.75,max(bodyX-frame.minX+6.75,bodyX+shape.pose.x*textWidth)),
                                y:min(bottom-frame.maxY-6.75,max(pageTop-frame.minY+6.75,localY)))
                            pageStamps[pageIndex,default:[]].append(PlacedStamp(shape:shape,center:center,
                                size:CGSize(width:w,height:h),bounds:frame.offsetBy(dx:center.x,dy:center.y)))
                        }

                        var bodyPage = 0, exclusions: [Int:[CGRect]] = [:], stampBottom: CGFloat = 0
                        func paintStamps() throws {
                            exclusions.removeAll(keepingCapacity:true); stampBottom = 0
                            for stamp in pageStamps[bodyPage] ?? [] {
                                try check()
                                stamp.draw(cg)
                                stamp.addExclusions(to:&exclusions)
                                stampBottom = max(stampBottom,stamp.bounds.maxY+6.75)
                                pageHasContent = true
                            }
                        }
                        func nextBodyPage() throws {
                            try continuation(summary)
                            bodyPage += 1
                            try paintStamps()
                        }
                        func clearSpace(at lineY: CGFloat) -> CGRect? {
                            var blocks: [CGRect] = []
                            for band in Int(floor(lineY/4))...Int(floor((lineY+lineHeight)/4)) {
                                blocks += exclusions[band] ?? []
                            }
                            var choices: [CGRect] = [], cursor = bodyX
                            let end = bodyX+textWidth
                            for block in blocks.sorted(by:{ $0.minX<$1.minX }) {
                                let lo = max(bodyX,block.minX), hi = min(end,block.maxX)
                                if hi<=cursor || lo>=end { continue }
                                if lo>cursor { choices.append(CGRect(x:cursor,y:lineY,width:lo-cursor,height:lineHeight)) }
                                cursor = max(cursor,hi)
                            }
                            if end>cursor { choices.append(CGRect(x:cursor,y:lineY,width:end-cursor,height:lineHeight)) }
                            return choices.max(by:{ $0.width<$1.width })
                        }
                        try paintStamps()
                        for paragraph in body.components(separatedBy:"\n") {
                            if paragraph.isEmpty { y += bodySize*0.75; continue }
                            let value = attributed(paragraph,font:bodyFont,lineRatio:1.86)
                            let typesetter = CTTypesetterCreateWithAttributedString(value)
                            let rtl = paragraph.unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) }
                            var offset = 0
                            while offset<value.length {
                                try check()
                                if y+lineHeight>bottom { try nextBodyPage() }
                                guard let fragment = clearSpace(at:y), fragment.width>=bodySize*2 else {
                                    y += lineHeight; continue
                                }
                                var length = CTTypesetterSuggestLineBreak(typesetter,offset,Double(fragment.width))
                                if length == 0 { length = CTTypesetterSuggestClusterBreak(typesetter,offset,Double(fragment.width)) }
                                guard length>0 else {
                                    if fragment.width>=textWidth-0.1 { throw PDFIssue.size }
                                    y += lineHeight; continue
                                }
                                let line = CTTypesetterCreateLine(typesetter,CFRange(location:offset,length:length))
                                let lineWidth = CTLineGetTypographicBounds(line,nil,nil,nil)
                                if lineWidth>Double(fragment.width)+1 {
                                    if fragment.width>=textWidth-0.1 { throw PDFIssue.size }
                                    y += lineHeight; continue
                                }
                                let pen = CTLineGetPenOffsetForFlush(line,rtl ? 1 : 0,Double(fragment.width))
                                let baseline = y+(lineHeight-bodyFont.lineHeight)/2+bodyFont.ascender
                                cg.saveGState(); cg.textMatrix = .identity
                                cg.translateBy(x:fragment.minX+CGFloat(pen),y:baseline); cg.scaleBy(x:1,y:-1)
                                cg.textPosition = .zero; CTLineDraw(line,cg); cg.restoreGState()
                                offset += length; y += lineHeight; pageHasContent = true
                            }
                            y += 10.5
                        }
                        // A sticker may occupy the original editor space
                        // below the last paragraph; keep it rather than
                        // silently dropping the user's art.
                        // The editor may have tall unused space after the
                        // last paragraph. Retain art on the next occupied
                        // sheets without printing intervening blank pages.
                        for target in pageStamps.keys.filter({ $0>bodyPage }).sorted() {
                            try continuation(summary)
                            bodyPage = target
                            try paintStamps()
                        }
                        y = max(y,stampBottom)
                    }
                    // Additional pictures preserve aspect ratio and stay in the
                    // same renderer/receipt; there is no extra lookup or source.
                    for photo in imagesForRow.dropFirst() {
                        try autoreleasepool {
                            let image = try load(photo)
                            let imageWidth = textWidth*(options.compact ? 0.72 : 1)
                            try drawPhoto(image,x:left+bodyInset+(textWidth-imageWidth)/2,width:imageWidth,
                                          maxHeight:bounds.height*(options.compact ? 0.20 : 0.34),summary:summary)
                        }
                    }
                }
                try check()
            } catch { failure = error }
        }
        if let failure { throw failure }
        guard !bytes.isEmpty, source.current() else { throw PDFIssue.unavailable }
        return BearyPDFOutput(bytes:bytes,summaries:summaries,options:options)
    }
}
