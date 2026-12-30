// Linux adapters. test-song-request-contract.py inserts unmodified Swift
// method bodies at the markers. No UIKit, AVFoundation or system player.
struct Entry {
    var id: String?
    var authorId = 2
    var createdAt = 1
    var isArchived = false
    var isFaceLocked = false
    var faceLockedAt: Int?
    var isPlaceholder = false
    var bodyRevision = 0
}
enum BearyBookmarkProjection {
    // INSERT owner
}
enum BearyBookmarkStore {
    static var owner = BearyBookmarkProjection.Owner(accountId: -1, sessionGeneration: 1, authEpoch: 1)
    static func currentOwner() -> BearyBookmarkProjection.Owner { owner }
    static func currentProjection() -> Int { 0 }
}
enum BearySongStore {
    static var current: BearySong?
    static func song(entryId: String?) -> BearySong? { current }
}
enum UIEvent {}
enum Activation { case foregroundActive, active }
class UIScene {
    var activationState = Activation.foregroundActive
    static let didEnterBackgroundNotification = Notification.Name("sceneBackground")
}
struct Window { var windowScene: UIScene? = UIScene() }
struct UIApplication {
    static let shared = UIApplication()
    static let didEnterBackgroundNotification = Notification.Name("appBackground")
    let applicationState = Activation.active
}
extension Notification.Name { static let bearyLocalDataDidClear = Notification.Name("clear") }
enum BearyLocalClearDurableState {
    static let didBeginNotification = Notification.Name("begin")
    // INSERT clear
    static func simulateClear() { localMutationGeneration += 1 }
}
struct UIAction { let title: String; var handler: (UIAction) -> Void }
struct UIAccessibilityCustomAction { let name: String; var handler: (UIAccessibilityCustomAction) -> Bool }
struct UIMenu { let children: [UIAction] }
enum BearyIconImages { static func image(named: String, pointSize: Int) -> UIImage? { UIImage(data: Data(named.utf8)) } }
enum UIAccessibility {
    static func convertToScreenCoordinates(_ rect: CGRect, in view: UIView) -> CGRect { rect }
}
@MainActor class UIView {
    var window: Window? = Window()
    var superview: UIView?
    var isHidden = false
    var isUserInteractionEnabled = true
    var alpha = 1.0
    var bounds = CGRect(x: 0, y: 0, width: 48, height: 48)
    func removeFromSuperview() { superview = nil; window = nil; didMoveToWindow() }
    func didMoveToWindow() {}
    func isDescendant(of parent: UIView) -> Bool { superview === parent }
}
@MainActor class UIImageView: UIView {
    enum Mode { case scaleAspectFill, scaleAspectFit }
    var contentMode: Mode?
    var image: UIImage?
}
@MainActor class UIButton: UIView {
    enum State { case normal }
    var menu: UIMenu?
    var accessibilityCustomActions: [UIAccessibilityCustomAction]?
    var isEnabled = false
    var tag = 0
    var accessibilityLabel: String?
    var accessibilityValue: String?
    var accessibilityFrame = CGRect(x: 32, y: 32, width: 20, height: 20)
    var icon: UIImage?
    func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        CGRect(x: 0, y: 0, width: 20, height: 20).contains(point)
    }
    func convert(_ p: CGPoint, to: UIView) -> CGPoint { CGPoint(x: p.x + 32, y: p.y + 32) }
    func setImage(_ image: UIImage?, for state: State) { icon = image }
}
@MainActor final class BearySongPlayer {
    static let shared = BearySongPlayer()
    var state = BearySongPlaybackState()
    var transports = 0
    var editorLease: UUID?
    func action(for song: BearySong) -> BearySongPlaybackState.Action { state.action(for: song) }
    func editorAction(for song: BearySong, owner: UUID) -> BearySongPlaybackState.Action { action(for: song) }
    func toggle(_ song: BearySong) -> BearySongPlaybackState.Request? {
        transports += 1
        return state.action(for: song) == .play ? state.begin(songID: song.id) : nil
    }
    func finish(_ request: BearySongPlaybackState.Request) { _ = state.finish(request) }
    var editorCheck: (() -> Bool)?
    var editorProgress: ((Double?) -> Void)?
    func stopEditor(owner: UUID) {
        guard editorLease == owner else { return }
        editorLease = nil
        editorCheck = nil
        editorProgress = nil
    }
    func toggleEditor(_ song: BearySong, owner: UUID, isCurrent: @escaping () -> Bool, progress: @escaping (Double?) -> Void) {
        precondition(isCurrent())
        editorCheck = isCurrent
        editorProgress = progress
        editorLease = owner
        transports += 1
    }
    // INSERT stop
}
@MainActor final class BearySongPlaybackButton: UIButton {
    let artwork: BearySongArtwork
    init(session: URLSession) { artwork = BearySongArtwork(session: session); super.init() }
    func updatePlaybackObservation() {}
    // INSERT button
}
enum BearyDiaryLock {
    static let revealClearedNotification = Notification.Name("lock")
    static func isRevealed(entry: Entry) -> Bool { false }
}
enum BearyAPI { static let authEpochDidChange = Notification.Name("auth") }
extension Notification.Name { static let bearyUserDidChange = Notification.Name("user") }
enum AVAudioSession { static let interruptionNotification = Notification.Name("interrupt") }
struct AVAudioApplication {
    enum Permission { case denied }
    static let shared = AVAudioApplication()
    let recordPermission = Permission.denied
}
@MainActor final class BearySongCell: UIView {
    let playButton: BearySongPlaybackButton
    init(_ button: BearySongPlaybackButton) { playButton = button; super.init() }
}
@MainActor final class Picker: HostBase {
    var songs = [BearySong]()
    let view = UIView(), tableView = UITableView()
    var viewIfLoaded: UIView? { view }
    var isBeingDismissed = false
    var isCurrentPresentation: () -> Bool = { true }
    var searchTask: Task<Void, Never>?
    struct Engine { var isRunning = false }
    var shazamSession: Int?, audioEngine: Engine?
    var audioStops = 0
    func stopListening() { audioStops += 1 }
    // INSERT picker
}
@MainActor final class Editor: UIView {
    var playbackOwner = UUID()
    var representedSong: BearySong?
    var playbackAuthority: (() -> Bool)?
    let playbackButton: BearySongPlaybackButton
    let artworkView = UIImageView()
    var spokenPercent: Int?
    struct Progress { var fraction: Double? }
    var progressView = Progress()
    init(session: URLSession) { playbackButton = BearySongPlaybackButton(session: session); super.init() }
    var representedGeneration: Int?
    struct Label { var text: String?; var isHidden = false }
    var titleLabel = Label(), artistLabel = Label()
    let selectionButton = UIButton()
    func updateTextLayout() {}
    // INSERT editor
}
@MainActor final class Footer: UIView {
    var arrangedSubviews = [UIView]()
    func removeArrangedSubview(_ item: UIView) { arrangedSubviews.removeAll { $0 === item } }
}
@MainActor final class Cell: UIView {
    let footStack = Footer()
    var displayedEntryId: String? = "A"
    var footerRenderedOwner: BearyBookmarkProjection.Owner?
    var isLockFoamActive = false
    func refresh(_ previousEntry: Entry, _ entry: Entry, _ footerSourceOwner: BearyBookmarkProjection.Owner?,
                 locked: Bool = false) -> BearySongPlaybackButton? {
        // INSERT reconcile
        _ = replacement
        return retained
    }
    func install(_ songButton: BearySongPlaybackButton) {
        // INSERT install
    }
    // INSERT cell
}
extension SongRequestTests {
    static func testRoutes(session: URLSession, result: BearySong) async throws {
        let player = BearySongPlayer.shared
        let picker = Picker()
        let button = BearySongPlaybackButton(session: session)
        let cover = UIImageView()
        let row = UIView()
        button.superview = row
        cover.superview = row
        button.pickerArtworkHitView = cover
        picker.songs = [result]
        let before = Stub.log
        button.bind(song: result, showsTransportIcon: true)
        precondition(button.cachedArtwork() == nil && Stub.log == before)
        precondition(button.isEnabled && button.accessibilityLabel?.contains("Load artwork") == true)
        precondition(button.point(inside: CGPoint(x: -24, y: -24), with: nil))
        precondition(button.accessibilityFrame.contains(CGPoint(x: 8, y: 8)))
        picker.primary(button)
        try await waitUntil { cover.image != nil }
        precondition(Stub.log == before + ["result"] && player.transports == 0)

        var external = result
        external.appleMusicURL = "https://fixture.invalid/open"
        external.artworkURL = "https://fixture.invalid/menu"
        picker.songs = [external]
        button.bind(song: external, showsTransportIcon: true)
        button.installArtworkAction { picker.secondary($0) }
        let ax = button.accessibilityCustomActions!.first!
        let menu = button.menu!.children[0]
        precondition(ax.name == "Load artwork" && menu.title == ax.name)
        // The regular external action only opens, never fetches the cover.
        precondition(picker.audioStops == 0)
        picker.primary(button)
        precondition(player.transports == 1 && picker.audioStops == 1 && player.state.active == nil)
        precondition(Stub.log == before + ["result"])
        player.transports = 0
        cover.image = nil
        precondition(ax.handler(ax))
        try await waitUntil { cover.image != nil }
        cover.image = nil
        menu.handler(menu)
        try await waitUntil { cover.image != nil }
        precondition(player.transports == 0 && picker.audioStops == 1 && Stub.log == before + ["result", "menu", "menu"])
        row.isHidden = true
        precondition(!ax.handler(ax))
        row.isHidden = false
        var none = result
        none.artworkURL = nil
        button.bind(song: none, showsTransportIcon: true)
        precondition(!button.isEnabled && !ax.handler(ax))
        precondition(!button.point(inside: CGPoint(x: -24, y: -24), with: nil))
        precondition(BearySongTapAction(song: result, transport: .pause) == .loadArtwork)

        let editor = Editor(session: session)
        editor.representedSong = result
        editor.playbackButton.bind(song: result, showsTransportIcon: true, editorOwner: editor.playbackOwner)
        precondition(editor.playbackButton.isEnabled)
        editor.composerVisible = true
        editor.playbackAuthority = { false }
        editor.playbackTapped()
        precondition(editor.artworkView.image == nil && player.transports == 0)
        editor.playbackAuthority = { true }
        editor.playbackTapped()
        try await waitUntil { editor.artworkView.image != nil }
        precondition(player.transports == 0)
        let owner = BearyBookmarkStore.owner
        let other = BearyBookmarkProjection.Owner(accountId: -1, sessionGeneration: 2, authEpoch: 1)
        let entry = Entry(id: "A")
        var played = result
        played.previewURL = "https://fixture.invalid/preview"
        played.artworkURL = nil
        let cell = Cell()
        let host = BearyTimelineViewController()
        host.attach(cell)
        host.pageDidEnter()
        host.viewDidAppear(false)
        let active = BearySongPlaybackButton(session: session)
        active.superview = cell
        cell.footStack.arrangedSubviews = [active]
        var slow = result
        slow.artworkURL = "https://fixture.invalid/hold"
        BearySongStore.current = slow
        active.bind(song: slow, entryID: "A", showsTransportIcon: false)
        host.willDisplay(cell)
        precondition(active.isEnabled && active.accessibilityLabel?.contains("Load artwork") == true)
        cell.songTapped(active, artworkOnly: false)
        try await waitUntil { Stub.log.last == "hold" }
        precondition(cell.refresh(entry, entry, owner) === active && player.transports == 0)
        precondition(cell.refresh(entry, Entry(id: "B"), owner) == nil)
        try await waitUntil { Stub.log.last == "cancel-hold" }
        precondition(active.icon == nil)
        func start() {
            BearyBookmarkStore.owner = owner
            BearySongStore.current = played
            active.superview = cell
            active.window = Window()
            cell.footStack.arrangedSubviews = [UIView(), active, UIView()]
            active.bind(song: played, entryID: "A", showsTransportIcon: false)
            host.willDisplay(cell)
            cell.songTapped(active, artworkOnly: false)
            precondition(player.state.active != nil)
        }
        start()
        let request = player.state.active
        var redraw = entry
        redraw.bodyRevision += 1
        precondition(cell.refresh(entry, redraw, owner) === active)
        host.willDisplay(cell)
        host.setSyncRefreshPageVisible(true)
        precondition(active.previewRequest == request && player.state.active == request)
        precondition(active.window != nil && cell.footStack.arrangedSubviews.count == 1)
        func revoke(_ next: Entry, _ source: BearyBookmarkProjection.Owner, locked: Bool = false) {
            precondition(cell.refresh(entry, next, source, locked: locked) == nil)
            precondition(player.state.active == nil && active.window == nil)
        }
        revoke(Entry(id: "B"), owner)
        start(); var changed = played
        changed.previewURL = "https://fixture.invalid/replaced"
        BearySongStore.current = changed
        revoke(entry, owner)
        start(); changed = played; changed.artworkURL = "https://fixture.invalid/replaced"
        BearySongStore.current = changed; revoke(entry, owner)
        start(); BearySongStore.current = nil; revoke(entry, owner)
        start(); BearyBookmarkStore.owner = .init(accountId: 9, sessionGeneration: 1, authEpoch: 1)
        revoke(entry, BearyBookmarkStore.owner)
        start(); revoke(entry, other)
        start(); BearyBookmarkStore.owner = other; revoke(entry, other)
        start(); BearyBookmarkStore.owner = .init(accountId: -1, sessionGeneration: 1, authEpoch: 2)
        revoke(entry, BearyBookmarkStore.owner)
        start(); var replaced = entry; replaced.createdAt += 1; revoke(replaced, owner)
        start(); revoke(entry, owner, locked: true)
        start(); active.revokeSongRequests(Notification(name: .bearyLocalDataDidClear))
        precondition(player.state.active == nil && !active.admitsTap)
        start(); active.removeFromSuperview()
        precondition(player.state.active == nil)
        start(); cell.cancelSongRequests()
        precondition(player.state.active == nil)
        start(); let newer = player.state.begin(songID: played.id)
        cell.cancelSongRequests()
        precondition(player.state.active == newer)
        precondition(Stub.log == before + ["result", "menu", "menu", "result", "hold", "cancel-hold"])
        player.finish(newer)
        start()
        host.pageDidLeave()
        precondition(player.state.active == nil && !active.admitsTap)
        host.pageDidEnter()
        precondition(player.state.active == nil && active.admitsTap)
        cell.timelinePrimaryTap(active)
        precondition(player.state.active != nil)
        host.viewWillDisappear(false)
        precondition(player.state.active == nil && !active.admitsTap)
        host.viewDidAppear(false)
        precondition(active.admitsTap && player.state.active == nil)
        try await testPresentation(session: session, song: external)
        try await testComposer(session: session, source: external)
        print("PASS production tap, AX projection, menu, hit regions, footer refresh, exact preview cancellation (UI/player adapters)")
    }
}

