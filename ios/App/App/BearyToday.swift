import UIKit

extension BearyChromeViewController {
    func ensureToday() -> BearyToday {
        if let todayVC { return todayVC }
        let page = BearyToday()
        todayVC = page
        page.write = { [weak self] in self?.didTapCompose() }
        page.settings = { [weak self] in self?.presentSettings() }
        page.read = { [weak self] in self?.gotoEntryImmediately(entry: $0, todaySource: $1) }
        page.quote = { [weak self] in self?.gotoEntry(entryId: $0) }
        page.tag = { [weak self] in self?.presentTagPage(tag: $0) }
        page.timeline = { [weak self] in self?.ensureTimelineVC() }
        addPageVC(page, page: .today)
        return page
    }
}

final class BearyToday: UITableViewController {
    var write: (() -> Void)?
    var settings: (() -> Void)?
    var read: ((Entry, DetailSource) -> Void)?
    var quote: ((String) -> Void)?
    var tag: ((String) -> Void)?
    var timeline: (() -> BearyTimelineViewController?)?
    private var responsePicker = BearyBearResponse.Picker()
    private var lockMenu = BearyDiaryLock.LockMenu()
    private var markObservation: BearyBookmarkStore.Observation?
    private let paper = TodayPaper()
    private let queue = DispatchQueue(label: "beary.today.read", qos: .userInitiated)
    private var rows = [Entry]()
    private var batchSelect: BearyBatchSelectController?
    private var valid: (() -> Bool)?
    private var generation = 0
    private var selected = false
    private var departing = false
    // A page visit owns one arrangement. Reuse, refresh and returning from
    // selection never roll new positions under the reader's finger.
    private var paperSalt = UInt32.random(in: 0...UInt32.max)
    private var arrangements = [String: Int]()

    private func arrangement(for id: String, row: Int) -> Int {
        if let known = arrangements[id] { return known }
        let hash = id.utf8.reduce(paperSalt) { ($0 &* 16777619) ^ UInt32($1) }
        let side = (row + Int(paperSalt & 1)) % 2
        let value = Int(hash % 6) * 2 + side
        arrangements[id] = value
        return value
    }

    private func resetArrangement() {
        arrangements.removeAll(keepingCapacity: false)
        paperSalt = UInt32.random(in: 0...UInt32.max)
    }
    private var foreground = true
    private var pending = false
    private var firstPaperPending = false
    private struct EmptyOrigin {
        let frame: CGRect
        let window: ObjectIdentifier
        let viewport: CGSize
        let offset: CGFloat
    }
    private var firstPaperOrigin: EmptyOrigin?
    private struct EmptyComposeReturn {
        let token: UUID
        let owner: BearyBookmarkProjection.Owner
        let day: String
        let clear: BearyLocalClearDurableState.LocalMutationTicket
        let origin: EmptyOrigin
        let sheetActive: () -> Bool
        var sheetClosed = false
        var entryID: String?
        var projectedEntryID: String?
        var projectionCurrent: (() -> Bool)?
    }
    private var emptyCompose: EmptyComposeReturn?

    private var currentEmptyCompose: EmptyComposeReturn? {
        guard let intent = emptyCompose, selected, foreground, !BearyAppLockManager.shared.isLocked,
              intent.owner == lastOwner, intent.owner == BearyBookmarkStore.currentOwner(),
              intent.day == lastDay, intent.day == BearyBeijingDay.dayKey(for: Date(), calendar: BearyBeijingDay.deviceCalendar),
              BearyLocalClearDurableState.acceptsLocalMutation(intent.clear) else { return nil }
        return intent
    }

    // Bind the visual receipt to the actual composer before it is presented.
    // A sync notification by itself can never identify a completed write.
    func beginFirstComposeReturn(token: UUID, sheetActive: @escaping () -> Bool) {
        cancelEmptyReturn()
        guard selected, foreground, rows.isEmpty, paper.isConfirmedEmpty, valid?() == true,
              batchSelect?.isActive != true, !BearyAppLockManager.shared.isLocked,
              let owner = lastOwner, owner == BearyBookmarkStore.currentOwner(),
              let day = lastDay, day == BearyBeijingDay.dayKey(for: Date(), calendar: BearyBeijingDay.deviceCalendar),
              let clear = BearyLocalClearDurableState.captureLocalMutation(),
              let origin = captureEmptyOrigin() else { return }
        emptyCompose = EmptyComposeReturn(token: token, owner: owner, day: day, clear: clear, origin: origin, sheetActive: sheetActive)
    }

    func composePaperFrame(token: UUID, window: UIWindow, published: Bool) -> CGRect? {
        guard let intent = currentEmptyCompose, intent.token == token, !intent.sheetClosed,
              rows.isEmpty, batchSelect?.isActive != true,
              tableView.window === window, ObjectIdentifier(window) == intent.origin.window,
              window.windowScene?.activationState == .foregroundActive,
              !UIAccessibility.isReduceMotionEnabled, !UIAccessibility.isVoiceOverRunning,
              !tableView.isDragging, !tableView.isDecelerating,
              tableView.bounds.size == intent.origin.viewport,
              abs(tableView.contentOffset.y - intent.origin.offset) <= 1,
              !paper.write.isHidden, paper.write.window === window else { return nil }
        if published {
            guard let id = intent.entryID, id == intent.projectedEntryID,
                  intent.projectionCurrent?() == true, paper.isHoldingEmptyAppearance,
                  let held = currentEmptyOrigin(), held.frame == intent.origin.frame else { return nil }
        } else {
            guard intent.entryID == nil, valid?() == true, paper.isConfirmedEmpty,
                  let live = captureEmptyOrigin(), live.frame == intent.origin.frame else { return nil }
        }
        return intent.origin.frame
    }

    func firstComposePublished(token: UUID, entryID: String) {
        guard let intent = currentEmptyCompose, intent.token == token, !entryID.isEmpty else { return }
        emptyCompose?.entryID = entryID
    }

    func firstComposeSheetClosed(token: UUID, handedOff: Bool) {
        guard let intent = currentEmptyCompose, intent.token == token else { return }
        if handedOff { emptyCompose?.sheetClosed = true }
        else { cancelEmptyReturn() }
        // A pre-dismissal projection may have completed behind the sheet.
        // Re-read on this real terminal event, rather than retaining row copies.
        refreshAfterWriting()
    }

    func retireFirstComposeReturn(token: UUID) {
        guard emptyCompose?.token == token else { return }
        cancelEmptyReturn()
        refreshAfterWriting()
    }

