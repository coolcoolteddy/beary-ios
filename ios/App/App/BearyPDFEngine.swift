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
    var selected: String?

}

struct BearyPDFOutput: Sendable {
    let bytes: Data
    let summaries: [String]
    let options: BearyPDFOptions
}

enum BearyPDFEngine {
    typealias Source = BearyEntrySyncStore.PDFSource

    static func render(_ options: BearyPDFOptions, source: Source) throws -> BearyPDFOutput {
        let rows = options.collection ? source.rows : source.rows.filter { $0.id == options.selected }
        guard !rows.isEmpty else { throw PDFIssue.unavailable }
        // Each selected row needs at least one page; a collection cover needs one more.
        guard rows.count <= 500 - (options.collection && options.cover ? 1 : 0) else { throw PDFIssue.size }
        let bounds = CGRect(x:0,y:0,width:options.letter ? 612 : 595,height:options.letter ? 792 : 842)
        let margin: CGFloat = options.layout == .margin ? 132 : 48
        let width = bounds.width-margin-48
        let bottom = bounds.height-56
        var summaries = [String]()
        var failure: Error?
        let bytes = UIGraphicsPDFRenderer(bounds:bounds).pdfData { renderer in
            func check() throws {
                guard !Task.isCancelled, source.current() else { throw PDFIssue.unavailable }
            }
            func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
                (text as NSString).draw(at:CGPoint(x:x,y:y),withAttributes:[
                    .font:UIFont.systemFont(ofSize:size,weight:.semibold), .foregroundColor:UIColor.darkGray])
            }
            func begin(_ summary: String) throws {
                try check()
                guard summaries.count < 500 else { throw PDFIssue.size }
                summaries.append(summary)
                renderer.beginPage()
                renderer.cgContext.setFillColor(UIColor(red:1,green:0.994,blue:0.975,alpha:1).cgColor)
                renderer.cgContext.fill(bounds)
                if options.numbers { label(String(summaries.count),bounds.midX-5,bottom+21,10) }
            }
            do {
                if options.collection && options.cover {
                    let title = NSLocalizedString("pdf.r62.coverTitle", comment:"PDF")
                    try begin(title)
                    label(title,48,260,34)
                    label("Beary",48,320,18)
                }
                var photos = 0
                try source.forEachEntry(rows) { row,entry,imagesForRow in
                    try check()
                    // The admitted row has already decoded its canonical photo references.
                    // Refuse a known over-limit row before typesetting or decoding images.
                    guard imagesForRow.count <= 200 - photos else { throw PDFIssue.size }
                    let title = entry.title ?? ""
                    let body = entry.content ?? ""
                    guard !(title+body).trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
                            || !imagesForRow.isEmpty else { throw PDFIssue.unavailable }
                    let summary = options.metadata ? row.date : String(rows.count)
                    try begin(summary)
                    var y: CGFloat = 48
                    if options.metadata {
                        label(row.date,48,y,options.layout == .poster ? 23 : 14)
                        y += 46
                    }
                    func text(_ string: String, font: UIFont) throws {
                        guard !string.isEmpty else { return }
                        let style = NSMutableParagraphStyle()
                        style.lineSpacing = 5
                        let attributed = NSAttributedString(string:string,attributes:[
                            .font:font,.foregroundColor:UIColor.black,.paragraphStyle:style])
                        let setter = CTFramesetterCreateWithAttributedString(attributed)
                        var offset = 0
                        while offset < attributed.length {
                            try check()
                            if bottom-y < 56 { try begin(summary); y = 48 }
                            let path = CGPath(rect:CGRect(x:margin,y:bounds.height-bottom,
                                                          width:width,height:bottom-y),transform:nil)
                            let frame = CTFramesetterCreateFrame(setter,CFRange(location:offset,length:0),path,nil)
                            let length = CTFrameGetVisibleStringRange(frame).length
                            guard length > 0 else { throw PDFIssue.size }
                            let cg = renderer.cgContext
                            cg.saveGState()
                            cg.textMatrix = .identity
                            cg.translateBy(x:0,y:bounds.height)
                            cg.scaleBy(x:1,y:-1)
                            CTFrameDraw(frame,cg)
                            cg.restoreGState()
                            offset += length
                            if offset < attributed.length { try begin(summary); y = 48 }
                            else {
                                let height = CTFramesetterSuggestFrameSizeWithConstraints(setter,
                                    CTFrameGetVisibleStringRange(frame),nil,
                                    CGSize(width:width,height:CGFloat.greatestFiniteMagnitude),nil).height
                                y += ceil(height)+20
                            }
                        }
                    }
                    func images() throws {
                        let columns = options.compact || options.layout == .collage ? 2 : 1
                        let cell = (width-CGFloat(columns-1)*12)/CGFloat(columns)
                        for (n,photo) in imagesForRow.enumerated() {
                            try autoreleasepool {
                                try check()
                                photos += 1
                                guard photos <= 200 else { throw PDFIssue.size }
                                guard let image = BearyImageLoader.shared.privatePDFImage(photo),
                                      image.size.width > 0, image.size.height > 0 else { throw PDFIssue.photo }
                                try check()
                                let h: CGFloat = columns == 2 ? 186 : 308
                                if n % columns == 0 && y+h > bottom { try begin(summary); y = 48 }
                                let scale = min(cell/image.size.width,h/image.size.height)
                                let w = image.size.width*scale
                                let height = image.size.height*scale
                                let x = margin+CGFloat(n % columns)*(cell+12)
                                image.draw(in:CGRect(x:x+(cell-w)/2,y:y+(h-height)/2,width:w,height:height))
                                if n % columns == columns-1 || n == imagesForRow.count-1 { y += h+14 }
                            }
                        }
                    }
                    try text(title,font:.boldSystemFont(ofSize:22)) // beary-lint: allow fixed 22pt printed PDF heading; Dynamic Type must not change pagination
                    if options.layout != .reading { try images() }
                    try text(body,font:.systemFont(ofSize:[CGFloat(13),16,19][options.size]))
                    if options.layout == .reading { try images() }
                }
                try check()
            } catch { failure = error }
        }
        if let failure { throw failure }
        guard !bytes.isEmpty, source.current() else { throw PDFIssue.unavailable }
        return BearyPDFOutput(bytes:bytes,summaries:summaries,options:options)
    }
}
