import UIKit

@MainActor
private final class AnnualPagingElement: UIAccessibilityElement {
    var activate: (() -> Bool)?
    override func accessibilityActivate() -> Bool { activate?() ?? false }
}

@MainActor
final class AnnualReadingCell: UITableViewCell {
    func erase() {
        contentConfiguration=nil;accessibilityLabel=nil;accessibilityValue=nil
        accessibilityIdentifier=nil;layer.removeAllAnimations()
    }
    override func prepareForReuse() { super.prepareForReuse();erase() }
}
extension AnnualReader: UITableViewDataSource, UITableViewDelegate {
    enum Command {
        case open(Link), jump(Int), previous, next, back, send, retry
    }
    struct Panel {
        let link: Link
        var offset: CGFloat = 0
        var focus = 0
    }
    struct Row {
        let label: String
        var command: Command? = nil
        var style: UIFont.TextStyle = .body
        var picture: AnnualAlbum.Photo? = nil
        var card = false
    }
    func removeButtons() {
        epoch &+= 1
        paper.accessibilityElements=nil
        buttons.forEach { $0.accessibilityLabel=nil;$0.removeFromSuperview() }
        buttons.removeAll()
    }
    func clearPanel() {
        stack.removeAll();lastLink=nil;returnRow=nil;pageRestore=nil;rows.removeAll()
        scrubTable();table.isHidden=true
    }
    func scrubTable() {
        table.visibleCells.forEach { $0.contentConfiguration=nil;$0.accessibilityLabel=nil }
        table.reloadData();table.layer.removeAllAnimations()
    }
    private func button(_ label: String,_ command: Command,_ rect: CGRect) -> UIButton {
        let button=UIButton(type:.custom), stamp=epoch
        button.frame=rect;button.accessibilityLabel=label;button.isAccessibilityElement=true
        button.addAction(UIAction { [weak self,weak button] _ in
            guard let self,let button,stamp==self.epoch,button.superview===self.paper,self.canRead else { return }
            self.act(command)
        },for:.touchUpInside)
        paper.addSubview(button);buttons.append(button);return button
    }
    func rebuild(announce: Bool) {
        guard canRead,current>=0 else { return }
        let focus=lastLink
        removeButtons();paper.describe(current)
        let reading=stack.isEmpty && reflow
        paper.isHidden=reading || !stack.isEmpty;table.isHidden = !paper.isHidden
        let focusRow=returnRow
        returnRow=nil
        if !table.isHidden {
            let offset=stack.last?.offset ?? focusRow?.offset ?? 0,index=stack.last?.focus ?? focusRow?.focus ?? 0
            rows=makeRows();scrubTable();table.layoutIfNeeded()
            table.contentOffset=CGPoint(x:0,y:max(0,min(offset,table.contentSize.height-table.bounds.height)))
            if announce,rows.indices.contains(index) {
                let path=IndexPath(row:index,section:0)
                if table.cellForRow(at:path)==nil { table.scrollToRow(at:path,at:.middle,animated:false);table.layoutIfNeeded() }
                UIAccessibility.post(notification:.screenChanged,argument:table.cellForRow(at:path))
            }
            return
        }
        rows=[];scrubTable()
        let page=AnnualCopy.current(.page,AnnualCopy.current.index(paper.settled+1),AnnualCopy.current.index(paper.pages.count),AnnualPaper.names[current])
        var elements=[Any]()
        let summary=UIAccessibilityElement(accessibilityContainer:paper)
        summary.accessibilityFrameInContainerSpace=paper.physical(CGRect(x:16,y:67,width:328,height:60))
        summary.accessibilityTraits=[.staticText,.header]
        summary.accessibilityIdentifier="annual.reader.page"
        summary.accessibilityLabel=([page]+narration()).joined(separator:AnnualCopy.current(.separator))
        elements.append(summary)
        func nav(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat) -> CGRect {
            let box=paper.physical(CGRect(x:x,y:y,width:w,height:44))
            return box.insetBy(dx:min(0,(box.width-44)/2),dy:min(0,(box.height-44)/2))
        }
        elements.append(button(AnnualCopy.current(.contents),.open(.contents),nav(8,20,88)))
        elements.append(button(AnnualCopy.current(.close),.open(.close),nav(304,18,48)))
        var restore: UIButton?
        for hit in paper.hits {
            let target=button(hit.label,.open(hit.link),hit.box)
            if hit.link==focus { restore=target }
            elements.append(target)
        }
        // VoiceOver navigation is separate from the photo/date targets and never intercepts touches.
        for (dir,label) in [(-1,AnnualCopy.current(.previous)),(1,current==1 ? AnnualCopy.current(.start) : AnnualCopy.current(.next))] where paper.pages.indices.contains(paper.settled+dir) {
            let item=AnnualPagingElement(accessibilityContainer:paper)
            item.accessibilityTraits = .button;item.accessibilityLabel=label
            item.accessibilityFrameInContainerSpace=nav(dir<0 ? 1 : 310,279,44)
            let stamp=epoch
            item.activate={ [weak self] in
                guard let self,stamp==self.epoch,self.canRead else { return false };self.advance(dir);return true
            }
            elements.append(item)
        }
        paper.accessibilityElements=elements
        if announce { UIAccessibility.post(notification:.screenChanged,argument:(restore as AnyObject?) ?? summary) }
        lastLink=nil
    }
    private func narration() -> [String] {
        guard let album=paper.issue else { return [] }
        let d=album.data, c=AnnualCopy.current
        switch current {
        case 3: return [c.days(d.writtenDays.count)]+d.monthWrittenDays.enumerated().map { c(.monthDays,c.month($0.offset+1),c.days($0.element)) }
        case 4: return [c(.calAX,c.entries(d.total),c.days(d.writtenDays.count))]
        case 5: return c.seasons.enumerated().map { c(.seasonAX,$0.element,c.entries(d.seasonCounts[$0.offset])) } + d.monthCounts.enumerated().map { c(.labelCount,c.month($0.offset+1),c.entries($0.element)) }
        case 8: return d.weekdayCounts.enumerated().map { c(.labelCount,c.weekday($0.offset,full:true),c.entries($0.element)) }
        default: return paper.spoken
        }
    }
    func open(_ link: Link) {
        guard canRead,admitAction?()==true,let album=paper.issue else { return }
        if stack.isEmpty {
            guard link == .close || link == .contents || paper.hits.contains(where:{ $0.link==link }) else { return }
            lastLink=link
        }
        switch link {
        case .close: close?();return
        case .restart: finish(0);return
        case .plus: plus?();return
        case .photo(let i):
            guard current==13,album.photos.indices.contains(i) else { return }
            paper.selected=i;finish(paper.settled);return
        case .month(let m): guard current==4,(1...12).contains(m) else { return };paper.month=m
        case .mood(let key): guard current==15,full,album.moods.contains(key) else { return }
        case .day(let d): guard current==6,album.byDay[d] != nil else { return }
        case .words: guard current==11,full else { return }
        case .entry(let id):
            guard let record=album.byID[id],full || (current==2 && id==album.first.id) else { return }
            if let parent=stack.last {
                switch parent.link {
                case .mood(let key): guard record.mood==key else { return }
                case .day(let day): guard record.day==day else { return }
                case .words: guard album.words.first?.ids.contains(id)==true else { return }
                default: return
                }
            }
        case .share:
            guard full,current==17 else { return }
            #if DEBUG && targetEnvironment(simulator)
            startSharePauseProbe()
            #endif
        case .contents: break
        }
        pauseDetails();stack.append(Panel(link:link));rebuild(announce:true)
    }
    func back() {
        guard !stack.isEmpty,canRead else { return }
        _=stack.popLast()
        if stack.isEmpty { returnRow=pageRestore;pageRestore=nil;finish(paper.settled) } else { rebuild(announce:true) }
    }
    private func act(_ cmd: Command) {
        guard canRead,admitAction?()==true else { return }
        switch cmd {
        case .back: back()
        case .open(let l): open(l)
        case .jump(let i): guard paper.pages.indices.contains(i) else { return };clearPanel();finish(i)
        case .previous: advance(-1)
        case .next: advance(1)
        case .retry: failed.removeAll();preparePhotos();rebuild(announce:false)
        case .send:
            guard exportable,let cell=table.visibleCells.first(where:{ $0.accessibilityIdentifier=="annual.send" }) else { return }
            shareAnchor.frame=cell.convert(cell.bounds,to:self).intersection(bounds)
            guard !shareAnchor.frame.isEmpty else { return }
            export?(shareAnchor)
        }
    }
    private func makeRows() -> [Row] {
        guard let album=paper.issue,canRead else { return [] }
        let c=AnnualCopy.current
        func heading(_ text:String) -> Row { Row(label:text,style:.title2) }
        func line(_ r: AnnualAlbum.Record) -> Row { Row(label:c(.shortDate,r.stamp,r.time)+"\n"+r.heading,command:.open(.entry(r.id))) }
        func records(_ ids:[String]) -> [Row] { ids.compactMap { album.byID[$0].map(line) } }
        guard let panel=stack.last else {
            var result=[Row(label:AnnualCopy.current(.contents),command:.open(.contents)),Row(label:AnnualCopy.current(.close),command:.open(.close)),heading(AnnualPaper.names[current])]
            result += narration().map { Row(label:$0) }
            result += paper.hits.map { Row(label:$0.label,command:.open($0.link)) }
            if paper.settled>0 { result.append(Row(label:AnnualCopy.current(.previous),command:.previous)) }
            if paper.settled+1<paper.pages.count { result.append(Row(label:AnnualCopy.current(.next),command:.next)) }
            return result
        }
        var result=[Row(label:AnnualCopy.current(.back),command:.back)]
        switch panel.link {
        case .contents:
            result.append(heading(AnnualCopy.current(.contents)))
            for (i,n) in paper.pages.enumerated() { result.append(Row(label:c(.menuRow,c.index(i+1),AnnualPaper.names[n]),command:.jump(i))) }
        case .month(let m):
            result.append(heading(c(.monthHeader,c.month(m),c.days(album.data.monthWrittenDays[m-1]),c.entries(album.data.monthCounts[m-1]))))
            for (i,count) in album.dayGrid[m-1].enumerated() where count>0 {
                result.append(Row(label:c(.dateCount,c.date(m,i+1),c.entries(count))))
            }
        case .day(let d):
            if let day=album.byDay[d],let first=day.first { result.append(heading(first.dateText));result += day.map(line) }
        case .mood(let name):
            let ids=album.moodIDs[name] ?? []
            result.append(heading(c(.moodList,AnnualPaper.moodName(name),c.entries(ids.count))));result += records(ids)
        case .words:
            if let word=album.words.first { result.append(heading(word.text));result += records(word.ids) }
        case .entry(let id):
            if let r=album.byID[id] {
                result.append(heading(c.detail(year:album.year,month:r.month,day:r.number,time:r.time)))
                if !r.title.isEmpty { result.append(heading(r.title)) }
                if !r.body.isEmpty { result.append(Row(label:r.body)) }
                for (i,key) in r.keys.enumerated() where !key.isEmpty {
                    let photo=AnnualAlbum.Photo(id:r.id,key:key,occurrence:i)
                    result.append(Row(label:failed.contains(photo) ? c(.retry) : c(.photoIndex,c.index(i+1)),command:.retry,picture:photo))
                }
                if let place=r.place { result.append(Row(label:place)) }
            }
        case .share:
            result.append(heading(AnnualCopy.current(.save)));result.append(Row(label:AnnualCopy.current(.exportInfo)))
            result.append(Row(label:AnnualCopy.current(.card),card:true));result.append(Row(label:AnnualCopy.current(.save),command:.send))
        default: break
        }
        return result
    }
    func tableView(_ tableView: UITableView,numberOfRowsInSection section:Int) -> Int { canRead ? rows.count : 0 }
    func tableView(_ tableView: UITableView,cellForRowAt path:IndexPath) -> UITableViewCell {
        let cell=tableView.dequeueReusableCell(withIdentifier:"annual",for:path)
        cell.contentConfiguration=nil;cell.backgroundColor=BearyReviewPaper.page;cell.accessibilityIdentifier=nil;cell.accessibilityLabel=nil
        guard canRead, rows.indices.contains(path.row) else { return cell }
        let row=rows[path.row]
        var content=UIListContentConfiguration.cell()
        content.text=row.label;content.textProperties.numberOfLines=0;content.textProperties.font=UIFont.preferredFont(forTextStyle:row.style)
        content.textProperties.color=row.command==nil ? paper.ink : paper.green
        content.directionalLayoutMargins=NSDirectionalEdgeInsets(top:BearySpace.lg,leading:BearySpace.annualReaderHorizontalInset,bottom:BearySpace.lg,trailing:BearySpace.annualReaderHorizontalInset)
        if let photo=row.picture {
            if failed.contains(photo) { content.text=AnnualCopy.current(.retry) }
            content.image=images[photo];load(photo)
        } else if row.card,exportable,let album=paper.issue { content.image=AnnualKeepsake(album.data).image(paper) }
        if row.picture != nil || row.card {
            let w=max(1,min(360,table.bounds.width-48))
            content.imageProperties.maximumSize=CGSize(width:w,height:w*1.34);content.prefersSideBySideTextAndSecondaryText=false
            if content.image != nil { content.text=nil }
        }
        cell.contentConfiguration=content;cell.accessibilityLabel=row.label
        cell.accessibilityTraits=row.command != nil ? .button : row.style == .title2 ? .header : .staticText
        if case .send? = row.command { cell.accessibilityIdentifier="annual.send" }
        cell.selectionStyle=row.command==nil ? .none : .default
        return cell
    }
    func tableView(_ tableView:UITableView,didEndDisplaying cell:UITableViewCell,forRowAt path:IndexPath) {
        (cell as? AnnualReadingCell)?.erase()
    }
    func tableView(_ tableView:UITableView,didSelectRowAt path:IndexPath) {
        tableView.deselectRow(at:path,animated:false)
        guard !paused,canRead,rows.indices.contains(path.row),let cmd=rows[path.row].command else { return }
        if !stack.isEmpty { let i=stack.count-1;stack[i].offset=table.contentOffset.y;stack[i].focus=path.row }
        else if case .open(let link)=cmd { pageRestore=Panel(link:link,offset:table.contentOffset.y,focus:path.row) }
        act(cmd)
    }
    func discardMedia() {
        generation &+= 1;queue.cancelAllOperations();images.removeAll();pending.removeAll();failed.removeAll()
    }
    func preparePhotos() {
        guard canLoadPhotos,let a=paper.issue else { return }
        var needed=[AnnualAlbum.Photo]()
        let nearby=paper.pages.enumerated().filter { abs($0.offset-paper.settled)<=1 }.map { $0.element }
        if nearby.contains(1) || nearby.contains(17) { if let top=a.photos.first { needed.append(top) } }
        if nearby.contains(2),a.first.body.isEmpty,let photo=a.first.photo { needed.append(photo) }
        if full {
            if nearby.contains(12),let p=a.longest?.photo { needed.append(p) }
            if nearby.contains(13) { needed += a.photos }
            if nearby.contains(14) { needed += a.places.compactMap(\.photo) }
            if nearby.contains(15),let p=a.lastMood?.photo { needed.append(p) }
            if nearby.contains(16),let p=a.last.photo { needed.append(p) }
        }
        if stack.isEmpty { images=images.filter { needed.contains($0.key) } }
        for photo in needed { load(photo) }
    }
    // Capture the opening occurrence and active scene grant before queueing.
    // Old noncanonical references remain missing, never a mutable-cache lookup.
    private func load(_ photo: AnnualAlbum.Photo) {
        guard canLoadPhotos, images[photo] == nil, !failed.contains(photo), !pending.contains(photo),
              let section = sectionPermit, let window,
              let keys = paper.issue?.byID[photo.id]?.keys, keys.indices.contains(photo.occurrence), keys[photo.occurrence] == photo.key
        else { return }
        guard let read = capturePhoto?(photo,window) else {
            if canRead, section.isCurrent, !BearyCloudKitSync.isCanonicalPrivateMediaHash(photo.key) { failed.insert(photo) }
            return
        }
        let stamp = generation
        pending.insert(photo)
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation, weak window] in
            guard let operation, !operation.isCancelled, section.isCurrent, read.mayStartStage else { return }
            let result = BearyImageLoader.shared.privateLocalImage(read, downsampleToWidth: 900) { !operation.isCancelled }
            guard !operation.isCancelled, section.isCurrent, read.mayStartStage else { return }
            // Keep the worker slot occupied until delivery releases its bitmap.
            // Main never waits for this queue (including during cancellation).
            let delivered = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { [weak self, weak window] in
                defer { delivered.signal() }
                guard let self, let window, stamp == self.generation, self.canLoadPhotos,
                      section.isCurrent, read.mayStartStage, self.window === window else { return }
                self.pending.remove(photo)
                if let result {
                    if self.images.count >= 11, let first = self.images.keys.first { self.images[first] = nil }
                    self.images[photo] = result
                } else { self.failed.insert(photo) }
                self.paper.setNeedsDisplay()
                if let index = self.rows.firstIndex(where: { $0.picture == photo }) {
                    let path = IndexPath(row: index, section: 0)
                    if self.table.indexPathsForVisibleRows?.contains(path) == true {
                        self.table.reloadRows(at: [path], with: .none)
                    }
                }
            }
            delivered.wait()
        }
        queue.addOperation(operation)
    }
}

