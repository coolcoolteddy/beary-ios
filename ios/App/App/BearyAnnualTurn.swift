import UIKit

extension AnnualPaper {
    // A turn is a pure function of the two visible chapter IDs and fractional position.
    // Drag, reverse, interruption and completion use the same coordinate system.
    func turn(_ left: Int,_ right: Int,_ t: CGFloat,_ a: AnnualAlbum) {
        guard let ctx=UIGraphicsGetCurrentContext() else { return }
        let edge=360*(1-t), pulse=sin(t * .pi)
        let l=progress[left] ?? 0, r=progress[right] ?? 0
        let incoming=max(r,0.18*step(0.05,0.85,t)), outgoing=max(l,0.18*step(0.05,0.85,1-t))
        func panel(_ n: Int,_ x: CGFloat,_ u: CGFloat) {
            ctx.saveGState();defer { ctx.restoreGState() }
            ctx.clip(to:CGRect(x:max(0,x),y:63,width:max(0,360-abs(x)),height:657))
            ctx.translateBy(x:x,y:0);spread(n,a,u)
        }
        func leaves() { panel(left,edge-360,outgoing);panel(right,edge,incoming) }
        func fade(_ lo: CGFloat,_ hi: CGFloat) -> CGFloat { 1-step(lo,hi,t) }
        guard right==left+1 else { leaves();return }
        switch left {
        case 1, 2, 5, 6, 7, 11:
            leaves()
            if left==2 {
                layerAt(step(0.33,0.59,t)*fade(0.82,1),x:edge) {
                    digits(a.first.stamp,58,339,23,green)
                    let m=a.first.month-1
                    dot(29+CGFloat(m)*27.45,510-CGFloat(a.data.monthWrittenDays[m])*6.1,5,orange)
                }
            } else if left==7,let after=a.pause?.after {
                layerAt(step(0.29,0.57,t)*fade(0.80,0.98)) {
                    digits(after.stamp,edge+47+44*CGFloat(after.weekday),546,18,green)
                }
            }
        case 3:
            leaves()
            let q=step(0.08,0.89,t)
            layerAt(pulse) {
                for (i,count) in a.data.monthWrittenDays.enumerated() {
                    let x=29+CGFloat(i)*27.45+edge-360, y=510-CGFloat(count)*6.1
                    let endX=edge+27+CGFloat(i%3)*109, endY=268+CGFloat(i/3)*93
                    dot(x+(endX-x)*q,y+(endY-y)*q,3.4,count==a.data.monthWrittenDays.max() ? orange : green)
                }
            }
        case 4:
            omitMonth=true;leaves();omitMonth=false
            let m=month-1, s=(m+10)%12/3, q=step(0.04,0.85,t)
            let prior=Self.seasonsByIndex[s].prefix { $0 != m }
            let sum=prior.reduce(0) { $0+a.data.monthCounts[$1] }
            let endY=493-4*CGFloat(prior.count)-seasonScale(a.data)*(CGFloat(sum)+CGFloat(a.data.monthCounts[m])/2)
            let x=46+109*CGFloat(m%3), y=240+93*CGFloat(m/3)
            layerAt(fade(0.82,0.98)) { dot(x+(28+83*CGFloat(s)-x)*q,y+(endY-y)*q,3+1.2*pulse,orange) }
        case 8:
            let first=step(0,0.42,t), last=step(0.56,1,t)
            panel(8,-360*first,outgoing);panel(9,360*(1-last),incoming)
            ctx.saveGState();defer { ctx.restoreGState() }
            ctx.clip(to:CGRect(x:360*(1-first),y:68,width:360*(first-last),height:650))
            strip(233-116*last,334-71*last,sky)
            mid(180,261,copyText.weekday(a.peakWeekday),20,ink,310,true)
            mid(180,320,copyText.time(a.peakHour),47,green,310,true)
            mid(180,413,copyText.interval(a.peakHour,a.jointCount),17)
            if a.jointCount<=60 {
                for j in 0..<a.jointCount {
                    dot(90+CGFloat(j%10)*20,471+CGFloat(j/10)*22,3.8,CGFloat(j)<CGFloat(a.jointCount)*step(0.20,0.58,t) ? orange : muted)
                }
            }
        case 9:
            guard let row=a.night else { leaves();return }
            let q=step(0.07,0.78,t), fresh=step(0.18,0.32,t)
            strip(117,263,blend(sky,night,step(0.12,0.78,t)))
            layerAt(fade(0.015,0.18),y:-6*q) { title(9,Self.names[9]); morning(a,1-outgoing) }
            layerAt(fade(0,0.21)) { dial(a,outgoing) }
            layerAt(fresh,y:5*(1-fresh)) { title(10,Self.names[10]);text(24,160,copyText(.nightDate,row.dateText),16,sub,width:220) }
            layerAt(step(0.215,0.42,t)) { art("moon",252,149+4*(1-incoming),55,tint:color(0x416d80,0xffce76)) }
            let value=t<0.218 ? copyText.time(a.peakHour) : row.time
            // One and only one time layer. The entire old dial has already retired at 0.21.
            timeLabel(value,q)
            let textIn=step(0.216,0.325,t)
            layerAt(textIn,y:10*(1-textIn)) { quotation(a,row,shared:false) }
            layerAt(step(0.23,0.55,t)) { art("wish",207,270-7*step(0.2,0.8,incoming)+8*(1-q),131,-4*sin(.pi*incoming)) }
            layerAt(step(0.30,0.50,t)) { read(26,586,label:row.title.isEmpty ? AnnualCopy.current(.read) : row.title) }
            layerAt(step(0.30,0.53,t)) { face("sleepy",218,533+6*(1-q),108,progress:incoming) }
        case 10:
            guard let row=a.night, let word=a.words.first else { leaves();return }
            let v=step(0.135,0.63,t), s=step(0.08,0.86,t), into=step(0.56,0.74,t)
            strip(117,263-45*s,blend(night,mint,s))
            layerAt(fade(0.015,0.25)) {
                title(10,Self.names[10]);text(24,160,copyText(.nightDate,row.dateText),16,sub,width:220);timeLabel(row.time,1)
                art("moon",252,149+4*(1-outgoing),55,tint:color(0x416d80,0xffce76))
            }
            let part=excerpt(a,row)
            layerAt(fade(0.005,0.15)) { quotation(a,row,shared:part != nil) }
            layerAt(fade(0.19,0.345)) { art("wish",207,270-7*step(0.2,0.8,outgoing)-7*v,131,-4*sin(.pi*outgoing)) }
            layerAt(fade(0.20,0.34)) {
                read(26,586,label:row.title.isEmpty ? AnnualCopy.current(.read) : row.title);face("sleepy",218,533,108,progress:outgoing)
            }
            if let part {
                let x=tokenX(part.1)
                text(x+(24-x)*v,445-288*v,word.text,19+(termSize(word)-19)*v,green,bold:true,width:288-58*v)
            } else {
                layerAt(step(0.28,0.55,t)) { text(24,157,word.text,termSize(word),green,bold:true,width:210) }
            }
            layerAt(step(0.24,0.42,t)) { title(11,Self.names[11]) }
            layerAt(step(0.35,0.56,t)) { art("tags",238,124+5*(1-incoming)+7*(1-v),94,-5+7*sin(incoming * .pi)) }
            layerAt(into,y:6*(1-into)) { wordCopy(word) }
            layerAt(step(0.355,0.51,t)) { wordDates(a,word,incoming) }
        case 12...16:
            let from=anchor(left,a), to=anchor(right,a,matching:from?.photo)
            guard let from,let to,from.photo==to.photo else { leaves();return }
            omittedPhoto=from.photo
            let faceKey=left==14 && a.places.first?.id==a.lastMood?.id ? a.lastMood?.mood : nil
            omittedFace=faceKey
            if left==14 || left==15 {
                layerAt(fade(0.04,0.38)) { spread(left,a,outgoing) }
                layerAt(step(0.28,0.69,t)) { spread(right,a,incoming) }
            } else { leaves() }
            omittedFace=nil;omittedPhoto=nil
            let q: CGFloat
            switch left {
            case 13: q=step(0.08,0.88,t)
            case 14: q=step(0.03,0.62,t)
            case 15: q=step(0.05,0.66,t)
            default: q=step(0,1,t)
            }
            func mix(_ x: CGFloat,_ y: CGFloat) -> CGFloat { x+(y-x)*q }
            let curve=left==13 ? max(0,1-q/0.8) : left==16 ? max(0,(q-0.12)/0.88) : left==12 ? CGFloat(1) : 0
            printPhoto(from.photo,mix(from.rect.minX,to.rect.minX),mix(from.rect.minY,to.rect.minY)-(left==14 ? 32*pulse : 0),
                       mix(from.rect.width,to.rect.width),mix(from.rect.height,to.rect.height),angle:mix(from.angle,to.angle),curl:curve)
            if let faceKey {
                let x=142-83*CGFloat(a.moods.count-1)/2
                face(faceKey,mix(206,x)+14*sin(.pi*q),mix(292,440+4*(1-step(0,0.48,incoming/0.68))),mix(41,76),progress:incoming*q)
            }
        default: leaves()
        }
    }
    func timeLabel(_ value: String,_ q: CGFloat) {
        let base=BearyDynamicType.annualClockTransitionFont(progress:q)
        let initial=UIFont(descriptor:base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor,size:47+5*q)
        let measured=(value as NSString).size(withAttributes:[.font:initial]).width
        let size=copyText.chinese ? 47+5*q : (47+5*q)*min(1,217/max(1,measured))
        let font=UIFont(descriptor:base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor,size:size)
        let half=(value as NSString).size(withAttributes:[.font:font]).width/2
        text((180-half)*(1-q)+23*q,365-151*q,value,size,bold:true,width:224,serif:true)
    }
    func termSize(_ w: AnnualAlbum.Word) -> CGFloat {
        let width=(w.text as NSString).size(withAttributes:[.font:BearyDynamicType.annualKeywordFont()]).width
        return min(33,33*204/max(1,width))
    }
    private func anchor(_ n: Int,_ a: AnnualAlbum, matching: AnnualAlbum.Photo? = nil) -> (photo: AnnualAlbum.Photo,rect: CGRect,angle: CGFloat)? {
        switch n {
        case 12: if let p=a.longest?.photo { return (p,CGRect(x:0,y:325,width:360,height:214),0) }
        case 13: if a.photos.indices.contains(selected) { return (a.photos[selected],CGRect(x:0,y:196,width:360,height:273),0) }
        case 14:
            if let j=a.places.firstIndex(where:{ $0.photo==matching && matching != nil }),let p=a.places[j].photo {
                return (p,CGRect(x:23,y:289+115*CGFloat(j),width:94,height:90),0)
            }
            if let p=a.places.first?.photo { return (p,CGRect(x:23,y:289,width:94,height:90),0) }
        case 15: if let p=a.lastMood?.photo { return (p,CGRect(x:235,y:175,width:96,height:117),-3) }
        case 16: if let p=a.last.photo { return (p,CGRect(x:24,y:379,width:117,height:164),2) }
        case 17: if let p=a.photos.first { return (p,CGRect(x:0,y:222,width:360,height:235),0) }
        default: break
        }
        return nil
    }
}