// The Swift runner inserts the real visibility setter, page enter/leave,
// appearance callbacks, display receipt, split policy and action closures.
// Only unrelated chrome effects and the UIKit container are inert here.
typealias BearyTimelineCell = Cell
typealias UITableViewCell = UIView
@MainActor class UITableView: UIView { var visibleCells = [UIView]() }
extension UIView { func stopAllBearyEmotes() {} }
@MainActor class HostBase {
    func viewDidAppear(_ animated: Bool) {}
    func viewWillDisappear(_ animated: Bool) {}
}
struct Effects {
    func leave() {}
    func dismiss() {}
    func suspend() {}
    func cancelIdleRetry() {}
    func presenterWillDisappear() {}
}
enum BearyShareImageOptionsViewController { static func retireHost(_ host: HostBase) {} }
@MainActor final class BearyTimelineViewController: HostBase {
    let tableView = UITableView()
    let viewIfLoaded: UIView? = UIView()
    var isBeingDismissed = false, isMovingFromParent = false, isViewLoaded = true
    let responsePicker = Effects(), lockMenu = Effects(), timelineSyncRefresh = Effects(), seamGeometry = Effects()
    var festivalFallOverlay: Effects?, christmasSnowOverlay: Effects?
    func consumePendingSyncRefreshIfNeeded() {}
    func refreshVisibleBookmarkProjection(_ value: Int) {}
    func refreshWelcomeBackCard() {}
    func consumeDeferredWelcomeBack() {}
    func resumeVisibleEmotes() {}
    func maybeShowFestivalFall() {}
    func restoreChromeAfterTimelineAction() {}
    func requestReviewIfEligible() {}
    func attach(_ cell: Cell) {
        tableView.superview = viewIfLoaded
        cell.superview = tableView
        tableView.visibleCells = [cell]
    }
    func willDisplay(_ cell: UIView) {
        // INSERT display
    }
    // INSERT visibility
    // INSERT host
}