    private func captureEmptyOrigin() -> EmptyOrigin? {
        guard !UIAccessibility.isReduceMotionEnabled, !UIAccessibility.isVoiceOverRunning,
              !tableView.isDragging, !tableView.isDecelerating,
              let window = tableView.window, let frame = paper.confirmedEmptyFrameInWindow(),
              tableView.convert(tableView.bounds, to: nil).contains(frame) else { return nil }
        return EmptyOrigin(frame: frame, window: ObjectIdentifier(window),
                           viewport: tableView.bounds.size, offset: tableView.contentOffset.y)
    }

    private func currentEmptyOrigin() -> EmptyOrigin? {
        guard let origin = firstPaperOrigin, let window = tableView.window,
              ObjectIdentifier(window) == origin.window, tableView.bounds.size == origin.viewport,
              abs(tableView.contentOffset.y - origin.offset) <= 1,
              !tableView.isDragging, !tableView.isDecelerating else { return nil }
        return origin
    }

    private func cancelEmptyReturn() {
        emptyCompose = nil
        firstPaperPending = false
        firstPaperOrigin = nil
        if paper.isHoldingEmptyAppearance {
            paper.showEntries(nil)
            fit()
        }
    }
    private var lastWidth: CGFloat = 0
    private var lastViewportHeight: CGFloat = 0
    private var lastDay: String?
    private var lastOwner: BearyBookmarkProjection.Owner?
    private var anchor: (String, CGFloat)?
    private var offset: CGFloat?

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = BearyColors.bg
        tableView.separatorStyle = .none
        tableView.estimatedRowHeight = 220
        tableView.rowHeight = UITableView.automaticDimension
        tableView.contentInset.bottom = BearyPhoneDock.button + BearySpace.xxxl + BearySpace.xxl
        tableView.register(BearyTimelineCell.self, forCellReuseIdentifier: BearyTimelineCell.reuseIdentifier)
        paper.write.addAction(UIAction { [weak self] _ in self?.write?() }, for: .touchUpInside)
        paper.profile.addAction(UIAction { [weak self] _ in self?.settings?() }, for: .touchUpInside)
        tableView.tableHeaderView = paper
        let controller = BearyBatchOperations.makeController(
            host: self, actions: BearyBatchOperations.standardActions(), allowsSelectAll: true,
            entries: { [weak self] in
                guard let self, self.valid?() == true else { return [] }
                return self.rows.filter { $0.canJoinPaperSelection }
            }, visibleRows: { [weak self] in
                guard let self, self.valid?() == true else { return [] }
                return BearyBatchOperations.tableVisibleRows(tableView: self.tableView, hostView: self.view) { path in
                    guard let row = self.batchSelect?.paperSourcePath(path)?.row,
                          self.rows.indices.contains(row), self.rows[row].canJoinPaperSelection else { return nil }
                    return self.rows[row].id
                }
            }, reload: { [weak self] in self?.refreshAfterWriting() })
        batchSelect = controller
        controller.installPapers(in: tableView) { [weak self] in [self?.rows ?? []] }
        controller.installEntryGesture()
        markObservation = BearyBookmarkStore.Observation { [weak self] projection in
            guard let self else { return }
            for case let cell as BearyTimelineCell in self.tableView.visibleCells {
                cell.refreshBookmarkProjection(projection)
            }
        }
        for notification in [UIAccessibility.reduceMotionStatusDidChangeNotification,
                             UIAccessibility.voiceOverStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: notification, object: nil)
        }
        paper.onWindowChange = { [weak self] in
            self?.retirePortrait()
            self?.refreshPortrait()
        }
        for name in [BearyAppLockManager.privateReadsRetired, BearyAppLockManager.privateReadsActivated,
                     BearyAppLockManager.didInstallLock] {
            NotificationCenter.default.addObserver(self, selector: #selector(change(_:)), name: name,
                                                   object: BearyAppLockManager.shared)
        }
        let names: [Notification.Name] = [
            .bearyUserDidChange, BearyProfileAssetsStore.changedName,
            BearyAPI.authEpochDidChange, // local-first: allow Observe local session invalidation only, no request.
            .bearyLocalEntriesDidChange,
            .bearyPeoplePrivacySourcesDidChange, BearyLocalClearDurableState.didBeginNotification,
            .bearyLocalDataDidClear, BearyDiaryLock.revealClearedNotification,
            UIApplication.willResignActiveNotification, UIApplication.didBecomeActiveNotification,
            UIApplication.significantTimeChangeNotification, .NSCalendarDayChanged,
            .NSSystemTimeZoneDidChange, BearyImageLayout.didChangeNotification,
            UIContentSizeCategory.didChangeNotification
        ]
        for name in names {
            NotificationCenter.default.addObserver(self, selector: #selector(change(_:)), name: name, object: nil)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let viewportHeight = view.window?.bounds.height ?? tableView.bounds.height
        if lastWidth != tableView.bounds.width || lastViewportHeight != viewportHeight {
            if parkedGeometry != nil { withdraw() }
            if departing { leave() }
            emptyCompose = nil
            firstPaperPending = false
            firstPaperOrigin = nil
            if paper.isHoldingEmptyAppearance { paper.showEntries(nil) }
            stopArrival()
            fit()
        }
    }

    private lazy var arrival = PaperArrival(tableView)
    private lazy var firstWrite = TodayFirstWriteArrival(tableView)
    var sharedDate: TimelineInkNumber { paper.date }
    @objc private func reduceMotionChanged() {
        cancelEmptyReturn()
        stopArrival()
    }

    @objc private func stopArrival() {
        firstPaperOrigin = nil
        firstWrite.cancelFirstWrite()
        arrival.stop()
        for case let cell as BearyTimelineCell in tableView.visibleCells { cell.stopPaperPin() }
    }
    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        firstWrite.clearFirstWritten(cell)
        batchSelect?.installAccessibilityEntry(on: cell, entryID: (cell as? BearyTimelineCell)?.displayedEntryId)
        if batchSelect?.isActive != true { arrival.begin(cell) }
    }
    override func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        firstWrite.clearFirstWritten(cell)
        arrival.end(cell)
    }
    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if selected && foreground && batchSelect?.isActive != true { arrival.beginDrag() }
    }
    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { arrival.endDrag() }
    }
    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { arrival.endDrag() }
    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateSceneVisibility()
        if scrollView.isDragging || scrollView.isDecelerating {
            cancelEmptyReturn()
            firstWrite.cancelFirstWrite()
        }
        if selected && foreground && batchSelect?.isActive != true { arrival.scroll(scrollView) }
    }

    private func fit() {
        let width = tableView.bounds.width
        guard width > 0 else { return }
        lastWidth = width
        lastViewportHeight = view.window?.bounds.height ?? tableView.bounds.height
        paper.setViewportHeight(lastViewportHeight)
        let size = paper.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        if paper.frame.size != size {
            paper.frame.size = size
            tableView.tableHeaderView = paper
        }
        updateSceneVisibility()
    }

    // The sheet lifetime is not the lifetime of a draft or of the keyboard.
    private var landscapeSheet: UUID?

    func writingSheetBegan(token: UUID) {
        landscapeSheet = token
        paper.holdScenery()
    }

    func writingSheetClosed(token: UUID) {
        guard landscapeSheet == token else { return }
        landscapeSheet = nil
        paper.releaseScenery(animated: selected && foreground && !BearyAppLockManager.shared.isLocked)
    }

    private func updateSceneVisibility() {
        paper.setSceneVisible(selected && !departing && foreground && !BearyAppLockManager.shared.isLocked
            && tableView.bounds.intersects(paper.frame))
    }

    func enter() {
        if departing { leave() }
        if !selected { resetArrangement() }
        selected = true
        tableView.scrollsToTop = true
        foreground = UIApplication.shared.applicationState == .active
        paper.place()
        updateSceneVisibility()
        refresh()
    }

    // Only the active phone crossfade may keep already authorized rows on
    // screen briefly. No background read can publish during this visual hold.
    func beginTabDeparture() {
        guard selected, foreground, valid?() == true,
              !BearyAppLockManager.shared.isLocked, batchSelect?.isActive != true else {
            leave()
            return
        }
        departing = true
        readEpoch &+= 1
        paper.setSceneVisible(false)
        tableView.scrollsToTop = false
        stopArrival()
        responsePicker.leave()
        lockMenu.leave()
        // Private portrait permits are not the journal row proof.
        retirePortrait()
    }

    func checkTabDeparture() {
        guard departing else { return }
        if valid?() != true || !foreground || BearyAppLockManager.shared.isLocked {
            leave()
        }
    }

    func finishTabDeparture() {
        if departing { leave() }
    }

    func leave() {
        let geometry = captureVisibilityGeometry() ?? parkedGeometry
        departing = false
        batchSelect?.leavePapers()
        selected = false
        paper.setSceneVisible(false)
        tableView.scrollsToTop = false
        withdraw()
        parkedGeometry = geometry
    }

    @objc private nonisolated func change(_ notification: Notification) {
        let name = notification.name
        if Thread.isMainThread {
            MainActor.assumeIsolated { receive(name) }
        } else {
            DispatchQueue.main.async { [weak self] in self?.receive(name) }
        }
    }

    func refreshAfterWriting() {
        receive(.bearyLocalEntriesDidChange)
    }

    private var portraitRevision = 0

    func refreshProfilePresentation() {
        guard selected, foreground, !departing else { return }
        refreshPortrait()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshProfilePresentation()
    }

    private func retirePortrait() {
        portraitRevision &+= 1
        paper.showPortrait(nil)
        paper.showNickname(nil)
    }

    // A new permit never replaces the permit captured by an earlier request.
    private func refreshPortrait() {
        let session = SessionManager.shared
        let manager = BearyAppLockManager.shared
        guard selected, foreground, !departing, !manager.isLocked, let window = paper.window,
              let account = session.handoffLocalOwner(),
              let ticket = BearyLocalClearDurableState.captureLocalMutation() else {
            retirePortrait()
            return
        }
        let owner = BearyAppLockOwner(id: account, generation: session.currentSessionGeneration)
        let epoch = session.currentAuthEpoch
        guard let permit = manager.capturePrivateRead(on: window, owner: owner), permit.isCurrent else {
            retirePortrait()
            return
        }
        portraitRevision &+= 1
        // Match the local Settings header, without ever consulting a credential profile.
        let nickname = session.isConfirmedLocalGuest ? BearyLocalDisplayName.value : session.localPresentationUser?.settingsDisplayName
        guard permit.isCurrent, session.handoffLocalOwner() == account,
              session.currentSessionGeneration == owner.generation, session.currentAuthEpoch == epoch,
              BearyLocalClearDurableState.acceptsLocalMutation(ticket) else {
            retirePortrait()
            return
        }
        paper.showNickname(nickname)
        let asset = BearyCrayonPortraits.presentationName(accountId: account)
        let revision = portraitRevision
        if !paper.isShowingPortrait(asset) { paper.showPortrait(nil) }
        BearyCrayonPortraits.load(asset, points: 44, scale: window.screen.scale) { [weak self, weak window] image in
            guard let self, self.portraitRevision == revision else { return }
            guard let window, self.paper.window === window, self.selected, self.foreground,
                  permit.isCurrent, !manager.isLocked,
                  session.currentSessionGeneration == owner.generation, session.currentAuthEpoch == epoch,
                  session.handoffLocalOwner() == account,
                  BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                  manager.capturePrivateRead(on: window, owner: owner) != nil,
                  BearyCrayonPortraits.presentationName(accountId: account) == asset,
                  permit.isCurrent else {
                self.retirePortrait()
                return
            }
            if let image { self.paper.showPortrait(asset, image: image) }
            else { self.paper.showPortrait(nil) }
        }
    }

    private func receive(_ name: Notification.Name) {
        let visibilityEvent = name == UIApplication.willResignActiveNotification
            || name == UIApplication.didBecomeActiveNotification
            || name == BearyAppLockManager.privateReadsRetired
            || name == BearyAppLockManager.privateReadsActivated
            || name == BearyProfileAssetsStore.changedName
        if !visibilityEvent || BearyAppLockSettings.isEnabled || BearyAppLockManager.shared.isLocked {
            rowGeometryCurrent = nil
            if parkedGeometry != nil {
                if selected { withdraw() } else { parkedGeometry = nil }
            }
        }
        if name == BearyAppLockManager.didInstallLock { return }
        if name == BearyAppLockManager.privateReadsRetired, let geometry = parkedGeometry,
           !shells.isEmpty || paper.isHoldingEmptyAppearance {
            // Never leave parked geometry in the view hierarchy after a permit retires.
            withdraw()
            parkedGeometry = geometry
            parkedReadRetired = true
        }
        if departing {
            // All ordinary invalidation notifications must retire the
            // departing projection immediately, including lock and focus.
            leave()
            return
        }
        guard selected else { return }
        firstWrite.cancelFirstWrite()
        if name == BearyAppLockManager.privateReadsRetired {
            cancelEmptyReturn()
            stopArrival()
            paper.dismissPostcard()
            retirePortrait()
            return
        }
        if name == BearyAppLockManager.privateReadsActivated {
            retirePortrait()
            refreshPortrait()
            if parkedGeometry != nil, foreground {
                if parkedReadRetired { refresh() } else { restoreVisibilityGeometry() }
            }
            return
        }
        if name == BearyProfileAssetsStore.changedName {
            refreshPortrait()
            return
        }
        if name == .bearyUserDidChange || name == .bearyLocalDataDidClear ||
            name == BearyLocalClearDurableState.didBeginNotification || name == .NSCalendarDayChanged ||
            name == BearyAPI.authEpochDidChange { // local-first: allow Observe local auth invalidation only.
            batchSelect?.leavePapers()
        }
        if name == UIApplication.willResignActiveNotification {
            let geometry = captureVisibilityGeometry() ?? parkedGeometry
            foreground = false
            updateSceneVisibility()
            withdraw()
            parkedGeometry = geometry
            return
        }
        if name == UIApplication.didBecomeActiveNotification {
            foreground = true
            paper.update(Date(), animateScene: false)
        }
        updateSceneVisibility()
        if name == UIApplication.didBecomeActiveNotification, valid?() == true {
            refreshPortrait()
            return
        }
        if name == UIApplication.didBecomeActiveNotification, parkedGeometry != nil {
            refresh()
            return
        }
        let ordinary = (name == .bearyLocalEntriesDidChange || name == .bearyPeoplePrivacySourcesDidChange)
            && foreground && lastOwner == BearyBookmarkStore.currentOwner()
            && !BearyAppLockManager.shared.isLocked
            && lastDay == BearyBeijingDay.dayKey(for: Date(), calendar: BearyBeijingDay.deviceCalendar)
        // The preview replaces the confirmed empty paper with the first
        // committed entry. Capture only the state, never previously drawn pixels.
        let observed = ordinary ? currentEmptyCompose : nil
        let intent = observed.flatMap { $0.sheetClosed || $0.sheetActive() ? $0 : nil }
        if observed != nil && intent == nil { emptyCompose = nil }
        let revealFirst = intent != nil && rows.isEmpty &&
            (firstPaperPending || paper.isConfirmedEmpty || paper.isHoldingEmptyAppearance)
        let emptyOrigin = revealFirst ? intent?.origin : nil
        if !ordinary { emptyCompose = nil }
        if ordinary && valid?() == true {
            readEpoch += 1
        } else {
            withdraw(keepingShell: ordinary && (revealFirst || name == .bearyLocalEntriesDidChange || pinScope?() == true))
        }
        firstPaperPending = revealFirst
        firstPaperOrigin = emptyOrigin
        if revealFirst { paper.holdEmptyAppearance() }
        else if paper.isHoldingEmptyAppearance { cancelEmptyReturn() }
        guard foreground, !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            self?.pending = false
            self?.refresh()
        }
    }

    private weak var paperMenu: UIViewController?

    private var pinIntent: BearyEntrySyncStore.PaperPinReceipt?
    private var pinReady: BearyEntrySyncStore.PaperPinReceipt?
    private var pinScope: (() -> Bool)?
    private var shells: [CGFloat] = []
    private var readEpoch = 0

    private struct ParkedGeometry {
        let window: ObjectIdentifier
        let viewport: CGSize
        let heights: [CGFloat]
        let empty: Bool
        let current: () -> Bool
    }
    private var parkedGeometry: ParkedGeometry?
    private var rowGeometryCurrent: (() -> Bool)?
    private var parkedReadRetired = false

    private func captureVisibilityGeometry() -> ParkedGeometry? {
        guard !BearyAppLockSettings.isEnabled, !BearyAppLockManager.shared.isLocked,
              valid?() == true, let current = rowGeometryCurrent, current(),
              batchSelect?.isActive != true, emptyCompose == nil,
              let window = tableView.window else { return nil }
        let heights = rows.indices.map { tableView.rectForRow(at: IndexPath(row: $0, section: 0)).height }
        guard !heights.isEmpty || paper.isConfirmedEmpty else { return nil }
        return ParkedGeometry(window: ObjectIdentifier(window), viewport: tableView.bounds.size, heights: heights,
                              empty: paper.isConfirmedEmpty, current: current)
    }

    private func restoreVisibilityGeometry() {
        guard let geometry = parkedGeometry else { return }
        guard !BearyAppLockSettings.isEnabled, !BearyAppLockManager.shared.isLocked,
              geometry.current(), let window = tableView.window,
              ObjectIdentifier(window) == geometry.window,
              tableView.bounds.size == geometry.viewport else {
            parkedGeometry = nil
            if !shells.isEmpty || paper.isHoldingEmptyAppearance { withdraw() }
            return
        }
        guard selected, foreground, !departing, rows.isEmpty,
              valid?() != true, shells.isEmpty, !paper.isHoldingEmptyAppearance else { return }
        let session = SessionManager.shared
        guard let account = session.handoffLocalOwner(),
              let permit = BearyAppLockManager.shared.capturePrivateRead(on: window,
                  owner: BearyAppLockOwner(id: account, generation: session.currentSessionGeneration)),
              permit.isCurrent, geometry.current() else { return }
        shells = geometry.heights
        if geometry.empty { paper.holdEmptyAppearance() }
        tableView.reloadData()
        fit()
        tableView.layoutIfNeeded()
        if let offset {
            let top = -tableView.adjustedContentInset.top
            let bottom = max(top, tableView.contentSize.height - tableView.bounds.height + tableView.adjustedContentInset.bottom)
            tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: min(bottom, max(top, offset))), animated: false)
        }
        guard permit.isCurrent, geometry.current() else { withdraw(); return }
    }

    private func clearPin() {
        pinIntent = nil
        pinReady = nil
        pinScope = nil
    }

    func acceptPin(_ receipt: BearyEntrySyncStore.PaperPinReceipt) {
        guard selected, foreground, pinIntent == receipt, pinScope?() == true else { return }
        pinReady = receipt
        refreshAfterWriting()
    }

    private func settlePin(complete: Bool) {
        guard let receipt = pinReady else { return }
        defer { clearPin() }
        tableView.layoutIfNeeded()
        guard complete, selected, foreground, pinScope?() == true,
              let index = rows.firstIndex(where: { $0.id == receipt.id }),
              receipt.accepts(owner: BearyBookmarkStore.currentOwner(), version: pinIntent?.version,
                              entry: rows[index], authorized: valid?() == true) else { return }
        let path = IndexPath(row: index, section: 0)
        guard let cell = tableView.cellForRow(at: path) as? BearyTimelineCell,
              tableView.indexPathsForVisibleRows?.contains(path) == true,
              tableView.indexPath(for: cell) == path else { return }
        cell.playCommittedPin(receipt)
    }

    private func withdraw(keepingShell: Bool = false) {
        parkedGeometry = nil
        rowGeometryCurrent = nil
        parkedReadRetired = false
        if !keepingShell { emptyCompose = nil }
        firstPaperPending = false
        firstPaperOrigin = nil
        retirePortrait()
        readEpoch += 1
        if !keepingShell {
            clearPin()
            shells.removeAll()
        } else if !rows.isEmpty {
            // Only geometry survives an expired row proof. Never snapshot pixels.
            shells = rows.indices.map { tableView.rectForRow(at: IndexPath(row: $0, section: 0)).height }
        }
        if let paperMenu, presentedViewController === paperMenu { paperMenu.dismiss(animated: false) }
        paperMenu = nil
        stopArrival()
        generation += 1
        if !rows.isEmpty {
            offset = tableView.contentOffset.y
            anchor = tableView.indexPathsForVisibleRows?.sorted().first.flatMap { path in
                guard let row = batchSelect?.paperSourcePath(path)?.row, rows.indices.contains(row), let id = rows[row].id else { return nil }
                return (id, tableView.rectForRow(at: path).minY - tableView.contentOffset.y)
            }
        }
        responsePicker.leave()
        lockMenu.leave()
        batchSelect?.waitForPaperSource(true)
        valid = nil
        rows.removeAll()
        tableView.visibleCells.forEach { $0.isHidden = true; $0.accessibilityElementsHidden = true }
        tableView.reloadData()
        if !keepingShell { paper.showEntries(nil) }
    }

    private func refresh() {
        guard selected, foreground, !departing else { return }
        parkedReadRetired = false
        refreshPortrait()
        let now = Date()
        let day = BearyBeijingDay.dayKey(for: now, calendar: BearyBeijingDay.deviceCalendar)
        let owner = BearyBookmarkStore.currentOwner()
        if lastOwner != owner || lastDay != day {
            if parkedGeometry != nil { withdraw() }
            resetArrangement()
            cancelEmptyReturn()
            batchSelect?.leavePapers()
            anchor = nil
            offset = nil
            if paper.isReadingPostcard && lastOwner == owner {
                paper.onPostcardDayChange = { [weak self] in
                    guard let self, self.selected, self.foreground else { return }
                    self.fit()
                    self.tableView.contentOffset.y = -self.tableView.adjustedContentInset.top
                }
            } else {
                paper.dismissPostcard()
                tableView.contentOffset.y = -tableView.adjustedContentInset.top
            }
        }
        responsePicker = responsePicker.bound(to: owner)
        lockMenu = lockMenu.bound(to: owner)
        lastOwner = owner
        lastDay = day
        restoreVisibilityGeometry()
        if rows.isEmpty && shells.isEmpty && !firstPaperPending && !paper.isHoldingEmptyAppearance {
            paper.showEntries(nil)
        }
        paper.update(now)
        fit()
        guard let day, let ticket = BearyLocalClearDurableState.captureLocalMutation(),
              let proof = BearyEntrySyncStore.RowSnapshot.capture() else {
            if parkedGeometry != nil { withdraw() }
            else if !shells.isEmpty && pinReady != nil { withdraw() }
            else if firstPaperPending { cancelEmptyReturn() }
            return
        }
        readEpoch += 1
        let epoch = readEpoch
        let run = generation + 1
        let account = BearyBookmarkStore.accountId
        let sourceCurrent: () -> Bool = {
            BearyBookmarkStore.currentOwner() == owner && proof.current() &&
                BearyLocalClearDurableState.acceptsLocalMutation(ticket) &&
                BearyBeijingDay.dayKey(for: Date(), calendar: BearyBeijingDay.deviceCalendar) == day
        }
        let current: () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.generation == run && self.selected && self.foreground && sourceCurrent()
        }
        queue.async { [weak self] in
            guard let source = BearyTagStats.strictProjection(accountId: account, proof: proof) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.readEpoch == epoch else { return }
                    guard proof.current() else {
                        if self.parkedGeometry != nil { self.withdraw(); return }
                        if self.firstPaperPending { self.cancelEmptyReturn() }
                        return
                    }
                    self.withdraw()
                }
                return
            }
            // Reuse valid writing calendars for this read only. Invalid imported
            // identifiers take the existing fallback without growing the cache.
            var calendars: [String: Calendar] = [:]
            let entries = source.entries.filter { entry in
                guard entry.isContentExposable, !entry.isDeviceOnly, entry.id?.isEmpty == false, let stamp = entry.createdAt else { return false }
                let zone = entry.tzName ?? "Asia/Shanghai"
                let calendar: Calendar
                if let cached = calendars[zone] {
                    calendar = cached
                } else if let validZone = TimeZone(identifier: zone) {
                    calendar = BearyBeijingDay.calendar(timeZone: validZone)
                    calendars[zone] = calendar
                } else if let fallback = calendars["Asia/Shanghai"] {
                    calendar = fallback
                } else {
                    // The existing nil/invalid zone fallback is identical.
                    // Reuse it under the known canonical key, not the bad input.
                    calendar = BearyBeijingDay.calendar(tzName: nil)
                    calendars["Asia/Shanghai"] = calendar
                }
                return BearyBeijingDay.dayKey(for: Date(millisecondsSince1970: stamp), calendar: calendar) == day
            }.sorted { lhs, rhs in
                if lhs.createdAt == rhs.createdAt { return (lhs.id ?? "") < (rhs.id ?? "") }
                return (lhs.createdAt ?? 0) < (rhs.createdAt ?? 0)
            }
            DispatchQueue.main.async {
                guard let self, self.readEpoch == epoch else { return }
                self.generation = run
                guard current(), !BearyAppLockManager.shared.isLocked else { self.withdraw(); return }
                if !self.rows.isEmpty {
                    self.offset = self.tableView.contentOffset.y
                    if let path = self.tableView.indexPathsForVisibleRows?.sorted().first,
                       let row = self.batchSelect?.paperSourcePath(path)?.row,
                       self.rows.indices.contains(row), let id = self.rows[row].id {
                        self.anchor = (id, self.tableView.rectForRow(at: path).minY - self.tableView.contentOffset.y)
                    }
                }
                let observed = self.currentEmptyCompose
                let intent = observed.flatMap { $0.sheetClosed || $0.sheetActive() ? $0 : nil }
                if observed != nil && intent == nil { self.emptyCompose = nil }
                // The composer still owns the screen. Never consume the empty
                // paper or animate behind its sheet. The real sheet-close
                // callback requests another guarded projection; retain no rows.
                if let intent, !intent.sheetClosed, self.rows.isEmpty {
                    self.emptyCompose?.projectedEntryID = source.complete && entries.count == 1 ? entries.first?.id : nil
                    self.emptyCompose?.projectionCurrent = current
                    self.valid = nil
                    self.firstPaperPending = true
                    self.firstPaperOrigin = intent.origin
                    self.paper.holdEmptyAppearance()
                    self.fit()
                    return
                }
                let exactFirst = source.complete && entries.count == 1 &&
                    intent?.sheetClosed == true && intent?.entryID != nil &&
                    entries.first?.id == intent?.entryID && self.rows.isEmpty
                let emptyOrigin = exactFirst ? self.currentEmptyOrigin() : nil
                // If a different/concurrent entry reached Today first, or
                // there was no complete projection, do not fly a later entry
                // from a stale paper. An empty complete read can still await
                // the bound job's eventual receipt without blocking writing.
                if !entries.isEmpty || !source.complete { self.emptyCompose = nil }
                self.parkedGeometry = nil
                self.rowGeometryCurrent = source.complete ? sourceCurrent : nil
                self.shells.removeAll()
                self.valid = current
                self.rows = entries
                self.batchSelect?.waitForPaperSource(false)
                self.paper.showEntries(entries.isEmpty ? (source.complete ? false : nil) : true)
                self.fit()
                self.tableView.reloadData()
                if let offset = self.offset {
                    self.tableView.layoutIfNeeded()
                    let bottom = self.tableView.contentSize.height - self.tableView.bounds.height + self.tableView.adjustedContentInset.bottom
                    var target = offset
                    if let (id, inset) = self.anchor, let index = entries.firstIndex(where: { $0.id == id }),
                       let path = self.batchSelect?.paperDisplayPath(for: IndexPath(row: index, section: 0)) {
                        target = self.tableView.rectForRow(at: path).minY - inset
                    }
                    self.anchor = nil
                    self.tableView.contentOffset.y = max(-self.tableView.adjustedContentInset.top, min(bottom, target))
                    self.offset = nil
                }
                self.firstPaperPending = false
                self.firstPaperOrigin = nil
                if let emptyOrigin, self.batchSelect?.isActive != true, self.valid?() == true,
                   self.selected, self.foreground, !BearyAppLockManager.shared.isLocked,
                   !self.tableView.isDragging, !self.tableView.isDecelerating,
                   let window = self.tableView.window, ObjectIdentifier(window) == emptyOrigin.window,
                   self.tableView.bounds.size == emptyOrigin.viewport {
                    self.tableView.layoutIfNeeded()
                    let top = -self.tableView.adjustedContentInset.top
                    let bottom = max(top, self.tableView.contentSize.height - self.tableView.bounds.height
                                     + self.tableView.adjustedContentInset.bottom)
                    // Header collapse must not pull an anchored first paper
                    // away from the reader while the local projection settles.
                    let target = min(bottom, max(top, emptyOrigin.offset))
                    if abs(self.tableView.contentOffset.y - target) > 1 {
                        self.tableView.setContentOffset(CGPoint(x: self.tableView.contentOffset.x, y: target), animated: false)
                        self.tableView.layoutIfNeeded()
                    }
                    let first = IndexPath(row: 0, section: 0)
                    if let cell = self.tableView.cellForRow(at: first) as? BearyTimelineCell,
                       let entry = entries.first, let id = entry.id, cell.displayedEntryId == id,
                       entry.isContentExposable, !entry.isDeviceOnly,
                       !cell.isLockFoamActive, self.tableView.indexPath(for: cell) == first,
                       self.valid?() == true {
                        self.firstWrite.firstWritten(cell, from: emptyOrigin.frame)
                    }
                }
                self.settlePin(complete: source.complete)
            }
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shells.isEmpty ? rows.count : shells.count }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        if shells.indices.contains(indexPath.row) { return shells[indexPath.row] }
        return batchSelect?.paperHeight(indexPath) ?? UITableView.automaticDimension
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if shells.indices.contains(indexPath.row) {
            let shell = UITableViewCell()
            shell.backgroundColor = .clear
            shell.isUserInteractionEnabled = false
            shell.accessibilityElementsHidden = true
            BearyPaperFace.install(in: shell.contentView, id: nil)
            return shell
        }
        guard let valid, valid(), let source = batchSelect?.paperSourcePath(indexPath),
              rows.indices.contains(source.row) else { return UITableViewCell() }
        let entry = rows[source.row]
        if let face = batchSelect?.paperCell(tableView, indexPath, entry: entry, owner: lastOwner, usesPlainPaperFallback: true) { return face }
        guard let cell = tableView.dequeueReusableCell(withIdentifier: BearyTimelineCell.reuseIdentifier,
                                                      for: indexPath) as? BearyTimelineCell else { return UITableViewCell() }
        cell.isHidden = false
        cell.accessibilityElementsHidden = false
        cell.prepareTodaySheet(usesPlainPaperFallback: true)
        cell.reservePaperCheck = batchSelect?.isActive == true && entry.canJoinPaperSelection
        if batchSelect?.isActive != true, let id = entry.id {
            cell.setTodayArrangement(arrangement(for: id, row: source.row))
        } else {
            cell.setTodayArrangement(nil)
        }
        cell.configure(entry: entry, paper: true, footerSourceOwner: lastOwner)
        let binding = cell.lockBlurView.bindingGeneration
        let current: () -> Bool = { [weak self, weak cell] in
            guard let self, let cell, valid(), !BearyAppLockManager.shared.isLocked,
                  self.batchSelect?.isActive != true, self.shells.isEmpty,
                  entry.isContentExposable, !cell.isLockFoamActive,
                  cell.lockBlurView.bindingGeneration == binding,
                  self.tableView.cellForRow(at: indexPath) === cell,
                  self.rows.indices.contains(indexPath.row) else { return false }
            return BearyEntrySyncStore.sameDisplayedRow(self.rows[indexPath.row], entry)
        }
        cell.onQuoteEntry = { [weak self] id in if current() { self?.firstWrite.cancelFirstWrite(); self?.quote?(id) } }
        cell.onTagTapped = { [weak self] tag in if current() { self?.firstWrite.cancelFirstWrite(); self?.tag?(tag) } }
        cell.onMoreEntry = { [weak self, weak cell] source, _ in
            guard let self, current(), let cell, cell.lockBlurView.consumeMenuPress() == true,
                  BearyEntrySyncStore.sameDisplayedRow(source, entry) else { return }
            self.firstWrite.cancelFirstWrite()
            self.more(entry, cell: cell, current: current)
        }
        cell.responsePicker = responsePicker
        cell.onResponseTapped = { [weak self] intent in
            guard let self, current(), intent.matches(entry), self.presentedViewController == nil else { return }
            self.firstWrite.cancelFirstWrite()
            self.responsePicker.present(intent, from: self, matches: {
                current() && intent.matches(entry)
            }, apply: { [weak self] _ in self?.refreshAfterWriting() })
        }
        cell.onTapImages = { [weak self, weak cell] keys, index, frame, thumbnail, radius in
            guard current(), let cell else { return }
            self?.firstWrite.cancelFirstWrite()
            BearyDiaryLock.openAfterVerification(entry: entry, sourceView: cell.lockBlurView) { [weak self, weak cell] in
                guard current(), let cell else { return }
                self?.presentTimelineImageViewer(entry: entry, cell: cell, keys: keys, index: index,
                                                 originFrame: frame, thumbnail: thumbnail, originCornerRadius: radius)
            }
        }
        return cell
    }

    private func more(_ entry: Entry, cell: BearyTimelineCell, current: @escaping () -> Bool) {
        guard presentedViewController == nil, let diary = timeline?() else { return }
        let toggle = lockMenu.handler(for: entry, isCurrent: { source in
            current() && BearyEntrySyncStore.sameDisplayedRow(source, entry)
        }, completion: { [weak self] updated in
            guard let self else { return }
            if updated == nil { BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry) }
            self.refreshAfterWriting()
        })
        var groups = BearyDiaryMoreMenu.groupedActions(for: entry, in: self, config: BearyDiaryMoreMenu.Config(
            onPinToggle: { [weak self, weak diary] in
                guard let self, let diary, !diary.pinBusy, current(), let id = entry.id, let owner = self.lastOwner,
                      let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return }
                let day = self.lastDay
                let receipt = BearyEntrySyncStore.PaperPinReceipt(owner: owner, id: id,
                    pinned: !entry.isPinned, version: UUID())
                self.pinIntent = receipt
                self.pinReady = nil
                self.pinScope = { [weak self] in
                    self?.lastDay == day && BearyBookmarkStore.currentOwner() == owner &&
                        BearyLocalClearDurableState.acceptsLocalMutation(ticket) && !BearyAppLockManager.shared.isLocked
                }
                diary.handlePinToggle(entry: entry, receipt: receipt)
            },
            onEdit: { [weak diary] in if current() { diary?.onEditEntry?(entry) } },
            showSnapshot: true,
            onSnapshot: { [weak self, weak diary] in
                guard let self, current() else { return }
                BearySnapshotListViewController.show(from: self, entry: entry) { [weak self] snapshot in
                    self?.dismiss(animated: BearyMotion.animated(true)) {
                        if current() { diary?.onRestoreSnapshotToEditor?(entry, snapshot) }
                    }
                }
            },
            onVaultSheet: { [weak self, weak diary] in
                guard let self, current() else { return }
                BearyDiaryVaultSheetViewController.show(from: self, entry: entry) { updated in
                    diary?.onVaultChanged?(updated)
                }
            },
            isLocked: false,
            onLockToggle: { if current() { toggle(entry) } },
            onSaveAsImage: { [weak self] in
                guard let self, current() else { return }
                BearyShareImageOptionsViewController.show(from: self, entry: entry)
            },
            onDelete: { [weak diary] in if current() { diary?.onDeleteEntry?(entry) } }
        ))
        let extras = cell.todayPaperActions(current: current)
        if !extras.isEmpty { groups.insert(extras, at: min(1, groups.count)) }
        BearyConfirmSheet.showGrouped(from: self, title: "", message: nil, groups: groups)
        paperMenu = presentedViewController
    }

    override func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        if shells.indices.contains(indexPath.row) { return shells[indexPath.row] }
        if let batchSelect, batchSelect.isActive { return batchSelect.paperEstimate(indexPath) }
        return 220
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        firstWrite.cancelFirstWrite()
        tableView.deselectRow(at: indexPath, animated: false)
        guard shells.isEmpty, batchSelect?.isActive != true, valid?() == true, rows.indices.contains(indexPath.row) else { return }
        guard let valid, let cell = tableView.cellForRow(at: indexPath) as? BearyTimelineCell else { return }
        let entry = rows[indexPath.row]
        let binding = cell.lockBlurView.bindingGeneration
        let viewport = tableView.rectForRow(at: indexPath).minY - tableView.contentOffset.y
        let run = generation
        let owner = BearyBookmarkStore.currentOwner()
        let source = DetailSource(snapshot: entry, flightCurrent: { [weak self, weak cell] in
            // Full projection and date checks run when acquiring the source.
            // During a drag only inspect live binding and session state.
            guard let self, let cell, self.generation == run, self.selected, self.foreground,
                  self.shells.isEmpty, self.batchSelect?.isActive != true, !cell.isHidden,
                  self.rows.indices.contains(indexPath.row), self.rows[indexPath.row].id == entry.id,
                  self.tableView.indexPath(for: cell) == indexPath else { return false }
            return BearyBookmarkStore.currentOwner() == owner
        }, current: { [weak self] in
            guard let self, valid(), !BearyAppLockManager.shared.isLocked,
                  self.batchSelect?.isActive != true, self.shells.isEmpty,
                  self.rows.indices.contains(indexPath.row) else { return false }
            return self.rows[indexPath.row].id == entry.id
        }, resolve: { [weak self, weak cell] in
            guard let self, let cell, !cell.isHidden, !cell.isLockFoamActive,
                  cell.lockBlurView.bindingGeneration == binding,
                  self.tableView.indexPath(for: cell) == indexPath,
                  self.tableView.indexPathsForVisibleRows?.contains(indexPath) == true else { return nil }
            return cell
        }, restore: { [weak self] in
            guard let table = self?.tableView, !table.isDragging, !table.isDecelerating else { return }
            let top = -table.adjustedContentInset.top
            let bottom = max(top, table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.height)
            let target = min(bottom, max(top, table.rectForRow(at: indexPath).minY - viewport))
            if abs(target - table.contentOffset.y) > 1 {
                table.setContentOffset(CGPoint(x: table.contentOffset.x, y: target), animated: false)
                table.layoutIfNeeded()
            }
        })
        BearyDiaryLock.withTappedFoam(cell.lockBlurView) {
            read?(entry, source)
        }
    }

    /// One tap owns one binding. Never look up a replacement by ID after a reload.
    @MainActor struct DetailSource {
        let snapshot: Entry
        let flightCurrent: () -> Bool
        let current: () -> Bool
        let resolve: () -> BearyTimelineCell?
        let restore: () -> Void

        func cell() -> BearyTimelineCell? {
            current() ? resolve() : nil
        }

        func heroes(id: String) -> [BearySharedHeroSource] {
            guard !UIAccessibility.isReduceMotionEnabled, let source = cell() else { return [] }
            return source.sharedElementSources(entryId: id).map { item in
                BearySharedHeroSource(key: item.key, entryId: item.entryId, frameInWindow: item.frameInWindow,
                                      hideViews: item.hideViews, makeFlyView: item.makeFlyView,
                                      isStillValid: { [weak source] in
                                          source != nil && self.flightCurrent() && item.isStillValid()
                                      }, image: item.image, paperOrigin: item.paperOrigin.map { origin in
                    BearyPaperTransitionOrigin(entryId: origin.entryId, frameInWindow: origin.frameInWindow,
                                               currentFrame: { [weak source] in
                        guard source != nil, self.flightCurrent() else { return nil }
                        return origin.currentFrame()
                    }, matchesDetail: origin.matchesDetail)
                })
            }
        }
    }
}

