import UIKit

/// Owns only the active paper, its interaction targets and the optional detail table.
/// Admission, subscription and system presentation remain with the original controller.
@MainActor
final class AnnualReader: UIView, UIGestureRecognizerDelegate {
    typealias Link = AnnualPaper.Link
    let paper = AnnualPaper()
    let shareAnchor = UIButton(type:.custom)
    var valid: (() -> Bool)?
    var captureSection: ((UIWindow) -> BearyAppLockReadAuthority.Permit?)?
    var capturePhoto: ((AnnualAlbum.Photo, UIWindow) -> BearyProfilePhotoSource.PrivateMediaRead?)?
    private(set) var sectionPermit: BearyAppLockReadAuthority.Permit?
    var photoHostVisible: (() -> Bool)?
    private(set) var sharePause: UUID?
    var canLoadPhotos: Bool {
        active && !paused && sharePause == nil && canRead && photoHostVisible?() == true
    }
    func pausePhotosForShare(_ token: UUID) {
        sharePause = token
        paused = true
        stop()
        discardMedia()
        paper.layer.contents = nil
        removeButtons()
        rows = []
        table.visibleCells.compactMap { $0 as? AnnualReadingCell }.forEach { $0.erase() }
        scrubTable()
        table.isHidden = true
        accessibilityElementsHidden = true
        isUserInteractionEnabled = false
    }
    func endPhotoShare(_ token: UUID) {
        guard sharePause == token else { return }
        sharePause = nil
        sectionPermit = nil
        accessibilityElementsHidden = false
        isUserInteractionEnabled = true
        refresh()
    }
    #if DEBUG && targetEnvironment(simulator)
    // Synthetic queue fixture only. No image, user row, or actual disk read.
    private var shareProbeOperation: BlockOperation?
    private var shareProbeRelease: DispatchSemaphore?
    func startSharePauseProbe() {
        guard ProcessInfo.processInfo.arguments.contains("-AnnualSharePauseProbe"),
              shareProbeOperation == nil else { return }
        let gate = DispatchSemaphore(value: 0)
        let operation = BlockOperation { _ = gate.wait(timeout: .now() + 15) }
        shareProbeRelease = gate; shareProbeOperation = operation
        queue.addOperation(operation)
    }
    func consumeSharePauseProbe(_ wasExecuting: Bool) -> Bool {
        let cancelled = shareProbeOperation?.isCancelled == true
        shareProbeRelease?.signal()
        shareProbeOperation = nil; shareProbeRelease = nil
        return wasExecuting && cancelled && pending.isEmpty && images.isEmpty &&
            rows.isEmpty && table.isHidden && !canLoadPhotos && sharePause != nil
    }
    var shareProbeExecuting: Bool { shareProbeOperation?.isExecuting == true }
    #endif
    var close: (() -> Void)?
    var plus: (() -> Void)?
    var export: ((UIButton) -> Void)?
    var requestCheck: (() -> Void)?
    var admitAction: (() -> Bool)?
    let table = UITableView(frame: .zero, style: .plain)
    var rows = [Row]()
    var stack = [Panel]()
    var buttons = [UIButton]()
    var lastLink: Link?
    var returnRow: Panel?
    var pageRestore: Panel?
    var epoch = 0
    var images = [AnnualAlbum.Photo: UIImage]()
    var pending = Set<AnnualAlbum.Photo>()
    var failed = Set<AnnualAlbum.Photo>()
    var generation = 0
    let queue = OperationQueue()
    private var frameLink: CADisplayLink?
    private var lastSize = CGSize.zero
    private var moving = false
    private var seeking = false
    private var originPosition: CGFloat = 0
    private var desired: CGFloat = 0
    private var scheduled: Int?
    private var waitFor: Int?
    private var start: CFTimeInterval = 0
    private var length: Double = 0
    private var slope: CGFloat = 0
    private var beganDetail: CGFloat = 0
    private(set) var paused = true
    private var active = false
    private var invalid = false
    private var running = false
    private let pan = UIPanGestureRecognizer()
    private let tap = UITapGestureRecognizer()
    private let readTimes = [1060,1310,1140,1340,1040,1020,1040,1550,940,1420,1950,1100,1080,1050,1260,1660,1190,1270]
    private let turns = [495,520,515,568,535,568,559,554,588,660,580,520,475,540,545,524,535]
    var canRead: Bool { !invalid && paper.issue != nil && sectionPermit?.isCurrent == true && valid?() == true }
    var current: Int { paper.pages.indices.contains(paper.settled) ? paper.pages[paper.settled] : -1 }
    var reflow: Bool {
        let size=traitCollection.preferredContentSizeCategory
        return size.isAccessibilityCategory || size == .extraLarge || size == .extraExtraLarge || size == .extraExtraExtraLarge || bounds.height<485 || bounds.width<300
    }
    var reduced: Bool { UIAccessibility.isReduceMotionEnabled || UIAccessibility.isVoiceOverRunning || reflow }
    var full: Bool { !paper.pages.contains(0) }
    var exportable: Bool { canRead && full && current==17 && !moving && scheduled==nil && stack.last?.link == .share }
    override var canBecomeFirstResponder: Bool { true }