enum BearyDesktop { static func isSplitLayout(_ width: CGFloat) -> Bool { width >= 1000 } }
enum Page { case timeline, search, me }
extension SongRequestTests {
    static func testPresentation(session: URLSession, song: BearySong) async throws {
        let host = BearyTimelineViewController()
        let timelineVC: BearyTimelineViewController? = host
        let cell = Cell()
        let view = host.viewIfLoaded!
        let player = BearySongPlayer.shared
        let button = BearySongPlaybackButton(session: session)
        let originalLog = Stub.log
        let transports = player.transports
        let owner = BearyBookmarkStore.owner
        BearySongStore.current = song
        host.attach(cell)
        cell.footStack.arrangedSubviews = [button]
        button.superview = cell
        button.bind(song: song, entryID: "A", showsTransportIcon: false)
        cell.install(button)
        host.willDisplay(cell)
        precondition(!button.admitsTap)
        host.pageDidEnter()
        precondition(!button.admitsTap)
        host.viewDidAppear(false)
        precondition(button.admitsTap)
        let originalAX = button.accessibilityCustomActions!.first!
        let originalMenu = button.menu!.children[0]
        func column(_ currentPage: Page, _ wantSplit: Bool) {
            // INSERT column
        }
        func leave(_ page: Page, width: CGFloat) -> Bool {
            view.bounds.size.width = width
            let previousPage: Page? = .timeline
            // INSERT split
            // INSERT leave
            return splitKeepsTimeline
        }
        func reject(_ action: UIAccessibilityCustomAction, _ menu: UIAction) {
            precondition(!action.handler(action))
            menu.handler(menu)
        }
        // Synchronous departure comes BEFORE the outgoing interaction change.
        precondition(!leave(.me, width: 390))
        precondition(view.window != nil && !view.isHidden && view.isUserInteractionEnabled)
        reject(originalAX, originalMenu)
        cell.timelinePrimaryTap(button)
        view.isUserInteractionEnabled = false
        reject(originalAX, originalMenu)
        cell.timelinePrimaryTap(button)
        precondition(!button.admitsTap && player.transports == transports)
        // An underlying edge preview or stale willDisplay cannot recreate a lease.
        host.willDisplay(cell)
        view.isUserInteractionEnabled = true
        column(.search, false)
        precondition(!button.admitsTap)
        host.pageDidEnter()
        let returnedAX = button.accessibilityCustomActions!.first!
        let returnedMenu = button.menu!.children[0]
        reject(originalAX, originalMenu)
        view.isUserInteractionEnabled = false
        reject(returnedAX, returnedMenu)
        cell.timelinePrimaryTap(button)
        view.isUserInteractionEnabled = true
        try await Task.sleep(nanoseconds: 20_000_000)
        precondition(player.transports == transports && Stub.log == originalLog && button.icon == nil)
        precondition(returnedAX.handler(returnedAX))
        try await waitUntil { button.icon != nil }
        precondition(Stub.log == originalLog + ["menu"])
        button.icon = nil
        // The left column stays live under the same actual Chrome split policy.
        precondition(leave(.search, width: 1194))
        reject(returnedAX, returnedMenu)
        column(.search, true)
        let splitAX = button.accessibilityCustomActions!.first!
        let splitMenu = button.menu!.children[0]
        reject(returnedAX, returnedMenu)
        host.willDisplay(cell)
        column(.me, true)
        precondition(cell.refresh(Entry(id: "A"), Entry(id: "A"), owner) === button)
        try await Task.sleep(nanoseconds: 20_000_000)
        precondition(button.icon == nil && Stub.log == originalLog + ["menu"])
        splitMenu.handler(splitMenu)
        try await waitUntil { button.icon != nil }
        precondition(Stub.log == originalLog + ["menu", "menu"])
        column(.me, false)
        reject(splitAX, splitMenu)
        column(.me, true)
        reject(splitAX, splitMenu)
        let visibleAX = button.accessibilityCustomActions!.first!
        let visibleMenu = button.menu!.children[0]
        host.viewWillDisappear(false)
        reject(visibleAX, visibleMenu)
        cell.timelinePrimaryTap(button)
        host.viewDidAppear(false)
        reject(visibleAX, visibleMenu)
        let reappeared = button.accessibilityCustomActions!.first!
        let reappearedMenu = button.menu!.children[0]
        host.tableView(host.tableView, didEndDisplaying: cell, forRowAt: IndexPath())
        reject(reappeared, reappearedMenu)
        cell.timelinePrimaryTap(button)
        host.willDisplay(cell)
        reject(reappeared, reappearedMenu)
        precondition(button.admitsTap && player.transports == transports)
        cell.timelinePrimaryTap(button)
        precondition(player.transports == transports + 1)
        host.tableView.visibleCells = []
        precondition(!button.admitsTap)
        host.pageDidLeave()
        host.attach(cell)
        host.pageDidEnter()
        let beforeOwner = button.accessibilityCustomActions!.first!
        let beforeOwnerMenu = button.menu!.children[0]
        BearyBookmarkStore.owner = .init(accountId: owner.accountId, sessionGeneration: owner.sessionGeneration + 1,
                                         authEpoch: owner.authEpoch)
        reject(beforeOwner, beforeOwnerMenu)
        cell.timelinePrimaryTap(button)
        host.pageDidLeave()
        host.pageDidEnter()
        precondition(!button.admitsTap && player.transports == transports + 1)
        BearyBookmarkStore.owner = owner
        var pending = song
        pending.artworkURL = "https://fixture.invalid/hold"
        BearySongStore.current = pending
        button.bind(song: pending, entryID: "A", showsTransportIcon: false)
        cell.install(button)
        host.willDisplay(cell)
        let pendingAX = button.accessibilityCustomActions!.first!
        let pendingMenu = button.menu!.children[0]
        precondition(pendingAX.handler(pendingAX))
        try await waitUntil { Stub.log.last == "hold" }
        host.pageDidLeave()
        try await waitUntil { Stub.log.last == "cancel-hold" }
        host.pageDidEnter()
        reject(pendingAX, pendingMenu)
        let fresh = button.accessibilityCustomActions!.first!
        let freshMenu = button.menu!.children[0]
        BearyLocalClearDurableState.simulateClear()
        reject(fresh, freshMenu)
        host.pageDidLeave()
        host.pageDidEnter()
        cell.timelinePrimaryTap(button)
        precondition(!button.admitsTap && player.transports == transports + 1)
        precondition(Stub.log == originalLog + ["menu", "menu", "hold", "cancel-hold"])
        print("PASS page departure before fade, disabled ancestor, quick return, split left column, offscreen, appearance, original clear")
    }
}