@MainActor private final class TodayFirstWriteArrival {
    private unowned let tableView: UITableView
    init(_ table: UITableView) { tableView = table }
    private let writtenMaskName = "beary.today.firstWritten"
    @MainActor private final class FirstWriteMotion {
        let token = UUID()
        weak var cell: BearyTimelineCell?
        weak var host: UIView?
        weak var leaf: BearyDiaryLeaf?
        let mask: CAShapeLayer
        let cellClips: Bool
        let contentClips: Bool
        let hostClips: Bool

        init(cell: BearyTimelineCell, host: UIView, leaf: BearyDiaryLeaf, mask: CAShapeLayer) {
            self.cell = cell
            self.host = host
            self.leaf = leaf
            self.mask = mask
            cellClips = cell.clipsToBounds
            contentClips = cell.contentView.clipsToBounds
            hostClips = host.clipsToBounds
        }
    }
    private var firstWriteMotion: FirstWriteMotion?
    func cancelFirstWrite() { clearActiveFirstWrite() }

    private func clearActiveFirstWrite() {
        guard let motion = firstWriteMotion else { return }
        firstWriteMotion = nil
        motion.leaf?.layer.removeAnimation(forKey: writtenMaskName)
        motion.mask.removeAnimation(forKey: writtenMaskName)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let cell = motion.cell {
            if cell.layer.mask === motion.mask { cell.layer.mask = nil }
            if !cell.clipsToBounds { cell.clipsToBounds = motion.cellClips }
            if !cell.contentView.clipsToBounds { cell.contentView.clipsToBounds = motion.contentClips }
        }
        if let host = motion.host, !host.clipsToBounds { host.clipsToBounds = motion.hostClips }
        CATransaction.commit()
    }

