import UIKit

/// All positions are in the approved 360 × 720 spread. A separate reading layout
/// handles accessibility sizes. Never rasterize a diary page to hand it to another page.
@MainActor
final class AnnualPaper: UIView {
    enum Link: Equatable {
        case entry(String), month(Int), day(Date), photo(Int), mood(String), contents, close, restart, share, plus, words
    }
    struct Hit { let box: CGRect; let label: String; let link: Link }
    var hits = [Hit]()
    var spoken = [String]()
    var issue: AnnualAlbum?
    var pages = [Int]()
    var position: CGFloat = 0
    var settled = 0
    var selected = 0
    var month = 1
    var phase: CGFloat = 1
    var allowed: (() -> Bool)?
    var bitmap: ((AnnualAlbum.Photo) -> UIImage?)?
    var omittedPhoto: AnnualAlbum.Photo?
    var omittedFace: String?
    var omitMonth = false
    var collecting = false
    var progress = [Int: CGFloat]()
    var factor: CGFloat { min(bounds.width / 360, bounds.height / 720) }
    var origin: CGPoint { CGPoint(x: (bounds.width - 360 * factor) / 2, y: (bounds.height - 720 * factor) / 2) }
    var dark: Bool { traitCollection.userInterfaceStyle == .dark }
    var paper: UIColor { BearyReviewPaper.page.resolvedColor(with: traitCollection) }
    func color(_ a: Int, _ b: Int) -> UIColor {
        let v = dark ? b : a
        return UIColor(red: CGFloat(v >> 16) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    var ink: UIColor { color(0x24221f, 0xf3efe5) }
    var sub: UIColor { color(0x716e65, 0xbdb8ad) }
    var green: UIColor { color(0x1c7168, 0x81c6b4) }
    var orange: UIColor { color(0xed8b22, 0xffa348) }
    var beige: UIColor { color(0xf6efdf, 0x25221d) }
    var sky: UIColor { color(0xf7e6c8, 0x29241e) }
    var night: UIColor { color(0xdce8ee, 0x172334) }
    var mint: UIColor { color(0xe4eee3, 0x202b25) }
    var muted: UIColor { color(0xe5dfd4, 0x403e37) }
    var copyText: AnnualCopy { AnnualCopy.current }
    func physical(_ box: CGRect) -> CGRect {
        let s = factor
        return CGRect(x: origin.x + box.minX*s, y: origin.y + box.minY*s, width: box.width*s, height: box.height*s)
    }
    func step(_ lo: CGFloat, _ hi: CGFloat, _ value: CGFloat) -> CGFloat {
        let u = max(0, min(1, (value-lo)/(hi-lo)))
        return u*u*(3-2*u)
    }
    func blend(_ a: UIColor, _ b: UIColor, _ t: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, v: CGFloat = 0, z: CGFloat = 1
        var x: CGFloat = 0, y: CGFloat = 0, w: CGFloat = 0
        a.getRed(&r, green: &g, blue: &v, alpha: &z)
        b.getRed(&x, green: &y, blue: &w, alpha: &z)
        return UIColor(red: r+(x-r)*t, green: g+(y-g)*t, blue: v+(w-v)*t, alpha: 1)
    }
    private var opacity: CGFloat = 1
    func layerAt(_ alpha: CGFloat, x: CGFloat = 0, y: CGFloat = 0, _ paint: () -> Void) {
        guard alpha > 0 else { return }
        let c = UIGraphicsGetCurrentContext(), saved = opacity
        c?.saveGState(); opacity *= alpha; c?.setAlpha(opacity); c?.translateBy(x: x, y: y)
        paint(); opacity = saved; c?.restoreGState()
    }
    func action(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ label: String, _ link: Link) {
        guard collecting else { return }
        let raw = physical(CGRect(x: x, y: y, width: w, height: h))
        var center = raw.midX
        if case .photo(let i) = link, 55*factor<44 {
            center=bounds.midX+(CGFloat(i)-2.5)*44
        }
        let w=max(44,raw.width),h=max(44,raw.height)
        let box=CGRect(x:center-w/2,y:raw.midY-h/2,width:w,height:h)
        hits.append(Hit(box: box, label: label, link: link))
    }
    func text(_ x: CGFloat, _ y: CGFloat, _ value: String, _ size: CGFloat = 17, _ tint: UIColor? = nil,
              bold: Bool = false, center: Bool = false, width: CGFloat? = nil, lines: Int = 1, serif: Bool = false) {
        guard !value.isEmpty else { return }
        if collecting { spoken.append(value); return }
        let cap = width ?? (center ? min(x,360-x)*2 : 340-x)
        guard cap>0 else { return }
        let rect = CGRect(x: center ? x-cap/2 : x, y: y-3, width: cap, height: ceil(size*1.39)*CGFloat(lines)+2)
        var font = UIFont.systemFont(ofSize: size, weight: serif ? .semibold : bold ? .bold : .regular)
        if serif, let descriptor = font.fontDescriptor.withDesign(.serif) { font = UIFont(descriptor: descriptor, size: size) }
        if !copyText.chinese {
            // Measure real glyphs within the original slot. Neither the clip nor the
            // motion anchor changes with the language. Longer user text stays available
            // in the full entry, accessibility label and Dynamic Type reading table.
            let string = value as NSString
            let single = string.size(withAttributes:[.font:font]).width
            if lines == 1, single > cap-1 {
                font = font.withSize(max(min(size,11),floor(size*(cap-1)/single*10)/10))
            } else if lines>1 {
                let limit = rect.height-2
                while font.pointSize>13 {
                    let used=string.boundingRect(with:CGSize(width:cap,height:.greatestFiniteMagnitude),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:font],context:nil)
                    if used.height<=limit && font.lineHeight*CGFloat(lines)<=limit { break }
                    font=font.withSize(font.pointSize-0.5)
                }
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = center ? .center : .left
        paragraph.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        paragraph.maximumLineHeight = ceil(size*1.39)
        paragraph.minimumLineHeight = ceil((copyText.chinese ? size : font.pointSize)*1.28)
        (value as NSString).draw(with: rect, options: [.usesLineFragmentOrigin,.truncatesLastVisibleLine],
                                 attributes: [.font:font,.foregroundColor:tint ?? ink,.paragraphStyle:paragraph], context:nil)
    }
    func mid(_ x: CGFloat, _ y: CGFloat, _ s: String, _ size: CGFloat = 16, _ c: UIColor? = nil, _ w: CGFloat = 310, _ strong: Bool = false) {
        text(x,y,s,size,c,bold:strong,center:true,width:w)
    }
    func digits(_ s: String, _ x: CGFloat, _ y: CGFloat, _ height: CGFloat, _ c: UIColor, left: Bool = false) {
        if collecting { spoken.append(s); return }
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let width = BearyReviewInk.digitWidth(s)
        let origin = CGPoint(x: left ? x : x - width * height / 84, y: y)
        BearyReviewInk.drawDigits(s, from: origin, height: height, color: c, in: context)
    }
    func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ c: UIColor) {
        guard !collecting else { return }
        c.setFill(); UIBezierPath(ovalIn:CGRect(x:x-r,y:y-r,width:r*2,height:r*2)).fill()
    }
    func line(_ a: CGPoint, _ b: CGPoint, _ color: UIColor, _ width: CGFloat) {
        guard !collecting else { return }
        let p=UIBezierPath(); p.move(to:a); p.addLine(to:b); p.lineWidth=width; p.lineCapStyle = .round; color.setStroke();p.stroke()
    }
    func edge(_ y: CGFloat,_ h: CGFloat, width: CGFloat = 360, curl: CGFloat = 1) -> UIBezierPath {
        let path=UIBezierPath()
        func p(_ x: CGFloat,_ v: CGFloat) -> CGPoint {
            CGPoint(x:x*width,y:y+h*(v<0.5 ? v*curl : 1-(1-v)*curl))
        }
        func q(_ x: CGFloat,_ v: CGFloat,_ a: CGFloat,_ b: CGFloat) { path.addQuadCurve(to:p(x,v), controlPoint:p(a,b)) }
        path.move(to:p(0,0.073));q(0.106,0.072,0.053,0.06);q(0.247,0.056,0.159,0.084)
        path.addLine(to:p(0.283,0.055));q(0.475,0.043,0.4,0.017);q(0.664,0.053,0.55,0.069)
        path.addLine(to:p(0.719,0.032));q(0.906,0.027,0.804,0.005);path.addLine(to:p(1,0.006))
        path.addLine(to:p(1,0.913));q(0.888,0.927,0.948,0.944);q(0.696,0.936,0.828,0.910)
        q(0.509,0.933,0.62,0.963);path.addLine(to:p(0.461,0.947));q(0.277,0.97,0.36,0.984)
        path.addLine(to:p(0.243,0.961));q(0.108,0.962,0.156,0.947);path.addLine(to:p(0,0.998));path.close();return path
    }
    func strip(_ y: CGFloat, _ h: CGFloat, _ c: UIColor) {
        guard !collecting else { return }; c.setFill();edge(y,h).fill()
    }
    func art(_ name: String, _ x: CGFloat, _ y: CGFloat, _ side: CGFloat, _ angle: CGFloat = 0, tint: UIColor? = nil) {
        guard !collecting, let image=UIImage(named:"annual51_"+name,in:nil,compatibleWith:traitCollection), let ctx=UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState(); ctx.translateBy(x:x+side/2,y:y+side/2);ctx.rotate(by:angle * .pi/180)
        let target=CGRect(x:-side/2,y:-side/2,width:side,height:side)
        if let tint { image.withTintColor(tint,renderingMode:.alwaysOriginal).draw(in:target) } else { image.draw(in:target) }
        ctx.restoreGState()
    }
    func face(_ name: String?, _ x: CGFloat, _ y: CGFloat, _ side: CGFloat, progress u: CGFloat = 1) {
        guard let name, !collecting, name != omittedFace else { return }
        let rect=CGRect(x:x,y:y,width:side,height:side)
        let still=BearyEmoteImages.image(for:name,dark:dark)
        guard u>0.001, u<0.999, !UIAccessibility.isReduceMotionEnabled,
              let ctx=UIGraphicsGetCurrentContext(),
              let sheet=UIImage(named:"annual51_seq_"+name,in:nil,compatibleWith:traitCollection) else {
            still?.draw(in:rect);return
        }
        let idx=Int((23*step(0.01,0.95,u)).rounded())
        let visible=step(0,0.075,u)*(1-step(0.90,1,u))
        layerAt(1-visible) { still?.draw(in:rect) }
        layerAt(visible) {
            ctx.clip(to:rect)
            sheet.draw(in:CGRect(x:x-side*CGFloat(idx%6),y:y-side*CGFloat(idx/6),width:side*6,height:side*4))
        }
    }
    func yearInk(_ value: String,_ y: CGFloat,_ h: CGFloat,_ u: CGFloat) {
        guard !collecting, u<1, let ctx=UIGraphicsGetCurrentContext() else { digits(value,180,y,h,ink);return }
        layerAt(0.16) { digits(value,180,y,h,ink) }
        ctx.saveGState();ctx.clip(to:CGRect(x:85,y:y-6,width:190*step(0.02,0.67,u),height:h+12))
        digits(value,180,y,h,ink);ctx.restoreGState()
    }
    func printPhoto(_ photo: AnnualAlbum.Photo?, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, angle: CGFloat = 0, curl: CGFloat? = nil, zoom: CGFloat = 1) {
        guard photo != omittedPhoto, !collecting, let ctx=UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState();defer { ctx.restoreGState() }
        ctx.translateBy(x:x+w/2,y:y+h/2);ctx.rotate(by:angle * .pi/180);ctx.translateBy(x:-w/2,y:-h/2)
        let box=CGRect(x:0,y:0,width:w,height:h)
        if let curl, curl>0 { edge(0,h,width:w,curl:curl).addClip() } else if w==360 { edge(0,h).addClip() } else { UIBezierPath(roundedRect:box,cornerRadius:BearyCorners.annualPrint).addClip() }
        guard let photo, let img=bitmap?(photo), img.size.width>0, img.size.height>0 else {
            beige.setFill();UIRectFill(box)
            if photo != nil { mid(w/2,h/2-7,w>125 ? copyText(.missing) : copyText(.photo),13,sub,w) }
            return
        }
        let s=max(w/img.size.width,h/img.size.height)*zoom, sw=img.size.width*s, sh=img.size.height*s
        img.draw(in:CGRect(x:(w-sw)/2,y:(h-sh)/2,width:sw,height:sh))
    }
    func title(_ page: Int, _ name: String) {
        let icons=["","","review_week","review_heat","calendar","review_anniversary","calendar","review_week","review_heat","clock","moon","review_memory","review_week","review_photos","review_map","review_memory","review_anniversary"]
        if icons.indices.contains(page) { art(icons[page],23,88,22,tint:ink) }
        text(53,91,name,15,bold:true)
    }
    func describe(_ page: Int) {
        hits.removeAll();spoken.removeAll()
        guard let issue else { return }
        collecting=true;spread(page,issue,1);collecting=false
    }
    func clear() {
        issue=nil;pages=[];hits=[];spoken=[];omittedPhoto=nil;omittedFace=nil;progress=[:];bitmap=nil;allowed=nil
        layer.removeAllAnimations();layer.contents=nil;setNeedsDisplay()
    }
    override func draw(_ rect: CGRect) {
        paper.setFill();UIRectFill(rect)
        guard let issue, !pages.isEmpty, allowed?() == true, let ctx=UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState();defer {ctx.restoreGState()}
        ctx.translateBy(x:origin.x,y:origin.y);ctx.scaleBy(x:factor,y:factor)
        ctx.clip(to:CGRect(x:0,y:0,width:360,height:720))
        let a=min(pages.count-1,max(0,Int(position))),b=min(a+1,pages.count-1),t=position-CGFloat(a)
        if t<=0 || a==b { spread(pages[a],issue,a==settled ? phase : 1) }
        else { turn(pages[a],pages[b],t,issue) }
        let n=CGFloat(pages.count),dx=320/n
        for i in pages.indices {
            let box=CGRect(x:20+CGFloat(i)*dx,y:15,width:dx-3,height:2)
            muted.setFill();UIRectFill(box)
            let width=box.width*max(0,min(1,position+1-CGFloat(i)))
            (i==Int(position.rounded()) ? orange : sub).setFill();UIRectFill(CGRect(x:box.minX,y:15,width:width,height:2))
        }
        art("list",20,34,20,tint:ink);text(49,38,copyText.pageIndex(Int(position.rounded())+1,pages.count),12,sub)
        art("close",317,32,23,tint:ink)
    }
}