extension String { var nonBlank: String? { isEmpty ? nil : self } }
enum BearyToast { static func show(in window: Window, message: String) {} }
@MainActor final class Composer: HostBase {
    let songMetaButton: Editor
    let view = UIView()
    var viewIfLoaded: UIView? { view }
    var selectedSong: BearySong?
    var editingEntry: Entry?
    var draftDocumentIdentity = BearyDraftDocumentIdentity()
    var isBeingDismissed = false, metadataRetired = false, isMovingFromParent = false
    var isClosing = false, isDraftExitSaving = false, editOriginFrozen = false, isPublishing = false
    var editDocumentClearIsCurrent = true, composerDidAppear = false, handoffValid = true
    var metadataPickerGeneration = 0
    var handoffPresentationProof: Int?
    var parent: Composer?, navigationController: Composer?
    struct Video { var presentingViewController: Int? }
    var videoPreviewPlayer: Video?
    let diaryDateTimeZone = TimeZone(secondsFromGMT: 0)!
    func currentDiaryDateKey() -> String { "day" }
    func diaryTodayKey() -> String { "day" }
    func isPublishOriginMismatch() -> Bool { false }
    func validateInitialHandoffPresentation() -> Bool { handoffValid }
    func retireClearedEditDocument() { metadataRetired = true }
    func invalidateVideoPreview() {}
    func performDismiss(animated: Bool, completion: () -> Void) { completion() }
    func invalidateMetadataRequests() { songMetaButton.stopPreview(); metadataPickerGeneration += 1 }
    init(session: URLSession) {
        songMetaButton = Editor(session: session)
        super.init()
        songMetaButton.superview = view
        songMetaButton.playbackButton.superview = songMetaButton
    }
    func installPickerScope(_ picker: Picker) {
        // INSERT presentationScope
    }
    // INSERT composer
}