    func clearFirstWritten(_ cell: UITableViewCell) {
        // Only remove the mask instance owned by this exact motion. A later
        // lock, selection or another transition may have installed its own.
        if firstWriteMotion?.cell === cell { clearActiveFirstWrite() }
    }

    // MetaFinishPaper's first paper changes height/position from the old blank
    // paper to the real committed row. Only the existing paper face changes
    // geometry; the real ink stays at its native font size and is clipped with
    // the leaf. No duplicate text, image, or detached snapshot is created.
    func firstWritten(_ cell: BearyTimelineCell, from frameInWindow: CGRect) {
        clearActiveFirstWrite()
        guard let window = tableView.window, cell.window === window,
              !UIAccessibility.isReduceMotionEnabled, !UIAccessibility.isVoiceOverRunning,
              !BearyAppLockManager.shared.isLocked, !tableView.isDragging, !tableView.isDecelerating,
              cell.layer.mask == nil, cell.bounds.width > 0, cell.bounds.height > 0,
              let host = cell.batchShiftViews.first,
              let leaf = host.subviews.first(where: { $0 is BearyDiaryLeaf }) as? BearyDiaryLeaf,
              !leaf.isHidden, leaf.alpha > 0, leaf.bounds.width > 0, leaf.bounds.height > 0,
              leaf.layer.animationKeys()?.isEmpty != false else { return }

        let source = host.convert(frameInWindow, from: nil)
        let destination = leaf.convert(leaf.bounds, to: host)
        let sx = source.width / destination.width
        let sy = source.height / destination.height
        // Very long papers and radically different sizes retain their natural
        // layout instead of stretching a grain texture or moving offscreen.
        guard sx.isFinite, sy.isFinite, sx >= 0.5, sx <= 2, sy >= 0.4, sy <= 2.5 else { return }

        let start = cell.convert(frameInWindow, from: nil).insetBy(dx: -6, dy: -6)
        let full = cell.bounds.insetBy(dx: -12, dy: -12)
        let extent = start.union(full)
        guard !extent.isEmpty, !extent.isInfinite else { return }
        let mask = CAShapeLayer()
        mask.name = writtenMaskName
        mask.frame = extent
        let localStart = start.offsetBy(dx: -extent.minX, dy: -extent.minY)
        let localFull = full.offsetBy(dx: -extent.minX, dy: -extent.minY)
        mask.path = UIBezierPath(rect: localFull).cgPath
        let motion = FirstWriteMotion(cell: cell, host: host, leaf: leaf, mask: mask)
        firstWriteMotion = motion
        let duration: CFTimeInterval = 0.235
        let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.75, 0.3, 1)
        let clip = CABasicAnimation(keyPath: "path")
        clip.fromValue = UIBezierPath(rect: localStart).cgPath
        clip.toValue = mask.path
        clip.duration = duration
        clip.timingFunction = timing

        let position = CABasicAnimation(keyPath: "position")
        position.fromValue = NSValue(cgPoint: CGPoint(x: source.midX, y: source.midY))
        position.toValue = NSValue(cgPoint: leaf.layer.position)
        position.duration = duration
        let size = CABasicAnimation(keyPath: "transform")
        size.fromValue = NSValue(caTransform3D: CATransform3DScale(leaf.layer.transform, sx, sy, 1))
        size.toValue = NSValue(caTransform3D: leaf.layer.transform)
        size.duration = duration
        let group = CAAnimationGroup()
        group.animations = [position, size]
        group.duration = duration
        group.timingFunction = timing
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cell.clipsToBounds = false
        cell.contentView.clipsToBounds = false
        host.clipsToBounds = false
        cell.layer.mask = mask
        let token = motion.token
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.firstWriteMotion?.token == token else { return }
            self.clearActiveFirstWrite()
        }
        mask.add(clip, forKey: writtenMaskName)
        leaf.layer.add(group, forKey: writtenMaskName)
        CATransaction.commit()
    }

}
