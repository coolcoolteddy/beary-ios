import UIKit

extension AnnualPaper {
    private func inlineNumber(_ value: String, unit: String, x: CGFloat, y: CGFloat, cap: CGFloat) {
        let labelFont=BearyDynamicType.annualInlineUnitFont()
        let unitWidth=ceil((unit as NSString).size(withAttributes:[.font:labelFont]).width)+4
        let font=BearyDynamicType.annualInlineNumberFont()
        let numeric=UIFont(descriptor:font.fontDescriptor.withDesign(.serif) ?? font.fontDescriptor,size:48)
        let width=ceil((value as NSString).size(withAttributes:[.font:numeric]).width)+4
        let scale=min(1,cap/(width+unitWidth+10))
        text(x,y,value,48*scale,bold:true,width:width*scale,serif:true)
        text(x+(width+8)*scale,y+18*scale,unit,21*scale,bold:true,width:unitWidth*scale)
    }
    func spread(_ n: Int, _ a: AnnualAlbum, _ u: CGFloat) {
        let d = a.data, rise = 1-step(0,0.78,u)
        let c=copyText
        let year = c.index(a.year), days = d.writtenDays.count
        let top = a.photos.first
        func drawing(_ name: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ angle: CGFloat = 0) {
            let late=1-step(0.1,0.84,u), tilt=sin(.pi*u), sw=sin(2 * .pi*u)*tilt
            let motion: (CGFloat,CGFloat,CGFloat)
            switch name {
            case "journal": motion=(0,7*late,-4*tilt)
            case "leaf": motion=(3*sw,-13*late,6*sw)
            case "seed": motion=(0,4*late,-4*sw)
            case "plant": motion=(0,4*late,3*sw)
            case "binder": motion=(0,6*late,2*tilt)
            case "clipnote": motion=(0,7*late,4*tilt)
            case "camera": motion=(0,4*late,-3*tilt)
            case "foldmap": motion=(0,5*late,-4*tilt)
            default: motion=(0,0,0)
            }
            let shrink=w*late*((name=="plant" || name=="seed") ? 0.18 : name=="journal" ? 0.06 : 0)
            art(name,x+motion.0+shrink/2,y+motion.1+shrink+2*rise,w-shrink,angle+motion.2)
        }
        func brand(_ y: CGFloat) {
            art("reportBear",141,y,29,tint:ink);text(176,y+5,"Beary",20,bold:true)
        }
        func open(_ r: AnnualAlbum.Record, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            action(x,y,w,h,c(.readEntry,r.dateText,r.heading),.entry(r.id))
        }
        if (2...16).contains(n) { title(n, Self.names[n]) }
        switch n {
        case 1:
            brand(83); yearInk(year,152,63,u);mid(180,238,AnnualCopy.current(.report),24,ink,310,true)
            if let top { printPhoto(top,0,286,360,252,zoom:1+0.06*rise) } else { noPhotoSummary(d,286,252) }
            drawing("journal",250,482,89,4)
            text(24,566,c.cover(d.total,days),16,bold:true)
            text(24,634,AnnualCopy.current(.start),17,green,bold:true,width:92);art("arrow_right",121-rise*3,632,21,tint:green)
        case 2:
            let r=a.first
            if !collecting { book(1-step(0.04,0.73,u)) }
            digits(r.stamp,49,208,34,green,left:true);text(50,256,r.time,15,sub)
            if r.body.isEmpty,let photo=r.photo { printPhoto(photo,48,299,260,162) }
            else {
                let body=String((r.body.isEmpty ? r.title : r.body).prefix(42))
                if !c.chinese {
                    text(48,332,body,29,bold:true,width:278,lines:3,serif:true)
                } else if let comma=body.firstIndex(of:"，"),body.distance(from:body.startIndex,to:comma)<9 {
                    text(48,332,String(body[...comma]),29,bold:true,width:278,serif:true)
                    text(48,379,String(body[body.index(after:comma)...]),29,bold:true,width:278,lines:2,serif:true)
                } else {
                    let firstLine=String(body.prefix(body.count>9 ? min(9,(body.count+1)/2) : body.count))
                    text(48,332,firstLine,29,bold:true,width:278,serif:true)
                    text(48,379,String(body.dropFirst(firstLine.count)),29,bold:true,width:278,lines:2,serif:true)
                }
            }
            text(49,488,r.body.isEmpty && r.photo==nil ? "" : r.title,17,bold:true,width:176);read(244,488);text(25,643,c(r.body.isEmpty ? .firstEntry : .firstLine),16,sub)
            open(r,223,462,114,68)
        case 3:
            text(24,161,c(.inYear,year),17,sub,width:c.chinese ? 316 : 196);inlineNumber(c.number(days),unit:c(days==1 ? .dayOne : .dayMany),x:21,y:202,cap:190)
            text(24,273,AnnualCopy.current(.wrote),24,bold:true,width:copyText.chinese ? 316 : 200);drawing("seed",222,177,106,2)
            let peak=d.monthWrittenDays.max() ?? 0
            var previous: CGPoint?
            for (i,value) in d.monthWrittenDays.enumerated() {
                let x=29+CGFloat(i)*27.45, y=510-CGFloat(value)*6.1
                let point=CGPoint(x:x,y:y)
                layerAt(0.23+0.77*step(CGFloat(i)*0.05,0.37+CGFloat(i)*0.05,u)) {
                    if let previous { line(previous,point,green,1.9) }
                    dot(x,y,value==peak ? 5 : 3.4,value==peak ? orange : green)
                    mid(x,y-23,c.number(value),12,ink,26,true)
                }
                previous=point;mid(x,530,copyText.index(i+1),12,sub,26)
            }
            let months=d.monthWrittenDays.indices.filter { d.monthWrittenDays[$0]==peak }.map { c.month($0+1,short:true) }
            text(24,615,c(months.count>1 ? .monthsPeak : .monthPeak,months.joined(separator:c(.monthList)),c.days(peak)),16,width:312,lines:2)
        case 4:
            text(23,142,c(.calSummary,c.entries(d.total),c.days(days)),22,bold:true);text(24,185,c(.legend),14,sub)
            for (i,grid) in a.dayGrid.enumerated() {
                let x=22+CGFloat(i%3)*109,y=235+CGFloat(i/3)*93
                text(x,y,c.index(i+1),14,i+1==month ? green : ink,bold:true)
                if i+1==month && !omitMonth { dot(x+24,y+5,3,orange) }
                if !collecting {
                    for (j,count) in grid.enumerated() {
                        let shade=[muted,color(0xf4b467,0xb7925a),color(0xc47628,0xffd285),ink][min(count,3)]
                        let alpha=step(CGFloat(i)*0.033,0.44+CGFloat(i)*0.035,u)
                        dot(x+5+CGFloat(j%8)*10.6,y+33+CGFloat(j/8)*11.5,count==0 ? 2.3 : 3.5,shade.withAlphaComponent(0.35+0.65*alpha))
                    }
                }
                action(x-5,y-8,99,90,c(.monthAX,c.month(i+1),c.days(d.monthWrittenDays[i]),c.entries(d.monthCounts[i])),.month(i+1))
            }
            text(24,632,c(.monthTotals,c.month(month),c.days(d.monthWrittenDays[month-1]),c.entries(d.monthCounts[month-1])),17,bold:true)
        case 5:
            seasons(d,u);drawing("plant",20,546,112,-4)
        case 6:
            if let run=a.run {
                let dates=d.writtenDays.filter { $0>=run.start && $0<=run.end }.sorted()
                let stamps=dates.count>8 ? Array(dates.prefix(4))+Array(dates.suffix(4)) : dates
                text(24,159,Self.range(run.start,run.end,d.reviewCalendar),16,sub)
                inlineNumber(c.number(run.length),unit:c(.runUnit,c(run.length==1 ? .dayOne : .dayMany),c.entries(run.entries)),x:22,y:204,cap:205);drawing("binder",226,152,112,2)
                for (j,date) in stamps.enumerated() {
                    guard let row=a.byDay[date]?.first else { continue }
                    let x=59+80*CGFloat(j%4),y=321+99*CGFloat(j/4)
                    let count=d.dayCounts[date] ?? 0
                    let alpha=step(CGFloat(j)*0.065,0.45+CGFloat(j)*0.065,u)
                    digits(c.index(row.number),x,y+8*(1-alpha),33,j+1==stamps.count ? green : ink)
                    mid(x,y+49,c.weekday(row.weekday),13,sub,76)
                    if count<=6 { for k in 0..<count { dot(x+6*CGFloat(k)-3*CGFloat(count-1),y-11,1.9,green) } }
                    else { mid(x,y-24,c.entries(count),12,green,73) }
                    action(x-36,y-22,72,92,c(.dayCount,row.dateText,c.entries(count)),.day(date))
                }
                text(24,579,c(dates.count>8 ? .firstLastFour : dates.count==1 ? .oneDay : .everyDay),18,bold:true)
                if a.pause != nil { text(24,625,AnnualCopy.current(.pause),15,sub) }
            }
        case 7:
            guard let gap=a.pause else { return }
            let r=gap.after
            text(24,146,c(.gap,c.days(gap.days)),24,bold:true,width:193);text(24,185,c(.again),24,bold:true,width:193)
            drawing("seed",221,128,102,-4);digits(gap.before.stamp,25,254,23,sub,left:true);digits(r.stamp,249,254,23,green,left:true)
            let count=min(31,gap.days)
            for i in 0..<count {
                let f=count==1 ? CGFloat(0.5) : CGFloat(i)/CGFloat(count-1),x=36+287*f,y=321+sin(6*f+0.15)*23
                dot(x,y,min(9,122/CGFloat(count)),muted);dot(x,y,2.25,(i==count-1 ? orange : sub).withAlphaComponent(step(0.44*f,0.34+0.44*f,u)))
            }
            strip(384,249,beige);text(25,425,c(.dayWeek,r.dateText,c.weekday(r.weekday,full:true)),14,sub,width:213)
            text(24,469,r.title,22,bold:true,width:205);face(r.mood,245,404,76,progress:u)
            text(24,527,String(r.body.prefix(65)),17,width:312,lines:3);read(24,648);open(r,20,405,314,279)
        case 8:
            let peak=d.weekdayCounts[a.peakWeekday]
            text(24,154,AnnualCopy.current(.week),23,bold:true)
            let high=d.weekdayCounts.filter { $0==peak }.count
            text(24,193,high==1 ? c(.bestDay,c.weekday(a.peakWeekday,full:!c.chinese)) : c(.tiedDay,c.number(high)),23,bold:true)
            for (i,value) in d.weekdayCounts.enumerated() {
                let x=47+44*CGFloat(i),h=182*CGFloat(value)/CGFloat(max(1,peak)),start=CGFloat(i)*0.03
                let height=h*(0.2+0.8*step(start,0.64+start,u))
                wax(value==peak ? "mark" : "blueWax",x-10,495-height,20,height,value==peak ? 1 : 0.74)
                mid(x,495-h-32,c.number(value),13,ink,43,true);mid(x,514,c.weekday(i,axis:true),14,sub,43)
            }
            text(24,616,c(.hourIntro,c.weekday(a.peakWeekday),c.entries(peak)),17,bold:true)
        case 9:
            strip(117,263,sky);morning(a,rise);dial(a,u)
            timeLabel(c.time(a.peakHour),0)
        case 10:
            if let r=a.night {
                strip(117,263,night);nightMarks(r,u)
                timeLabel(r.time,1)
                quotation(a,r,shared:false);read(26,586,label:r.title.isEmpty ? AnnualCopy.current(.read) : r.title)
                face("sleepy",218,533,108,progress:u);open(r,16,563,174,60)
            }
        case 11:
            if let w=a.words.first {
                strip(117,218,mint);text(24,157,w.text,termSize(w),green,bold:true,width:209)
                keyword(a,w,u);wordDates(a,w,u)
            }
        case 12:
            guard let r=a.longest, let longest=d.longestEntry else { return }
            text(24,151,c(.charIntro),18,bold:true);inlineNumber(c.number(d.totalChars,grouped:true),unit:c(d.totalChars==1 ? .charOne : .charMany),x:22,y:195,cap:213)
            drawing("clipnote",239,150,93,-3);text(24,279,c.longest(longest.chars),19,bold:true,width:201)
            mid(286,282,r.dateText,14,sub,113)
            if let photo=r.photo { printPhoto(photo,0,325,360,214) }
            let y: CGFloat=r.photo==nil ? 365 : 552
            text(24,y,r.title,21,bold:true);text(24,y+45,String(r.body.prefix(240)),17,width:312,lines:r.photo==nil ? 8 : 1)
            text(24,647,AnnualCopy.current(.scope),14,sub);open(r,16,268,328,378)
        case 13:
            guard a.photos.indices.contains(selected) else { return }
            let photo=a.photos[selected]
            text(24,142,c(.photoIntro),21,bold:true);text(24,171,a.photos.count>1 ? c(.morePhotos,c.number(a.photos.count-1)) : c.count(d.totalPhotos,.photoTotalOne,.photoTotal),21,bold:true,width:223)
            drawing("camera",247,96,86,4);printPhoto(photo,0,196,360,273)
            if let r=a.byID[photo.id] { text(24,481,r.dateText,15,sub);text(148,481,r.place ?? r.title,15,bold:true,width:187);open(r,12,204,336,258) }
            for (j,v) in a.photos.enumerated() {
                let x=15+CGFloat(j)*55
                printPhoto(v,x,544+10*rise-(j==selected ? 7 : 0),52,70)
                action(x,532,52,94,c(j==selected ? .selected : .photoNumber,c.index(j+1)),.photo(j))
            }
        case 14:
            text(24,152,c.count(d.cities.count,.cityOne,.city),23,bold:true);drawing("foldmap",223,190,110,2)
            for (j,r) in a.places.enumerated() {
                let y=289+115*CGFloat(j)
                if let p=r.photo { printPhoto(p,23,y,94,90) } else { digits(r.stamp,68,y+28,23,green) }
                text(139,y+15,r.place ?? "",19,bold:true,width:j==0 && r.mood != nil ? 65 : 163);text(139,y+51,r.dateText,14,sub)
                if j==0 { face(r.mood,206,292,41) }
                art("chevron_right",316,y+34,17,tint:sub);open(r,21,y-9,318,110)
            }
        case 15:
            if let r=a.lastMood, let key=r.mood {
                strip(130,214,beige);text(24,171,c(.lastTitle,r.dateText,r.title),14,sub,width:202)
                text(24,216,AnnualCopy.current(.lastMood),20,bold:true,width:206)
                text(23,260,Self.moodName(key),36,bold:true,width:205,serif:true)
                if let p=r.photo { printPhoto(p,235,175,96,117,angle:-3) }
                text(24,386,AnnualCopy.current(.moodYear),18,bold:true)
                for (i,name) in a.moods.enumerated() {
                    let x=180+83*(CGFloat(i)-CGFloat(a.moods.count-1)/2)
                    let count=a.moodIDs[name]?.count ?? 0, label=Self.moodName(name)
                    let ph=min(1,max(0,(u-[CGFloat(0),0.12,0.23,0.32][i])/0.68))
                    face(name,x-38,440+4*(1-step(0,0.48,ph)),76,progress:ph);mid(x,528,label,15,ink,82,true);mid(x,564,c.times(count),17,green,82,true)
                    action(x-38,440,76,164,c(.moodAX,label,c.times(count)),.mood(name))
                }
                text(24,634,AnnualCopy.current(.moodRule),14,sub)
            }
        case 16:
            text(24,159,c(.firstLabel,a.first.dateText),14,sub);text(24,203,String(a.first.body.prefix(34)),20,bold:true,width:232,lines:2)
            drawing("leaf",262,127,75,3);text(24,303,c(.apart,c.days(a.span)),16,green,bold:true)
            let r=a.last
            if let photo=r.photo { printPhoto(photo,24,379,117,164,angle:2) }
            let x: CGFloat=r.photo == nil ? 24 : 162
            text(x,378,r.dateText,14,sub);text(x,415,String(r.body.prefix(113)),17,width:337-x,lines:5);read(x,581,label:r.title.isEmpty ? AnnualCopy.current(.read) : r.title)
            open(a.first,17,125,326,133);open(r,19,365,321,261)
        case 17:
            brand(80);yearInk(year,143,51,u);if let top { printPhoto(top,0,222,360,235) } else { noPhotoSummary(d,222,235) }
            mid(180,479,c.total(d.totalChars),22,ink,332,true)
            if let item=d.longestEntry { mid(180,517,c.longest(item.chars),16) }
            mid(180,555,c(.stats,c.days(days),c.entries(d.total)),15,sub);mid(180,588,c(.dateSpan,a.first.dateText,a.last.dateText),15,sub)
            text(24,645,AnnualCopy.current(.replay),16,green,bold:true);art("share",220,638,22,tint:green);text(249,642,AnnualCopy.current(.save),16,green,bold:true,width:91)
            action(21,621,130,70,AnnualCopy.current(.replay),.restart);action(200,619,150,66,AnnualCopy.current(.save),.share)
        default:
            drawing("journal",115,152,130);mid(180,328,AnnualCopy.current(.moreDays),23,ink,310,true);mid(180,361,AnnualCopy.current(.slow),23,ink,310,true)
            mid(180,428,AnnualCopy.current(.plus),16,sub);mid(180,527,AnnualCopy.current(.plusDetails),17,green,250,true)
            action(71,508,214,55,AnnualCopy.current(.plusDetails),.plus)
        }
    }

