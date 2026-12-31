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
            NotificationCenter.default.addObserver(self, selector: #selector(stopArrival), name: notification, object: nil)
        }
        paper.onWindowChange = { [weak self] in
            self?.retirePortrait()
            self?.refreshPortrait()
        }
        for name in [BearyAppLockManager.privateReadsRetired, BearyAppLockManager.privateReadsActivated] {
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
        if lastWidth != tableView.bounds.width || lastViewportHeight != viewportHeight { stopArrival(); fit() }
    }

    private lazy var arrival = PaperArrival(tableView)
    var sharedDate: TimelineInkNumber { paper.date }
    @objc private func stopArrival() {
        arrival.stop()
        for case let cell as BearyTimelineCell in tableView.visibleCells { cell.stopPaperPin() }
    }
    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        batchSelect?.installAccessibilityEntry(on: cell, entryID: (cell as? BearyTimelineCell)?.displayedEntryId)
        if batchSelect?.isActive != true { arrival.begin(cell) }
    }
    override func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        arrival.end(cell)
    }
    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateSceneVisibility()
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

    private func updateSceneVisibility() {
        paper.setSceneVisible(selected && foreground && !BearyAppLockManager.shared.isLocked
            && tableView.bounds.intersects(paper.frame))
    }

    func enter() {
        if !selected { resetArrangement() }
        selected = true
        tableView.scrollsToTop = true
        foreground = UIApplication.shared.applicationState == .active
        paper.place()
        updateSceneVisibility()
        refresh()
    }

    func leave() {
        batchSelect?.leavePapers()
        selected = false
        paper.setSceneVisible(false)
        tableView.scrollsToTop = false
        withdraw()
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
        guard selected, foreground else { return }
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
        guard selected, foreground, !manager.isLocked, let window = paper.window,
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
        let fallback = BearyWinkfoldAvatars.defaultAssetName(accountId: account)
        let fallbackImage = BearyWinkfoldAvatars.defaultImage(accountId: account)?.withRenderingMode(.alwaysOriginal)
        guard let asset = BearyCrayonPortraits.selectedName(accountId: account) else {
            paper.showPortrait(fallback, image: fallbackImage)
            return
        }
        let revision = portraitRevision
        if !paper.isShowingPortrait(asset) { paper.showPortrait(fallback, image: fallbackImage) }
        BearyCrayonPortraits.load(asset, points: 44, scale: window.screen.scale) { [weak self, weak window] image in
            guard let self, self.portraitRevision == revision else { return }
            guard let window, self.paper.window === window, self.selected, self.foreground,
                  permit.isCurrent, !manager.isLocked,
                  session.currentSessionGeneration == owner.generation, session.currentAuthEpoch == epoch,
                  session.handoffLocalOwner() == account,
                  BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                  manager.capturePrivateRead(on: window, owner: owner) != nil,
                  BearyCrayonPortraits.selectedName(accountId: account) == asset,
                  permit.isCurrent else {
                self.retirePortrait()
                return
            }
            if let image { self.paper.showPortrait(asset, image: image) }
            else { self.paper.showPortrait(fallback, image: fallbackImage) }
        }
    }

    private func receive(_ name: Notification.Name) {
        guard selected else { return }
        if name == BearyAppLockManager.privateReadsRetired {
            paper.dismissPostcard()
            firstPaperPending = false
            stopArrival()
            retirePortrait()
            return
        }
        if name == BearyAppLockManager.privateReadsActivated {
            retirePortrait()
            refreshPortrait()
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
        if name == UIApplication.willResignActiveNotification { foreground = false }
        if name == UIApplication.didBecomeActiveNotification {
            foreground = true
            paper.update(Date())
        }
        updateSceneVisibility()
        if name == UIApplication.didBecomeActiveNotification, valid?() == true {
            refreshPortrait()
            return
        }
        let ordinary = (name == .bearyLocalEntriesDidChange || name == .bearyPeoplePrivacySourcesDidChange)
            && foreground && lastOwner == BearyBookmarkStore.currentOwner()
            && !BearyAppLockManager.shared.isLocked
            && lastDay == BearyBeijingDay.dayKey(for: Date(), calendar: BearyBeijingDay.deviceCalendar)
        // The preview replaces the confirmed empty paper with the first
        // committed entry. Capture only the state, never previously drawn pixels.
        let revealFirst = ordinary && (firstPaperPending ||
            (rows.isEmpty && paper.isConfirmedEmpty))
        if ordinary && valid?() == true {
            readEpoch += 1
        } else {
            withdraw(keepingShell: ordinary && (name == .bearyLocalEntriesDidChange || pinScope?() == true))
        }
        firstPaperPending = revealFirst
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
        firstPaperPending = false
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
        guard selected, foreground else { return }
        refreshPortrait()
        let now = Date()
        let day = BearyBeijingDay.dayKey(for: now, calendar: BearyBeijingDay.deviceCalendar)
        let owner = BearyBookmarkStore.currentOwner()
        if lastOwner != owner || lastDay != day {
            resetArrangement()
            firstPaperPending = false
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
        if rows.isEmpty && shells.isEmpty { paper.showEntries(nil) }
        paper.update(now)
        fit()
        guard let day, let ticket = BearyLocalClearDurableState.captureLocalMutation(),
              let proof = BearyEntrySyncStore.RowSnapshot.capture() else {
            if !shells.isEmpty && pinReady != nil { withdraw() }
            return
        }
        readEpoch += 1
        let epoch = readEpoch
        let run = generation + 1
        let account = BearyBookmarkStore.accountId
        let current: () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.generation == run && self.selected && self.foreground &&
                BearyBookmarkStore.currentOwner() == owner && proof.current() &&
                BearyLocalClearDurableState.acceptsLocalMutation(ticket) &&
                BearyBeijingDay.dayKey(for: Date(), calendar: BearyBeijingDay.deviceCalendar) == day
        }
        queue.async { [weak self] in
            guard let source = BearyTagStats.strictProjection(accountId: account, proof: proof) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.readEpoch == epoch, proof.current() else { return }
                    self.withdraw()
                }
                return
            }
            let entries = source.entries.filter { entry in
                guard entry.isContentExposable, !entry.isDeviceOnly, entry.id?.isEmpty == false, let stamp = entry.createdAt else { return false }
                return BearyBeijingDay.dayKey(ofMs: stamp, tzName: entry.tzName) == day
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
                let reveal = self.firstPaperPending
                self.firstPaperPending = false
                if reveal, source.complete, !entries.isEmpty, self.batchSelect?.isActive != true,
                   self.valid?() == true {
                    self.tableView.layoutIfNeeded()
                    let first = IndexPath(row: 0, section: 0)
                    if let cell = self.tableView.cellForRow(at: first) {
                        self.arrival.firstWritten(cell)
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
        if let face = batchSelect?.paperCell(tableView, indexPath, entry: entry, owner: lastOwner) { return face }
        guard let cell = tableView.dequeueReusableCell(withIdentifier: BearyTimelineCell.reuseIdentifier,
                                                      for: indexPath) as? BearyTimelineCell else { return UITableViewCell() }
        cell.isHidden = false
        cell.accessibilityElementsHidden = false
        cell.prepareTodaySheet()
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
                  entry.isContentExposable, !entry.isFaceLocked, !cell.isLockFoamActive,
                  cell.lockBlurView.bindingGeneration == binding,
                  self.tableView.cellForRow(at: indexPath) === cell,
                  self.rows.indices.contains(indexPath.row) else { return false }
            return BearyEntrySyncStore.sameDisplayedRow(self.rows[indexPath.row], entry)
        }
        cell.onQuoteEntry = { [weak self] id in if current() { self?.quote?(id) } }
        cell.onTagTapped = { [weak self] tag in if current() { self?.tag?(tag) } }
        cell.onMoreEntry = { [weak self, weak cell] source, _ in
            guard let self, current(), let cell, cell.lockBlurView.consumeMenuPress() == true,
                  BearyEntrySyncStore.sameDisplayedRow(source, entry) else { return }
            self.more(entry, cell: cell, current: current)
        }
        cell.responsePicker = responsePicker
        cell.onResponseTapped = { [weak self] intent in
            guard let self, current(), intent.matches(entry), self.presentedViewController == nil else { return }
            self.responsePicker.present(intent, from: self, matches: {
                current() && intent.matches(entry)
            }, apply: { [weak self] _ in self?.refreshAfterWriting() })
        }
        cell.onTapImages = { [weak self, weak cell] keys, index, frame, thumbnail, radius in
            guard current(), let cell else { return }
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
        read?(entry, source)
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
                                      }, image: item.image)
            }
        }
    }
}