/// This value is the entire export boundary. It cannot draw a report view or a diary record.
struct AnnualKeepsake {
    let year: Int, counts: [Int], total: Int, days: Int, characters: Int
    init(_ data: AnnualReportData) {
        year=data.year;counts=data.monthCounts;total=data.total;days=data.writtenDays.count;characters=data.totalChars
    }
    @MainActor func image(_ paper: AnnualPaper) -> UIImage? {
        let palette=AnnualPaper()
        palette.overrideUserInterfaceStyle=paper.traitCollection.userInterfaceStyle
        guard counts.count==12,counts.reduce(0,+)==total,total>0 else { return nil }
        let format=UIGraphicsImageRendererFormat();format.scale=3;format.opaque=true
        let image=UIGraphicsImageRenderer(size:CGSize(width:360,height:480),format:format).image { _ in
            palette.paper.setFill();UIRectFill(CGRect(x:0,y:0,width:360,height:480))
            palette.art("reportBear",140,42,24,tint:palette.ink);palette.text(169,48,"Beary",16,bold:true)
            palette.digits(AnnualCopy.current.index(year),180,106,55,palette.ink);palette.mid(180,186,AnnualCopy.current(.report),20,palette.ink,310,true)
            let peak=CGFloat(max(1,counts.max() ?? 0))
            for (i,value) in counts.enumerated() {
                let h=92*CGFloat(value)/peak
                (i==11 ? palette.orange : palette.green).setFill();UIRectFill(CGRect(x:39+CGFloat(i)*24,y:350-h,width:17,height:h))
            }
            palette.mid(180,383,AnnualCopy.current.total(characters),17,palette.ink,340,true)
            palette.mid(180,415,AnnualCopy.current(.exportTotals,AnnualCopy.current.days(days),AnnualCopy.current.entries(total)),17,palette.ink,340,true)
        }
        guard let cg=image.cgImage,cg.width==1080,cg.height==1440 else { return nil }
        return image
    }
}