    private func noPhotoSummary(_ d: AnnualReportData,_ y: CGFloat,_ h: CGFloat) {
        strip(y,h,beige)
        let peak=CGFloat(max(d.monthCounts.max() ?? 0,1))
        for (i,count) in d.monthCounts.enumerated() {
            let x=41+CGFloat(i)*25, height=90*CGFloat(count)/peak
            wax(i==11 ? "mark" : "blueWax",x-7,y+145-height,15,height,0.82)
            mid(x,y+158,copyText.index(i+1),12,sub,24)
        }
        if collecting { spoken.append(copyText(.monthly,d.monthCounts.map { copyText.number($0) }.joined(separator:copyText(.monthList)))) }
    }
    static var names: [String] { AnnualCopy.current.titles }
    static func moodName(_ key: String) -> String { BearyText.moodNames[key] ?? key }
    static func range(_ start: Date, _ end: Date, _ cal: Calendar) -> String {
        AnnualCopy.current.range(start,end,cal)

    }
    func read(_ x: CGFloat, _ y: CGFloat, label: String = AnnualCopy.current(.read)) {
        if !copyText.chinese {
            let cap=min(154,308-x)
            let advance=(label as NSString).size(withAttributes:[.font:BearyDynamicType.annualReadLinkFont()]).width
            text(x,y,label,15,green,bold:true,width:cap)
            art("arrow_right",min(318,x+min(advance,cap)+7),y-1,17,tint:green)
            return
        }
        text(x,y,label,15,green,bold:true,width:min(154,308-x));art("arrow_right",min(318,x+CGFloat(min(9,label.count))*15+7),y-1,17,tint:green)
    }
}