@MainActor final class PaperArrival {
    private unowned let tableView: UITableView
    init(_ table: UITableView) { tableView = table }
    private let arrivalKey = "beary.paper.arrival"
    private let writtenMaskName = "beary.paper.firstWritten"
    private var waiting = Set<ObjectIdentifier>()
    private var rushing = false
    private var previousY: CGFloat = 0
    private var lastTick: CFTimeInterval = 0

    func stop() {
        waiting.removeAll()
        lastTick = 0
        rushing = false
        for cell in tableView.visibleCells {
            (cell as? BearyTimelineCell)?.releasePaper()
            cell.layer.removeAnimation(forKey: arrivalKey)
            clearFirstWritten(cell)
        }
    }

    func begin(_ cell: UITableViewCell) {
        clearFirstWritten(cell)
        cell.layer.removeAnimation(forKey: arrivalKey)
        if tableView.isDragging || tableView.isDecelerating {
            if lastTick == 0 { previousY = tableView.contentOffset.y; lastTick = CACurrentMediaTime() }
            waiting.insert(ObjectIdentifier(cell))
        }
    }

    func end(_ cell: UITableViewCell) {
        clearFirstWritten(cell)
        (cell as? BearyTimelineCell)?.releasePaper()
        waiting.remove(ObjectIdentifier(cell))
        cell.layer.removeAnimation(forKey: arrivalKey)
    }

