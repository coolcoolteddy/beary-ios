import UIKit

extension AnnualPaper {
    // Same paths, clipping order and bookmark overlap as openBook5 in R5.1.
    func book(_ fall: CGFloat) {
        guard let ctx=UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.translateBy(x:0,y:6*fall)
        let page=UIBezierPath(), rim=UIBezierPath(), spine=UIBezierPath()
        func p(_ x: CGFloat,_ y: CGFloat) -> CGPoint { CGPoint(x:x,y:y) }
        page.move(to:p(17,178+4*fall)); page.addQuadCurve(to:p(346,159),controlPoint:p(132,140))
        page.addLine(to:p(350,574)); page.addQuadCurve(to:p(18,590),controlPoint:p(171,551)); page.close()
        rim.move(to:p(-10,160)); rim.addQuadCurve(to:p(17,175),controlPoint:p(4,161))
        rim.addQuadCurve(to:p(351,161),controlPoint:p(129,143)); rim.addLine(to:p(355,592))
        rim.addQuadCurve(to:p(18,608),controlPoint:p(175,572)); rim.addQuadCurve(to:p(-12,601),controlPoint:p(2,601)); rim.close()
        color(0xd48944,0x644326).setFill(); rim.fill()
        spine.move(to:p(-12,150));spine.addQuadCurve(to:p(17,172),controlPoint:p(4,157));spine.addLine(to:p(18,601))
        spine.addQuadCurve(to:p(-12,593),controlPoint:p(1,593));spine.close()
        color(0xead3ad,0x30271e).setFill();spine.fill()
        layerAt(1,x:1,y:12) { page.fill() }
        layerAt(1,x:1,y:7) { color(0xf4e2c2,0x473728).setFill(); page.fill() }
        color(0xfaf0dc,0x26221d).setFill();page.fill()
        ctx.saveGState();page.addClip()
        let shades=[color(0x84521a,0x070604).withAlphaComponent(dark ? 0.72 : 0.34).cgColor,
                    color(0xc3873c,0x070604).withAlphaComponent(dark ? 0.25 : 0.078).cgColor,UIColor.clear.cgColor]
        if let seam=CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:shades as CFArray,locations:[0,0.44,1]) {
            ctx.drawLinearGradient(seam,start:p(13,0),end:p(55,0),options:[])
        }
        let by=123+10*fall, tilt=4*fall-7
        layerAt(0.12) { art("leaf",223,by+4,126,tilt,tint:color(0x5c3c16,0x5c3c16)) }
        art("leaf",221,by,126,tilt);ctx.restoreGState()
        ctx.clip(to:CGRect(x:242,y:113,width:83,height:45));art("leaf",221,by,126,tilt)
    }

    func wax(_ name: String,_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat,_ alpha: CGFloat) {
        guard !collecting, h>0, let image=UIImage(named:"annual51_"+name),let ctx=UIGraphicsGetCurrentContext() else { return }
        layerAt(alpha,x:x,y:y) {
            ctx.clip(to:CGRect(x:0,y:0,width:w,height:h))
            for j in 0..<Int(ceil(h/63)) {
                ctx.saveGState()
                if j%2==1 { ctx.translateBy(x:w,y:0);ctx.scaleBy(x:-1,y:1) }
                image.draw(in:CGRect(x:0,y:CGFloat(j)*63,width:w,height:64));ctx.restoreGState()
            }
        }
    }
    static let seasonsByIndex=[[2,3,4],[5,6,7],[8,9,10],[11,0,1]]
    func seasonScale(_ d: AnnualReportData) -> CGFloat { min(3.7,221/CGFloat(max(1,d.seasonCounts.max() ?? 0))) }
    func seasons(_ d: AnnualReportData,_ u: CGFloat) {
        let colors=[color(0x759743,0x9fb472),color(0x278a78,0x79b7a7),color(0xdf872f,0xf5b665),color(0x507faa,0x9cb8d8)]
        let dyes=[color(0x375821,0xd9ecac),color(0x11554c,0xb0ecd9),color(0x713511,0xffd092),color(0x224b72,0xc2def4)]
        let names=copyText.seasons, peak=d.seasonCounts.max() ?? 0
        let leaders=names.indices.filter { d.seasonCounts[$0]==peak }
        text(23,145,leaders.count==1 ? copyText(.seasonPeak,names[leaders[0]]) : copyText(.seasonTie,copyText.number(leaders.count)),23,bold:true)
        text(24,190,AnnualCopy.current(.leaf),15,sub)
        for (i,group) in Self.seasonsByIndex.enumerated() {
            let x=55+83*CGFloat(i), total=d.seasonCounts[i]
            var bottom: CGFloat=493
            for (j,m) in group.enumerated() {
                let count=d.monthCounts[m], h=CGFloat(count)*seasonScale(d), top=bottom-h
                let start=0.028*CGFloat(i)+0.1*CGFloat(j), curl=4*(1-step(start,start+0.64,u))
                if h>0, !collecting,let ctx=UIGraphicsGetCurrentContext() {
                    ctx.saveGState();ctx.translateBy(x:x,y:top);ctx.scaleBy(x:(i+j)%2==0 ? 1 : -1,y:1)
                    let path=UIBezierPath(), corner=min(h*0.68,34)
                    path.move(to:CGPoint(x:-36,y:h-1));path.addQuadCurve(to:CGPoint(x:-32,y:h-corner-4),controlPoint:CGPoint(x:-38,y:h-corner))
                    path.addCurve(to:CGPoint(x:36,y:0),controlPoint1:CGPoint(x:-27,y:1+curl),controlPoint2:CGPoint(x:-7,y:2+curl))
                    path.addCurve(to:CGPoint(x:-36,y:h-1),controlPoint1:CGPoint(x:37,y:h*0.62),controlPoint2:CGPoint(x:32,y:h+2))
                    path.close();path.addClip();colors[i].withAlphaComponent(dark ? 0.33 : 0.39).setFill();path.fill()
                    wax(["wax","blueWax","mark","blueWax"][i],-38,0,78,h,dark ? 0.17 : 0.23)
                    let tint=UIBezierPath();tint.move(to:CGPoint(x:-36,y:h));tint.addQuadCurve(to:CGPoint(x:30,y:0),controlPoint:CGPoint(x:-12,y:h*0.93));tint.addLine(to:CGPoint(x:41,y:h));colors[i].withAlphaComponent(0.14).setFill();tint.fill()
                    ctx.restoreGState()
                }
                if h>=19 || collecting { mid(x,top+h/2-6,copyText(.leafValue,copyText.chinese ? copyText.index(m+1) : copyText.month(m+1,short:true),copyText.number(count)),12,dyes[i],82,true) }
                bottom=top-4
            }
            mid(x,bottom-35,copyText.entries(total),18,ink,82,true);mid(x,509,names[i],17,ink,74,true)
        }
        text(144,572,copyText(.december,copyText.entries(d.monthCounts[11])),18,bold:true)
        text(144,612,AnnualCopy.current(.winter),14,sub,width:196,lines:copyText.chinese ? 1 : 2)
    }
    func morning(_ a: AnnualAlbum,_ rise: CGFloat) {
        let hour=a.peakHour, count=a.data.hourCounts[hour]

        text(23,153,copyText.peakCaption(hour),24,bold:true,width:231)
        text(23,192,copyText(a.data.hourCounts.filter { $0==count }.count==1 ? .peak : .peakTie),23,bold:true,width:231)
        art(hour<6 || hour>=19 ? "moon" : "sun",258,144+5*rise,58,tint:color(0xaf571c,0xffb265))
        text(24,586,copyText.interval(hour,count),18,bold:true)
        if a.night != nil { text(24,634,copyText(hour<5 ? .once : .late),16,sub) }
    }
    func dial(_ a: AnnualAlbum,_ u: CGFloat) {
        let peak=CGFloat(max(1,a.data.hourCounts.max() ?? 0))
        func point(_ i: CGFloat,_ r: CGFloat) -> CGPoint {
            let angle=(i-6) * .pi/12
            return CGPoint(x:180+cos(angle)*r,y:389+sin(angle)*r)
        }
        for (j,count) in a.data.hourCounts.enumerated() {
            let f=CGFloat(j), radius=94+(6+sqrt(CGFloat(count)/peak)*36)*(0.4+0.6*step(f*0.014,0.52+f*0.014,u))
            line(point(f,94),point(f,radius),j==a.peakHour ? orange : count>0 ? green : color(0xbdb6a5,0x665f52),count>0 ? 6 : 2.6)
            if j%3==0 && !collecting { let p=point(f,149);mid(p.x,p.y-6,copyText.twoDigits(j),13,sub,36,true) }
            if collecting && count>0 { spoken.append(copyText(.hourAX,copyText.chinese ? copyText.index(j) : copyText.time(j),copyText.entries(count))) }
        }
        let p=point(CGFloat(a.peakHour)-2+2*step(0.01,0.86,u),82);dot(p.x,p.y,4.6,orange)
    }
    func nightMarks(_ r: AnnualAlbum.Record,_ u: CGFloat) {
        text(24,160,copyText(.nightDate,r.dateText),16,sub,width:220)
        art("moon",252,149+4*(1-u),55,tint:color(0x416d80,0xffce76))
        art("wish",207,270-7*step(0.2,0.8,u),131,-4*sin(.pi*u))
    }
    // Retain the exact spelling in the quote. Only a genuine, contiguous occurrence
    // may share the title layer. No guessed bridge for a missing token.
    func excerpt(_ a: AnnualAlbum,_ r: AnnualAlbum.Record) -> (String,String,String,String,String)? {
        guard let word=a.words.first, word.text.count<=8, word.ids.contains(r.id),
              let range=r.body.range(of:word.text) else { return nil }
        let left=r.body[..<range.lowerBound], right=r.body[range.upperBound...]
        let pre=String(left.suffix(4)), post=String(right.prefix(1))
        return (String(left.dropLast(pre.count).suffix(15)),pre,word.text,post,String(right.dropFirst(post.count).prefix(15)))
    }
    func tokenX(_ pre: String) -> CGFloat { 25+(pre as NSString).size(withAttributes:[.font:BearyDynamicType.annualQuotationFont()]).width }
    func quotation(_ a: AnnualAlbum,_ r: AnnualAlbum.Record,shared: Bool) {
        guard let (first,pre,term,post,last)=excerpt(a,r) else {
            text(25,407,String(r.body.prefix(64)),19,width:310,lines:4);return
        }
        let x=tokenX(pre)
        text(25,407,first,19);text(25,445,pre,19)
        if !shared { text(x,445,term,19,green,bold:true,width:copyText.chinese ? 340-x : 225) }
        let w=(term as NSString).size(withAttributes:[.font:BearyDynamicType.annualQuotationFont(bold: true)]).width
        text(x+w,445,post,19);text(25,483,last,19)
    }
    func keyword(_ a: AnnualAlbum,_ w: AnnualAlbum.Word,_ u: CGFloat) {
        art("tags",238,124+5*(1-u),94,-5+7*sin(u * .pi))
        wordCopy(w)
    }
    func wordCopy(_ w: AnnualAlbum.Word) {
        let value=copyText.number(w.ids.count);text(25,215,copyText(.wordLead),17,width:209);text(23,256,value,40,bold:true,serif:true)
        text(37+CGFloat(value.count)*24,271,copyText(w.ids.count==1 ? .wordUnitOne : .wordUnit),18)
    }
    func wordDates(_ a: AnnualAlbum,_ w: AnnualAlbum.Word,_ u: CGFloat) {
        for (i,id) in w.ids.prefix(12).enumerated() {
            guard let row=a.byID[id] else { continue }
            let x=29+CGFloat(i%3)*106,y=370+CGFloat(i/3)*65
            layerAt(0.32+0.68*step(0.03+CGFloat(i)*0.034,0.47+CGFloat(i)*0.041,u)) {
                dot(x,y+7,3.5,i==0 ? orange : green);text(x+13,y,row.stamp,17,i==0 ? color(0xaf571c,0xffb265) : ink,bold:true)
            }
            action(x-12,y-24,98,60,copyText(.wordAX,row.dateText,row.time,row.heading),.entry(id))
        }
        if w.ids.count>12 {
            text(24,627,copyText.count(w.ids.count,.seeAllOne,.seeAll),17,green,bold:true);action(18,608,322,69,copyText(.seeRelated),.words)
        } else if a.words.count>1 {
            text(24,613,AnnualCopy.current(.also),14,sub)
            for (i,other) in a.words.dropFirst().enumerated() { text(24+163*CGFloat(i),649,copyText(.otherWord,other.text,copyText.entries(other.ids.count)),17,bold:true,width:154) }
        }
    }
}