    init(album: AnnualAlbum, locked: Bool) {
        super.init(frame:.zero)
        backgroundColor=BearyReviewPaper.page
        queue.maxConcurrentOperationCount=2;queue.qualityOfService = .userInitiated
        paper.issue=album;paper.month=album.last.month
        paper.pages=visible(album,locked)
        paper.contentMode = .redraw;paper.isOpaque=true;paper.isAccessibilityElement=false
        paper.allowed={ [weak self] in self?.canLoadPhotos == true }
        paper.bitmap={ [weak self] photo in
            guard let self, self.canLoadPhotos else { return nil }
            return self.images[photo]
        }
        addSubview(paper)
        pan.maximumNumberOfTouches=1;pan.addTarget(self,action:#selector(drag(_:)));pan.delegate=self
        tap.addTarget(self,action:#selector(tapped(_:)));tap.delegate=self;tap.require(toFail:pan)
        paper.addGestureRecognizer(pan);paper.addGestureRecognizer(tap)
        table.dataSource=self;table.delegate=self;table.backgroundColor=BearyReviewPaper.page
        table.separatorStyle = .none;table.rowHeight=UITableView.automaticDimension;table.estimatedRowHeight=68
        table.isHidden=true;table.contentInsetAdjustmentBehavior = .never
        table.register(AnnualReadingCell.self,forCellReuseIdentifier:"annual")
        addSubview(table)
        shareAnchor.isAccessibilityElement=false;shareAnchor.isUserInteractionEnabled=false;addSubview(shareAnchor)
        let center=NotificationCenter.default
        for name in [UIAccessibility.reduceMotionStatusDidChangeNotification, UIAccessibility.voiceOverStatusDidChangeNotification,
                     UIContentSizeCategory.didChangeNotification, UIApplication.didBecomeActiveNotification] + BearyProfilePhotoSource.invalidations {
            center.addObserver(self,selector:#selector(refresh),name:name,object:nil)
        }
        center.addObserver(self,selector:#selector(suspend),name:UIApplication.willResignActiveNotification,object:nil)
        center.addObserver(self,selector:#selector(suspend),name:BearyAppLockManager.privateReadsRetired,object:BearyAppLockManager.shared)
        center.addObserver(self,selector:#selector(refresh),name:BearyAppLockManager.privateReadsActivated,object:BearyAppLockManager.shared)
        center.addObserver(self,selector:#selector(memoryWarning),name:UIApplication.didReceiveMemoryWarningNotification,object:nil)
    }
    required init?(coder:NSCoder) { return nil }
    deinit { frameLink?.invalidate();queue.cancelAllOperations();NotificationCenter.default.removeObserver(self) }
    private func visible(_ album: AnnualAlbum,_ locked: Bool) -> [Int] {
        locked ? Array(album.chapters.prefix(BearyPlusGate.freeAnnualReportPageCount))+[0] : album.chapters
    }
    func recheck(locked: Bool) {
        guard !invalid, let album=paper.issue else { return }
        let pages=visible(album,locked)
        guard pages != paper.pages else { return }
        stop();discardMedia();clearPanel();paper.pages=pages;paper.progress=[:]
        paper.settled=min(paper.settled,pages.count-1);paper.selected=0
        paper.position=CGFloat(paper.settled);paper.layer.contents=nil
        if canRead { finish(paper.settled) }
    }
    func show() {
        active=true
        setNeedsLayout();layoutIfNeeded()
        refresh()
        if canRead { becomeFirstResponder() }
    }
    func hide() { active=false;suspend() }
    @objc private func refresh() {
        guard !invalid else { return }
        requestCheck?()
        guard sharePause == nil else { return }
        guard !invalid, active, let window, valid?() == true, photoHostVisible?() == true else { suspend(); return }
        if sectionPermit?.isCurrent != true { sectionPermit = captureSection?(window) }
        guard canRead else { suspend(); return }
        paused=false
        finish(paper.settled,announce:false)
    }
    @objc private func suspend() {
        sectionPermit=nil;paused=true;stop();paper.position=CGFloat(paper.settled)
        pan.isEnabled=false;pan.isEnabled=true
        paper.layer.contents=nil;discardMedia()
        if stack.last?.link == .share { clearPanel() }
        removeButtons();table.isHidden=true;rows=[];scrubTable()
    }
    @objc private func memoryWarning() {
        discardMedia()
        if !paused && canRead { paper.setNeedsDisplay() }
    }
    func retire() {
        #if DEBUG && targetEnvironment(simulator)
        shareProbeRelease?.signal()
        shareProbeOperation = nil; shareProbeRelease = nil
        #endif
        invalid=true;active=false;paused=true;stop();discardMedia();clearPanel()
        NotificationCenter.default.removeObserver(self)
        sectionPermit=nil;captureSection=nil;capturePhoto=nil;photoHostVisible=nil;sharePause=nil
        valid=nil;requestCheck=nil;admitAction=nil;close=nil;plus=nil;export=nil
        removeButtons();paper.clear();table.dataSource=nil;table.delegate=nil
        accessibilityElements=nil;accessibilityElementsHidden=true;isUserInteractionEnabled=false
        layer.removeAllAnimations();layer.contents=nil;removeFromSuperview()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard !invalid, bounds.size != lastSize, bounds.width>0,bounds.height>0 else { return }
        lastSize=bounds.size;table.frame=bounds;paper.frame=bounds
        if !paused && canRead { finish(paper.settled,announce:false) }
    }
    override func traitCollectionDidChange(_ old: UITraitCollection?) {
        super.traitCollectionDidChange(old)
        guard !paused,canRead else { return }
        if old?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory || traitCollection.hasDifferentColorAppearance(comparedTo:old) {
            finish(paper.settled,announce:false)
        }
    }
    private func stop() {
        frameLink?.invalidate();frameLink=nil;moving=false;running=false;scheduled=nil;waitFor=nil
    }
    private func clock(_ seconds: Double) {
        start=CACurrentMediaTime();length=max(0.001,seconds)
        let link=CADisplayLink(target:self,selector:#selector(tick(_:)))
        link.preferredFrameRateRange=CAFrameRateRange(minimum:30,maximum:60,preferred:60)
        frameLink=link;link.add(to:.main,forMode:.common)
    }
    @objc private func tick(_ link: CADisplayLink) {
        guard link===frameLink,!paused,window != nil,canRead else { stop();requestCheck?();return }
        let t=CGFloat(max(0,min(1,(link.targetTimestamp-start)/length)))
        if let end=scheduled {
            let q=t*(slope+t*((3-2*slope)+(slope-2)*t))
            paper.position=originPosition+(CGFloat(end)-originPosition)*q
            if t>=1 {
                let next=waitFor
                finish(end,announce:next==nil)
                if let next,next != end { advance(next>end ? 1 : -1) }
                return
            }
        } else if running {
            paper.phase=beganDetail+t*(1-beganDetail);paper.progress[current]=paper.phase
            if t>=1 { stop() }
        }
        paper.setNeedsDisplay()
    }
    func pauseDetails() { stop();paper.position=CGFloat(paper.settled) }
    func finish(_ index: Int,announce: Bool = true) {
        guard canLoadPhotos, paper.pages.indices.contains(index) else { return }
        stop();paper.settled=index;paper.position=CGFloat(index)
        let n=current
        paper.phase=reduced ? 1 : paper.progress[n] ?? 0
        paper.progress[n]=paper.phase
        preparePhotos();rebuild(announce:announce);paper.setNeedsDisplay()
        if stack.isEmpty,!paused,paper.phase<1 {
            running=true;beganDetail=paper.phase
            clock(Double(readTimes[n])*Double(1-beganDetail)/1000)
        }
    }
    // Keep the continuous clock independent of hardware refresh. The app's only Plus
    // decision remains in the presenting controller, outside the display-link loop.
    static func commitDelta(_ delta: CGFloat, speed: CGFloat) -> Int {
        let projected=delta+max(-0.34,min(0.34,speed*0.106))
        guard abs(delta)>0.08,abs(projected)>0.34,projected*delta>0 else { return 0 }
        return delta>0 ? 1 : -1
    }
    private func move(_ index: Int,speed: CGFloat = 0) {
        stop()
        guard canRead else { requestCheck?();return }
        let goal=min(paper.pages.count-1,max(0,index)), distance=CGFloat(goal)-paper.position
        guard !reduced,abs(distance)>0.0002,abs(distance)<=1.005 else { finish(goal);return }
        let edge=Int(min(CGFloat(goal),paper.position)), n=paper.pages[edge]
        let duration=turns.indices.contains(n) ? turns[n] : 495
        let seconds=min(0.71,max(0.082,Double(duration)*pow(Double(abs(distance)),0.67)/1000))
        originPosition=paper.position;scheduled=goal;slope=max(0,min(2.95,speed*CGFloat(seconds)/distance))
        removeButtons();clock(seconds)
    }
    func advance(_ direction: Int) {
        guard canRead,admitAction?()==true,!paused,!moving,stack.isEmpty else { return }
        if let scheduled {
            if CGFloat(direction)*(CGFloat(scheduled)-paper.position)<0 { move(paper.settled) }
            else { waitFor=max(0,min(paper.pages.count-1,scheduled+direction)) }
        } else { move(paper.settled+direction) }
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer===tap,touch.view is UIControl { return false }
        return stack.isEmpty && !paused && canRead
    }
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard canRead,!paused,stack.isEmpty else { return }
        let p=g.location(in:paper),s=paper.factor
        guard s>0 else { return }
        let x=(p.x-paper.origin.x)/s, y=(p.y-paper.origin.y)/s
        if y<20,admitAction?()==true { finish(seek(x));return }
        if y>58 { advance(x<129 ? -1 : 1) }
    }
    private func seek(_ x: CGFloat) -> Int { max(0,min(paper.pages.count-1,Int((x-18)*CGFloat(paper.pages.count)/324))) }
    @objc private func drag(_ g: UIPanGestureRecognizer) {
        guard canRead,!paused,stack.isEmpty,paper.factor>0 else { return }
        let p=g.location(in:paper),dx=g.translation(in:paper),s=paper.factor
        let x=(p.x-paper.origin.x)/s
        switch g.state {
        case .began:
            guard admitAction?()==true else { return }
            stop();moving=true;originPosition=paper.position;desired=paper.position
            seeking=(p.y-dx.y-paper.origin.y)/s<20;removeButtons()
        case .changed,.ended:
            guard moving else { return }
            let lo=CGFloat(max(0,paper.settled-1)),hi=CGFloat(min(paper.pages.count-1,paper.settled+1))
            desired=seeking ? CGFloat(seek(x)) : min(hi,max(lo,originPosition-dx.x/(318*s)))
            if !reduced { paper.position=desired;paper.setNeedsDisplay() }
            if g.state == .ended {
                moving=false
                if seeking { finish(Int(desired));return }
                let speed = -g.velocity(in:paper).x/(318*s)
                let delta=desired-CGFloat(paper.settled)
                move(paper.settled+Self.commitDelta(delta,speed:speed),speed:speed)
            }
        case .cancelled,.failed:
            if moving { if seeking { finish(paper.settled) } else { move(paper.settled) } }
        default: break
        }
    }
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand.inputLeftArrow,UIKeyCommand.inputRightArrow,UIKeyCommand.inputEscape,"m"].map {
            UIKeyCommand(input:$0,modifierFlags:[],action:#selector(key(_:)))
        }
    }
    @objc private func key(_ command: UIKeyCommand) {
        guard canRead,!paused else { return }
        if command.input==UIKeyCommand.inputEscape { _=accessibilityPerformEscape();return }
        guard stack.isEmpty else { return }
        if command.input=="m" { finish(paper.settled,announce:false);open(.contents) }
        else { advance(command.input==UIKeyCommand.inputRightArrow ? 1 : -1) }
    }
    override func accessibilityPerformEscape() -> Bool {
        guard canRead else { return false }
        if !stack.isEmpty { back() } else if moving || scheduled != nil { finish(paper.settled) } else { close?() }
        return true
    }
    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard stack.isEmpty, canRead, direction == .left || direction == .right else { return false }
        let step=direction == .left ? 1 : -1
        guard paper.pages.indices.contains(paper.settled+step) else { return false }
        advance(step);return true
    }
}