extension SongRequestTests {
    static func testComposer(session: URLSession, source: BearySong) async throws {
        let host = Composer(session: session), player = BearySongPlayer.shared
        let row = host.songMetaButton, button = row.playbackButton
        let initial = Stub.log, transports = player.transports
        var song = source
        song.previewURL = "https://fixture.invalid/preview"
        song.artworkURL = "https://fixture.invalid/hold"
        host.selectedSong = song
        host.refreshSongMeta()
        row.playbackTapped()
        precondition(!button.admitsTap && button.menu == nil && player.transports == transports)
        host.viewDidAppear(false)
        let scope = host.currentMetadataScope(), owner = row.playbackOwner
        let ax = button.accessibilityCustomActions!.first!, menu = button.menu!.children[0]
        let first = button.editorPresentationID!
        precondition(button.admitsTap && Stub.log == initial)
        row.playbackTapped()
        try await waitUntil { Stub.log == initial + ["hold"] }
        let oldCheck = player.editorCheck!, oldProgress = player.editorProgress!
        oldProgress(0.25)
        host.refreshSongMeta()
        host.viewDidAppear(false)
        precondition(oldCheck() && player.editorLease == owner && button.editorPresentationID == first)
        precondition(row.progressView.fraction == 0.25 && player.transports == transports + 1)
        func reject(_ action: UIAccessibilityCustomAction, _ item: UIAction) {
            precondition(!action.handler(action))
            item.handler(item)
        }
        // Photo cover. The document, window and user interaction survive.
        host.viewWillDisappear(false)
        precondition(host.acceptsMetadata(scope) && !host.isBeingDismissed && host.view.window != nil)
        precondition(!row.isHidden && button.window != nil && host.view.isUserInteractionEnabled)
        precondition(button.menu == nil && button.accessibilityCustomActions == nil)
        precondition(player.editorLease == nil && !oldCheck() && row.progressView.fraction == nil)
        reject(ax, menu)
        row.playbackTapped()
        host.refreshSongMeta()
        precondition(!button.admitsTap && button.menu == nil && host.selectedSong == song)
        try await waitUntil { Stub.log == initial + ["hold", "cancel-hold"] }
        host.viewDidAppear(false)
        precondition(button.editorPresentationID != first && button.admitsTap && row.playbackOwner == owner)
        reject(ax, menu)
        oldProgress(0.9)
        precondition(!oldCheck() && row.progressView.fraction == nil)
        let returned = button.accessibilityCustomActions!.first!, returnedMenu = button.menu!.children[0]
        precondition(returned.handler(returned))
        try await waitUntil { Stub.log == initial + ["hold", "cancel-hold", "hold"] }
        // Immediate reverse, including a still-attached refresh under the draft modal.
        host.viewWillDisappear(false)
        host.refreshSongMeta()
        host.viewDidAppear(false)
        reject(returned, returnedMenu)
        reject(ax, menu)
        try await waitUntil { Stub.log == initial + ["hold", "cancel-hold", "hold", "cancel-hold"] }
        let quiet = Stub.log
        try await Task.sleep(nanoseconds: 20_000_000)
        precondition(Stub.log == quiet && player.transports == transports + 1 && !oldCheck())
        let fresh = button.accessibilityCustomActions!.first!, freshMenu = button.menu!.children[0]
        freshMenu.handler(freshMenu)
        try await waitUntil { Stub.log == quiet + ["hold"] }
        row.playbackTapped()
        precondition(player.editorLease == owner && player.transports == transports + 2)
        let secondCheck = player.editorCheck!
        host.selectedSong?.previewURL = "https://fixture.invalid/changed"
        host.refreshSongMeta()
        precondition(!secondCheck() && player.editorLease == nil && row.playbackOwner != owner)
        reject(fresh, freshMenu)
        try await waitUntil { Stub.log == quiet + ["hold", "cancel-hold"] }
        let rebound = button.accessibilityCustomActions!.first!, reboundMenu = button.menu!.children[0]
        host.viewWillDisappear(false)
        host.draftDocumentIdentity.replace()
        host.refreshSongMeta()
        precondition(!button.admitsTap && !host.acceptsMetadata(scope))
        host.handoffValid = false
        host.viewDidAppear(false)
        precondition(!button.admitsTap)
        host.handoffValid = true
        host.viewDidAppear(false)
        reject(rebound, reboundMenu)
        precondition(button.admitsTap)
        row.window = nil
        row.didMoveToWindow()
        precondition(!button.admitsTap)
        row.window = Window()
        row.didMoveToWindow()
        precondition(button.admitsTap)
        host.editingEntry = Entry(id: "locked", isFaceLocked: true)
        row.playbackTapped()
        precondition(player.editorLease == nil && player.transports == transports + 2)
        host.editingEntry = nil
        // Picker has its own presentation, independent of editor appearance.
        let picker = Picker(), badge = BearySongPlaybackButton(session: session)
        host.installPickerScope(picker)
        host.viewWillDisappear(false)
        picker.songs = [song]
        picker.tableView.visibleCells = [BearySongCell(badge)]
        badge.bind(song: song, showsTransportIcon: true)
        badge.installArtworkAction { picker.secondary($0) }
        let pickerAX = badge.accessibilityCustomActions!.first!
        let start = Stub.log
        precondition(pickerAX.handler(pickerAX))
        try await waitUntil { Stub.log == start + ["hold"] }
        picker.checkPresentation(Notification(name: UIApplication.didEnterBackgroundNotification))
        try await waitUntil { Stub.log == start + ["hold", "cancel-hold"] }
        picker.checkPresentation(Notification(name: Notification.Name("active")))
        try await Task.sleep(nanoseconds: 20_000_000)
        precondition(Stub.log == start + ["hold", "cancel-hold"] && picker.searchTask == nil)
        picker.secondary(badge)
        try await waitUntil { Stub.log.last == "hold" }
        picker.isBeingDismissed = true
        picker.viewWillDisappear(false)
        picker.primary(badge)
        _ = pickerAX.handler(pickerAX)
        try await waitUntil { Stub.log == start + ["hold", "cancel-hold", "hold", "cancel-hold"] }
        host.viewDidAppear(false)
        let last = button.accessibilityCustomActions!.first!, lastMenu = button.menu!.children[0]
        host.isBeingDismissed = true
        host.viewWillDisappear(false)
        precondition(host.metadataRetired && !picker.isCurrentPresentation())
        reject(last, lastMenu)
        row.playbackTapped()
        try await Task.sleep(nanoseconds: 20_000_000)
        precondition(Stub.log == start + ["hold", "cancel-hold", "hold", "cancel-hold"])
        precondition(player.transports == transports + 2 && player.editorLease == nil)
        // Appearance must never recapture the original account or clear ticket.
        let guarded = Composer(session: session)
        guarded.selectedSong = song
        guarded.refreshSongMeta()
        guarded.viewDidAppear(false)
        let guardedButton = guarded.songMetaButton.playbackButton
        precondition(guardedButton.admitsTap)
        guarded.viewWillDisappear(false)
        let originalOwner = BearyBookmarkStore.owner
        BearyBookmarkStore.owner = .init(accountId: -1, sessionGeneration: 8, authEpoch: 1)
        guarded.viewDidAppear(false)
        precondition(!guardedButton.admitsTap)
        guarded.viewWillDisappear(false)
        BearyBookmarkStore.owner = originalOwner
        BearyLocalClearDurableState.simulateClear()
        guarded.viewDidAppear(false)
        precondition(!guardedButton.admitsTap && guardedButton.menu == nil)
        print("PASS Composer cover, stale AX/menu/primary/progress, quick return, same binding, URL/document change, dismissal, picker background")
    }
}