    private func clearFirstWritten(_ cell: UITableViewCell) {
        if cell.layer.mask?.name == writtenMaskName { cell.layer.mask = nil }
    }

    func firstWritten(_ cell: UITableViewCell) {
        guard tableView.window != nil, !UIAccessibility.isReduceMotionEnabled,
              !UIAccessibility.isVoiceOverRunning, cell.layer.mask == nil,
              cell.bounds.width > 0, cell.bounds.height > 0 else { return }
        let mask = CAShapeLayer()
        mask.name = writtenMaskName
        mask.frame = cell.bounds
        let full = cell.bounds.insetBy(dx: -12, dy: -12)
        let start = CGRect(x: full.minX, y: full.minY, width: full.width,
                           height: max(3, full.height * 0.06))
        mask.path = UIBezierPath(rect: full).cgPath
        cell.layer.mask = mask
        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = UIBezierPath(rect: start).cgPath
        animation.toValue = mask.path
        animation.duration = 0.245
        animation.beginTime = mask.convertTime(CACurrentMediaTime(), from: nil) + 0.115
        animation.fillMode = .backwards
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 0.73, 0.24, 1)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak cell, weak mask] in
            guard let cell, let mask, cell.layer.mask === mask else { return }
            cell.layer.mask = nil
        }
        mask.add(animation, forKey: writtenMaskName)
        CATransaction.commit()
    }

    func scroll(_ scrollView: UIScrollView) {
        let now = CACurrentMediaTime()
        let y = scrollView.contentOffset.y
        let delta = y - previousY
        let elapsed = now - lastTick
        previousY = y
        lastTick = now
        guard tableView.window != nil, scrollView.isDragging || scrollView.isDecelerating,
              !UIAccessibility.isReduceMotionEnabled, !UIAccessibility.isVoiceOverRunning else {
            waiting.removeAll()
            return
        }
        guard delta != 0 else { return }
        let speed = abs(delta) / CGFloat(max(0.008, elapsed))
        rushing = speed > (rushing ? 620 : 1050)
        guard !waiting.isEmpty else { return }
        let edge = scrollView.bounds.maxY - BearyPhoneDock.button - BearySpace.xxxl
        var batch = 0
        for cell in tableView.visibleCells where waiting.contains(ObjectIdentifier(cell)) {
            let reveal = min(72, cell.bounds.height * 0.15)
            guard min(edge, cell.frame.maxY) - max(y + scrollView.adjustedContentInset.top, cell.frame.minY) >= reveal else { continue }
            waiting.remove(ObjectIdentifier(cell))
            guard !rushing, elapsed < 0.15, !cell.isHidden else { continue }
            let rise = CABasicAnimation(keyPath: "transform.translation.y")
            rise.isAdditive = true
            rise.fromValue = delta > 0 ? 22 : -22
            rise.toValue = 0
            rise.duration = 0.34
            rise.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.72, 0.22, 1)
            rise.beginTime = cell.layer.convertTime(now, from: nil) + Double(min(batch, 2)) * 0.038
            rise.fillMode = .backwards
            cell.layer.add(rise, forKey: arrivalKey)
            batch += 1
        }
    }
}
