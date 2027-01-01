import AVFoundation
import ShazamKit
import UIKit

/// 这一天的歌（2026-12-23 Li 定）：发布后按 entryId 存于本地 sidecar。
/// 新建期按草稿身份保存（BearyDraftSongStore），绝不借用全局 pending。
enum BearySongStore {
    static func song(entryId: String?) -> BearySong? {
        BearyPublishedSongStore.read(entryID: entryId)?.song
    }

    /// Existing success callback semantics, with only the original explicit
    /// local-clear admission. A late callback after actual clear cannot
    /// recreate a song; no new owner/route/primary gate is added here.
    static func set(_ song: BearySong?, entryId: String,
                    clearTicket: BearyLocalClearDurableState.LocalMutationTicket?) {
        _ = BearyLocalClearDurableState.withLocalMutation(clearTicket) {
            BearyPublishedSongStore.setPublished(song, entryID: entryId, isCurrent: {
                BearyLocalClearDurableState.acceptsLocalMutation(clearTicket)
            })
        }
    }

    private static let recentKey = "beary.song.recent.v1"

    static func recent() -> [BearySong] {
        guard let data = UserDefaults.standard.data(forKey: recentKey),
              let list = try? JSONDecoder().decode([BearySong].self, from: data) else { return [] }
        return list
    }

    static func recordRecent(_ song: BearySong) {
        var list = recent().filter { $0.id != song.id }
        list.insert(song, at: 0)
        list = Array(list.prefix(20))
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: recentKey)
        }
    }
}

/// 点封面直接播：有预览音频播预览，没有就打开 Apple Music。
/// 不写「试听」字样（Li 2026-12-23 定），播/停只换图标。
final class BearySongPlayer {
    static let shared = BearySongPlayer()
    static let changedName = Notification.Name("bearySongPlaybackChanged")
    private var player: AVPlayer?
    private var state = BearySongPlaybackState()
    private var terminalObservers: [NSObjectProtocol] = []
    private var itemStatusObservation: NSKeyValueObservation?
    private var playerStatusObservation: NSKeyValueObservation?
    // The editor owns only its preview lease; picker and diary keep their
    // existing stop/restart behavior and still use this single AVPlayer.
    private struct EditorLease {
        var intent: BearySongEditorPreviewIntent
        let isCurrent: () -> Bool
        let progress: (Double?) -> Void
    }
    private var editorLease: EditorLease?
    private var timeObserver: Any?
    private var lifecycleObservers: [NSObjectProtocol] = []

    #if DEBUG && targetEnvironment(simulator)
    enum ProbeTerminalStatus: String {
        case none, end
        case failedToEnd = "failed-to-end"
        case itemFailed = "item-failed"
        case playerFailed = "player-failed"
    }
    weak var probeTerminalLabel: UILabel?
    func setProbeTerminal(_ status: ProbeTerminalStatus) {
        // Machine-only assertion value, not visible UI copy.
        probeTerminalLabel?.accessibilityValue = status.rawValue
    }
    private func reportProbeTerminal(_ request: BearySongPlaybackState.Request, kind: ProbeTerminalStatus) {
        // Only reports actually delivered AVPlayer events for the current request.
        guard editorLease != nil, state.active == request else { return }
        setProbeTerminal(kind)
    }
    #endif

    func editorAction(for song: BearySong, owner: UUID) -> BearySongPlaybackState.Action {
        if let lease = editorLease, lease.intent.matches(owner: owner, song: song), lease.isCurrent() {
            return lease.intent.paused ? .play : .pause
        }
        // Never acquire or pause an unrelated owner's same-ID player.
        if let raw = song.previewURL, URL(string: raw) != nil { return .play }
        if let raw = song.appleMusicURL, URL(string: raw) != nil { return .openExternal }
        return .unavailable
    }

    func toggleEditor(_ song: BearySong, owner: UUID, isCurrent: @escaping () -> Bool,
                      progress: @escaping (Double?) -> Void) {
        guard isCurrent() else { stopEditor(owner: owner); return }
        if let lease = editorLease, lease.intent.matches(owner: owner, song: song),
           lease.isCurrent(), let active = state.active, let player {
            if lease.intent.paused {
                do { try AVAudioSession.sharedInstance().setActive(true) }
                catch { finish(active); return }
                guard editorLease?.intent.togglePause(owner: owner, song: song) == true else { return }
                player.play()
            } else {
                guard editorLease?.intent.togglePause(owner: owner, song: song) == true else { return }
                player.pause()
            }
            publishChange()
            publishEditorProgress(active)
            return
        }
        switch editorAction(for: song, owner: owner) {
        case .openExternal:
            if let raw = song.appleMusicURL, let url = URL(string: raw) { UIApplication.shared.open(url) }
        case .play:
            guard let raw = song.previewURL, let url = URL(string: raw) else { return }
            start(song, url: url, editor: EditorLease(intent: BearySongEditorPreviewIntent(owner: owner, song: song), isCurrent: isCurrent, progress: progress))
        case .pause, .unavailable: break
        }
    }

    func stopEditor(owner: UUID) {
        guard editorLease?.intent.owner == owner, let active = state.active else { return }
        finish(active)
    }

    private func publishEditorProgress(_ request: BearySongPlaybackState.Request) {
        guard state.active == request, let lease = editorLease, let player else { return }
        guard lease.isCurrent() else { finish(request); return }
        guard let duration = player.currentItem?.duration.seconds else { lease.progress(nil); return }
        lease.progress(BearySongEditorPreviewIntent.fraction(elapsed: player.currentTime().seconds, duration: duration))
    }

    func action(for song: BearySong) -> BearySongPlaybackState.Action {
        if editorLease?.intent.paused == true, state.active?.songID == song.id {
            return BearySongPlaybackState().action(for: song)
        }
        return state.action(for: song)
    }

    // Only the initiating row can revoke its own outstanding preview.
    func stop(_ request: BearySongPlaybackState.Request) {
        guard editorLease == nil else { return }
        finish(request)
    }

    func toggle(_ song: BearySong) -> BearySongPlaybackState.Request? {
        switch action(for: song) {
        case .pause:
            if let active = state.active { finish(active) }
            return nil
        case .openExternal:
            if let raw = song.appleMusicURL, let url = URL(string: raw) {
                UIApplication.shared.open(url)
            }
            return nil
        case .unavailable:
            return nil
        case .play:
            break
        }
        guard let raw = song.previewURL, let url = URL(string: raw) else { return nil }
        return start(song, url: url, editor: nil)
    }

    @discardableResult
    private func start(_ song: BearySong, url: URL, editor: EditorLease?) -> BearySongPlaybackState.Request? {
        if let active = state.active { _ = state.finish(active) }
        releasePlayer()
        if editor != nil {
            do {
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
                try AVAudioSession.sharedInstance().setActive(true)
            } catch { publishChange(); return nil }
        } else {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        let item = AVPlayerItem(url: url)
        let request = state.begin(songID: song.id)
        let nextPlayer = AVPlayer(playerItem: item)
        player = nextPlayer
        editorLease = editor
        let center = NotificationCenter.default
        if editor != nil {
            // Only the visible editor installs a time observer; never wake the
            // timeline/picker on every sample. All callbacks retain request identity.
            timeObserver = nextPlayer.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
            ) { [weak self] _ in self?.publishEditorProgress(request) }
        }
        for name in [UIApplication.willResignActiveNotification,
                     AVAudioSession.interruptionNotification,
                     .bearyUserDidChange, .bearyLocalDataDidClear,
                     BearyAPI.authEpochDidChange,
                     BearyLocalClearDurableState.didBeginNotification,
                     BearyDiaryLock.revealClearedNotification] {
            lifecycleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.finish(request)
            })
        }
        for name in [Notification.Name.AVPlayerItemDidPlayToEndTime, .AVPlayerItemFailedToPlayToEndTime] {
            terminalObservers.append(center.addObserver(forName: name, object: item, queue: .main) { [weak self] _ in
                #if DEBUG && targetEnvironment(simulator)
                self?.reportProbeTerminal(request, kind: name == .AVPlayerItemDidPlayToEndTime ? .end : .failedToEnd)
                #endif
                self?.finish(request)
            })
        }
        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            DispatchQueue.main.async {
                #if DEBUG && targetEnvironment(simulator)
                self?.reportProbeTerminal(request, kind: .itemFailed)
                #endif
                self?.finish(request)
            }
        }
        playerStatusObservation = nextPlayer.observe(\.status, options: [.initial, .new]) { [weak self] player, _ in
            guard player.status == .failed else { return }
            DispatchQueue.main.async {
                #if DEBUG && targetEnvironment(simulator)
                self?.reportProbeTerminal(request, kind: .playerFailed)
                #endif
                self?.finish(request)
            }
        }
        nextPlayer.play()
        publishChange()
        return request
    }

    private func finish(_ request: BearySongPlaybackState.Request) {
        guard state.finish(request) else { return }
        releasePlayer()
        publishChange()
    }

    private func releasePlayer() {
        let previous = editorLease
        editorLease = nil
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        for observer in lifecycleObservers { NotificationCenter.default.removeObserver(observer) }
        lifecycleObservers.removeAll()
        previous?.progress(nil)
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        playerStatusObservation?.invalidate()
        playerStatusObservation = nil
        for observer in terminalObservers { NotificationCenter.default.removeObserver(observer) }
        terminalObservers.removeAll()
        player?.pause()
        player?.currentItem?.asset.cancelLoading()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    private func publishChange() {
        // Multicast: neither a search sheet nor a reusable diary row owns the player's callback.
        BearyBroadcast.post(name: Self.changedName)
    }
}

/// Project the same action for default touch and VoiceOver. An artwork
/// command cannot fall through to a player or an external app, even on error.
enum BearySongTapAction: Equatable {
    case play, pause, openExternal, loadArtwork, unavailable

    init(song: BearySong, transport: BearySongPlaybackState.Action, artworkOnly: Bool = false) {
        // A same-ID player elsewhere cannot turn an artwork-only row into Pause.
        if artworkOnly || BearySongPlaybackState().action(for: song) == .unavailable {
            self = BearySongArtwork.request(song.artworkURL) == nil ? .unavailable : .loadArtwork
            return
        }
        switch transport {
        case .play: self = .play
        case .pause: self = .pause
        case .openExternal: self = .openExternal
        case .unavailable: self = .unavailable
        }
    }

    func perform(load: () -> Void, transport: () -> Void) {
        switch self {
        case .loadArtwork: load()
        case .play: load(); transport()
        case .pause, .openExternal: transport()
        case .unavailable: break
        }
    }
}

/// Body, weather, reactions and updatedAt do not identify the song source.
enum BearyTimelineSongBinding {
    static func canKeep(previous: Entry?, next: Entry, boundEntryID: String?,
                        boundOwner: BearyBookmarkProjection.Owner?, sourceOwner: BearyBookmarkProjection.Owner?,
                        currentOwner: BearyBookmarkProjection.Owner, boundSong: BearySong?, song: BearySong) -> Bool {
        guard let previous, let id = next.id, !id.isEmpty else { return false }
        return previous.id == id && boundEntryID == id && previous.authorId == next.authorId
            && previous.createdAt == next.createdAt && previous.isArchived == next.isArchived
            && previous.isFaceLocked == next.isFaceLocked && previous.faceLockedAt == next.faceLockedAt
            && !previous.isPlaceholder && !next.isPlaceholder
            && boundOwner == currentOwner && (sourceOwner == nil || sourceOwner == currentOwner)
            && boundSong == song
    }
}

/// Shared action semantics for the existing picker badge and diary artwork button.
/// The diary keeps its approved artwork; only the existing picker pause/play icon changes.
final class BearySongPlaybackButton: UIButton {
    private(set) var boundSong: BearySong?
    private(set) var boundEntryID: String?
    private var showsTransportIcon = false
    private var editorOwner: UUID?
    private var boundOwner: BearyBookmarkProjection.Owner?
    private var boundClear: BearyLocalClearDurableState.LocalMutationTicket?
    private var bindingID: UUID?
    private var artworkHandler: ((BearySongPlaybackButton) -> Void)?
    private var timelineHostID: UUID?
    private var timelineIsCurrent: (() -> Bool)?

    private var bindingIsCurrent: Bool {
        boundOwner == BearyBookmarkStore.currentOwner()
            && BearyLocalClearDurableState.acceptsLocalMutation(boundClear)
    }

    // Invalidate captured menu/AX callbacks before cancelling anything that
    // could re-enter the UI. Re-entry never renews the original owner or clear.
    func retireSongPresentation() {
        bindingID = nil
        timelineHostID = nil
        timelineIsCurrent = nil
        menu = nil
        accessibilityCustomActions = nil
        cancelRequests()
    }

    fileprivate var editorPresentationID: UUID? { editorOwner == nil ? nil : bindingID }

    fileprivate func presentEditorSong() {
        guard editorOwner != nil, boundSong != nil, bindingIsCurrent, bindingID == nil else { return }
        bindingID = UUID()
        refreshArtworkAction()
    }

    func presentTimelineSong(hostID: UUID, isCurrent: @escaping () -> Bool) {
        guard boundEntryID != nil, bindingIsCurrent, timelineHostID != hostID else { return }
        timelineHostID = hostID
        timelineIsCurrent = isCurrent
        bindingID = UUID()
        refreshArtworkAction()
    }

    func canKeepTimelineSong(previous: Entry?, next: Entry, sourceOwner: BearyBookmarkProjection.Owner?,
                             song: BearySong) -> Bool {
        bindingIsCurrent && BearyTimelineSongBinding.canKeep(previous: previous, next: next, boundEntryID: boundEntryID,
                                         boundOwner: boundOwner, sourceOwner: sourceOwner,
                                         currentOwner: BearyBookmarkStore.currentOwner(), boundSong: boundSong, song: song)
    }

    // A mixed-source control keeps its normal primary action. The secondary
    // menu and AX action request only artwork, never a synthesized play tap.
    func installArtworkAction(_ handler: @escaping (BearySongPlaybackButton) -> Void) {
        artworkHandler = handler
        refreshArtworkAction()
    }

    private func refreshArtworkAction() {
        guard let id = bindingID, let handler = artworkHandler, let song = boundSong,
              BearySongArtwork.request(song.artworkURL) != nil,
              BearySongPlaybackState().action(for: song) != .unavailable else { return }
        let title = NSLocalizedString("song.load_artwork", comment: "")
        let invoke = { [weak self] () -> Bool in
            guard let self, self.bindingID == id, self.admitsTap else { return false }
            handler(self)
            return true
        }
        menu = UIMenu(children: [UIAction(title: title) { _ in _ = invoke() }])
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: title) { _ in invoke() }]
    }

    fileprivate let artwork = BearySongArtwork()
    fileprivate var previewRequest: BearySongPlaybackState.Request?

    func cachedArtwork() -> UIImage? {
        artwork.cached(boundSong?.artworkURL)
    }

    fileprivate var admitsTap: Bool {
        guard bindingID != nil, bindingIsCurrent,
              boundEntryID == nil || timelineIsCurrent?() == true else { return false }
        // Outgoing views remain attached and unhidden during the crossfade.
        var ancestor: UIView? = self
        while let view = ancestor {
            if view.isHidden || !view.isUserInteractionEnabled || view.alpha <= 0.01 { return false }
            ancestor = view.superview
        }
        return window?.windowScene?.activationState == .foregroundActive
            && UIApplication.shared.applicationState == .active
    }

    func cancelRequests() {
        artwork.cancel()
        if let request = previewRequest {
            previewRequest = nil
            BearySongPlayer.shared.stop(request)
        }
    }

    @objc private func revokeSongRequests(_ note: Notification) {
        if note.name == UIScene.didEnterBackgroundNotification,
           note.object as? UIScene !== window?.windowScene { return }
        if note.name == .bearyLocalDataDidClear || note.name == BearyLocalClearDurableState.didBeginNotification {
            boundOwner = nil
        }
        cancelRequests()
        if let editorOwner { BearySongPlayer.shared.stopEditor(owner: editorOwner) }
    }

    // Only the picker supplies its existing cover as the independent playback hit region.
    weak var pickerArtworkHitView: UIView?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard showsTransportIcon, isEnabled, let artwork = pickerArtworkHitView,
              artwork.superview === superview, !artwork.isHidden else {
            return super.point(inside: point, with: event)
        }
        return super.point(inside: point, with: event) || artwork.bounds.contains(convert(point, to: artwork))
    }

    override var accessibilityFrame: CGRect {
        get {
            guard showsTransportIcon, isEnabled, let artwork = pickerArtworkHitView,
                  artwork.superview === superview, !artwork.isHidden, artwork.window != nil else {
                return super.accessibilityFrame
            }
            return super.accessibilityFrame.union(UIAccessibility.convertToScreenCoordinates(artwork.bounds, in: artwork))
        }
        set { super.accessibilityFrame = newValue }
    }

    func bind(song: BearySong?, entryID: String? = nil, showsTransportIcon: Bool, editorOwner: UUID? = nil) {
        retireSongPresentation()
        artworkHandler = nil
        boundOwner = song == nil ? nil : BearyBookmarkStore.currentOwner()
        boundClear = song == nil ? nil : BearyLocalClearDurableState.captureLocalMutation()
        if song != nil, entryID == nil, editorOwner == nil { bindingID = UUID() }
        self.editorOwner = editorOwner
        boundSong = song
        boundEntryID = entryID
        self.showsTransportIcon = showsTransportIcon
        updatePlaybackObservation()
        refreshPlaybackAction()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, boundEntryID != nil { retireSongPresentation() }
        else if window == nil { cancelRequests() }
        updatePlaybackObservation()
        if window != nil { refreshPlaybackAction() }
    }

    private func updatePlaybackObservation() {
        let center = NotificationCenter.default
        let invalidations = [UIApplication.willResignActiveNotification, UIScene.didEnterBackgroundNotification,
                             Notification.Name.bearyUserDidChange,
                             .bearyLocalDataDidClear, BearyAPI.authEpochDidChange,
                             BearyLocalClearDurableState.didBeginNotification, BearyDiaryLock.revealClearedNotification]
        for name in invalidations {
            center.removeObserver(self, name: name, object: nil)
            if window != nil, boundSong != nil {
                center.addObserver(self, selector: #selector(revokeSongRequests(_:)), name: name, object: nil)
            }
        }
        center.removeObserver(self, name: BearySongPlayer.changedName, object: nil)
        if window != nil, boundSong != nil {
            center.addObserver(self, selector: #selector(playbackDidChange(_:)),
                               name: BearySongPlayer.changedName, object: nil)
        }
    }

    @objc private func playbackDidChange(_ notification: Notification) {
        guard window != nil else { return }
        refreshPlaybackAction()
    }

    private func refreshPlaybackAction() {
        guard let song = boundSong else {
            accessibilityLabel = nil
            isEnabled = false
            if showsTransportIcon { setImage(nil, for: .normal) }
            return
        }
        let transport = editorOwner.map { BearySongPlayer.shared.editorAction(for: song, owner: $0) }
            ?? BearySongPlayer.shared.action(for: song)
        let action = BearySongTapAction(song: song, transport: transport)
        let name: String
        switch action {
        case .loadArtwork: name = NSLocalizedString("song.load_artwork", comment: "")
        case .play: name = NSLocalizedString("composer.voice.play", comment: "")
        case .pause: name = NSLocalizedString("composer.voice.pause", comment: "")
        case .openExternal: name = NSLocalizedString("song.open_apple_music", comment: "")
        case .unavailable: name = NSLocalizedString("song.playback_unavailable", comment: "")
        }
        let title = String(format: NSLocalizedString("song.title_artist_format", comment: ""), song.title, song.artist)
        accessibilityLabel = String(format: NSLocalizedString("song.playback_action_format", comment: ""), name, title)
        isEnabled = action != .unavailable
        if showsTransportIcon {
            let icon: String
            switch action {
            case .play: icon = "icon_song_preview_play"
            case .pause: icon = "icon_song_preview_pause"
            case .openExternal: icon = "icon_external_link"
            case .loadArtwork: icon = "icon_image"
            case .unavailable: icon = "icon_play" // Keep the existing disabled appearance.
            }
            setImage(BearyIconImages.image(named: icon, pointSize: 12), for: .normal)
        }
    }
}

/// Rendering only looks up local bytes. A miss never creates a URLSession task.
/// One instance per playback button, including recycled rows.
@MainActor
final class BearySongArtwork {
    private let session: URLSession
    private var task: Task<Void, Never>?

    init(session: URLSession = .shared) { self.session = session }
    deinit { task?.cancel() }

    nonisolated static func request(_ raw: String?) -> URLRequest? {
        guard let raw, let url = URL(string: raw), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        return request
    }

    private func image(_ data: Data, _ response: URLResponse) -> UIImage? {
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return UIImage(data: data)?.withRenderingMode(.alwaysOriginal)
    }

    func cached(_ raw: String?) -> UIImage? {
        guard let request = Self.request(raw),
              let hit = session.configuration.urlCache?.cachedResponse(for: request) else { return nil }
        return image(hit.data, hit.response)
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    func loadOnTap(_ raw: String?, isCurrent: @escaping () -> Bool, apply: @escaping (UIImage) -> Void) {
        guard isCurrent(), let request = Self.request(raw), task == nil else { return }
        if let hit = cached(raw) { apply(hit); return }
        task = Task { [weak self, session] in
            defer { if !Task.isCancelled { self?.task = nil } }
            guard !Task.isCancelled, isCurrent(),
                  let (data, response) = try? await session.data(for: request), // local-first: allow explicit song artwork tap
                  !Task.isCancelled, isCurrent(), let image = self?.image(data, response) else { return }
            apply(image)
        }
    }
}

/// A thin handwritten progress line, purely decorative; no animation or
/// fake progress for an unknown preview duration. Its bounds never drive layout.
private final class BearyEditorSongProgress: UIView {
    var fraction: Double? {
        didSet {
            guard oldValue != fraction else { return }
            alpha = fraction == nil ? 0 : 1
            setNeedsDisplay()
        }
    }
    override func draw(_ rect: CGRect) {
        guard let fraction, bounds.width > 0 else { return }
        let path = UIBezierPath()
        let y = bounds.midY
        path.move(to: CGPoint(x: 0.5, y: y))
        path.addQuadCurve(to: CGPoint(x: bounds.width - 0.5, y: y + 0.12),
                          controlPoint: CGPoint(x: bounds.midX, y: y - 0.45))
        path.lineWidth = 1
        path.lineCapStyle = .round
        BearyColors.deepOrangeText.withAlphaComponent(0.22).setStroke()
        path.stroke()
        guard let ctx = UIGraphicsGetCurrentContext(), fraction > 0 else { return }
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: bounds.width * CGFloat(fraction), height: bounds.height))
        BearyColors.deepOrangeText.setStroke()
        path.stroke()
        ctx.restoreGState()
    }
}

/// 编辑器已选歌曲单独一行。封面和文字保留原换歌/删除入口；
/// 右侧试听独立命中，进度仅来自共享播放器，不自行拉取或决定行高。
final class BearyComposerSongSelectionControl: UIControl {
    private let artworkView = UIImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private var representedSong: BearySong?
    private var representedGeneration: Int?
    private let selectionButton = UIButton(type: .custom)
    private let playbackButton = BearySongPlaybackButton(type: .system)
    private let progressView = BearyEditorSongProgress()
    private var playbackOwner = UUID()
    private var playbackAuthority: (() -> Bool)?
    private var spokenPercent: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isAccessibilityElement = false
        selectionButton.accessibilityTraits = .button
        artworkView.contentMode = .scaleAspectFit
        artworkView.clipsToBounds = true
        artworkView.layer.cornerRadius = BearyCorners.small
        artworkView.backgroundColor = BearyColors.surface2
        artworkView.tintColor = BearyColors.gray
        artworkView.translatesAutoresizingMaskIntoConstraints = false
        artworkView.isUserInteractionEnabled = false
        titleLabel.font = BearyDynamicType.secondaryFont()
        titleLabel.textColor = BearyColors.ink
        artistLabel.font = BearyDynamicType.captionFont()
        artistLabel.textColor = BearyColors.gray
        for label in [titleLabel, artistLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            // Artist can be hidden independently; do not fight the stack's
            // required zero-height hiding constraint.
            label.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
        }
        let labels = UIStackView(arrangedSubviews: [titleLabel, artistLabel])
        labels.axis = .vertical
        labels.spacing = BearySpace.xs
        labels.translatesAutoresizingMaskIntoConstraints = false
        labels.isUserInteractionEnabled = false
        addSubview(artworkView)
        addSubview(labels)
        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.isOpaque = false
        progressView.alpha = 0
        progressView.isUserInteractionEnabled = false
        progressView.isAccessibilityElement = false
        addSubview(progressView)
        selectionButton.translatesAutoresizingMaskIntoConstraints = false
        selectionButton.addTarget(self, action: #selector(selectionTapped), for: .touchUpInside)
        // Forward the original row feedback from the transparent left hit region.
        selectionButton.addTarget(self, action: #selector(bearyPressDownVisual), for: [.touchDown, .touchDragEnter])
        selectionButton.addTarget(self, action: #selector(bearyPressUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        addSubview(selectionButton)
        playbackButton.translatesAutoresizingMaskIntoConstraints = false
        playbackButton.tintColor = BearyColors.deepOrangeText
        playbackButton.addTarget(self, action: #selector(playbackTapped), for: .touchUpInside)
        playbackButton.bearyAddPressFeedback()
        addSubview(playbackButton)
        accessibilityElements = [selectionButton, playbackButton]
        #if DEBUG && targetEnvironment(simulator)
        if BearyScreenshotSeed.isSeedEnabled,
           ProcessInfo.processInfo.arguments.contains("-BearySongPreviewProbe") {
            selectionButton.accessibilityIdentifier = "beary.songProbe.select"
            playbackButton.accessibilityIdentifier = "beary.songProbe.play"
        }
        #endif
        let minHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize)
        let top = labels.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: BearySpace.xs)
        let bottom = labels.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -BearySpace.xs)
        // UIStackView hides the arranged control with a required zero-height
        // constraint; its internal fitting margins yield only while hidden.
        for constraint in [minHeight, top, bottom] {
            constraint.priority = UILayoutPriority(999)
        }
        NSLayoutConstraint.activate([
            minHeight, top, bottom,
            artworkView.leadingAnchor.constraint(equalTo: leadingAnchor),
            artworkView.centerYAnchor.constraint(equalTo: centerYAnchor),
            artworkView.widthAnchor.constraint(equalToConstant: BearySpace.xxxl),
            artworkView.heightAnchor.constraint(equalTo: artworkView.widthAnchor),
            labels.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: BearySpace.sm),
            labels.trailingAnchor.constraint(equalTo: playbackButton.leadingAnchor, constant: -BearySpace.xs),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor),
            progressView.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
            progressView.trailingAnchor.constraint(equalTo: labels.trailingAnchor),
            progressView.topAnchor.constraint(equalTo: labels.bottomAnchor, constant: 1),
            progressView.heightAnchor.constraint(equalToConstant: 2),
            selectionButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            selectionButton.trailingAnchor.constraint(equalTo: playbackButton.leadingAnchor),
            selectionButton.topAnchor.constraint(equalTo: topAnchor),
            selectionButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            playbackButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            playbackButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            playbackButton.widthAnchor.constraint(equalToConstant: BearyHit44.minSize),
            playbackButton.heightAnchor.constraint(equalToConstant: BearyHit44.minSize),
        ])
        updateTextLayout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit {
        let owner = playbackOwner
        if Thread.isMainThread { BearySongPlayer.shared.stopEditor(owner: owner) }
        else { DispatchQueue.main.async { BearySongPlayer.shared.stopEditor(owner: owner) } }
    }

    // A full-screen cover can leave the window and the draft alive. Only
    // Composer appearance may reopen this gate, never a metadata refresh.
    var composerVisible = false {
        didSet { updateSongPresentation() }
    }

    private func updateSongPresentation() {
        if composerVisible && window != nil {
            playbackButton.presentEditorSong()
        } else {
            playbackButton.retireSongPresentation()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateSongPresentation()
        if window == nil { stopPreview() }
    }

    func stopPreview() {
        playbackButton.cancelRequests()
        BearySongPlayer.shared.stopEditor(owner: playbackOwner)
        progressView.fraction = nil
        spokenPercent = nil
        playbackButton.accessibilityValue = nil
    }

    @objc private func selectionTapped() {
        stopPreview()
        sendActions(for: .touchUpInside)
    }

    @objc private func playbackTapped() {
        performEditorTap(artworkOnly: false)
    }

    private func performEditorTap(artworkOnly: Bool) {
        guard let song = representedSong, let authority = playbackAuthority,
              let presentation = playbackButton.editorPresentationID,
              playbackButton.admitsTap, window != nil, authority() else { stopPreview(); return }
        let owner = playbackOwner
        let isCurrent = { [weak self] in
            guard let self else { return false }
            return self.playbackButton.editorPresentationID == presentation
                && self.playbackButton.admitsTap && self.window != nil
                && !self.isHidden && self.playbackOwner == owner
                && self.representedSong == song && authority()
        }
        let action = BearySongTapAction(song: song, transport: BearySongPlayer.shared.editorAction(for: song, owner: owner),
                                        artworkOnly: artworkOnly)
        action.perform(load: {
            playbackButton.artwork.loadOnTap(song.artworkURL, isCurrent: isCurrent) { [weak self] image in
                self?.artworkView.contentMode = .scaleAspectFill
                self?.artworkView.image = image
            }
        }, transport: {
            BearySongPlayer.shared.toggleEditor(song, owner: owner, isCurrent: isCurrent, progress: { [weak self] fraction in
                guard let self, self.playbackOwner == owner,
                      self.playbackButton.editorPresentationID == presentation else { return }
                self.progressView.fraction = fraction
                let percent = fraction.map { Int(($0 * 100).rounded(.down)) }
                if self.spokenPercent != percent {
                    self.spokenPercent = percent
                    self.playbackButton.accessibilityValue = percent.map {
                        NumberFormatter.localizedString(from: NSNumber(value: Double($0) / 100), number: .percent)
                    }
                }
            })
        })
    }

    #if DEBUG && targetEnvironment(simulator)
    // Test actual UIKit fitting and native view bounds, not a parallel geometry model.
    static func probeGeometry() -> String {
        let row = BearyComposerSongSelectionControl(frame: .zero)
        let noSource = BearySong(id: "probe", title: "Synthetic title", artist: "Example",
                                 artworkURL: nil, previewURL: nil, appleMusicURL: nil)
        guard row.fittingHeight(forWidth: 320) == 0 else { return "hidden-fail" }
        row.bind(song: noSource, generation: 1) { _, _ in true }
        guard let buttons = row.accessibilityElements as? [UIButton], buttons.count == 2,
              !row.isAccessibilityElement, buttons[0].isEnabled, !buttons[1].isEnabled,
              buttons.allSatisfy({ $0.accessibilityLabel != nil }) else { return "ax-fail" }
        var result: [String] = []
        for width in [CGFloat(320), 393, 600] {
            let height = row.fittingHeight(forWidth: width)
            row.frame = CGRect(x: 0, y: 0, width: width, height: height)
            row.layoutIfNeeded()
            let a = buttons[0].frame, b = buttons[1].frame
            guard height >= 44, a.width >= 44, a.height >= 44, b.width >= 44, b.height >= 44,
                  a.maxX <= b.minX else { return "geometry-fail-\(Int(width))-\(a)-\(b)" }
            result.append("\(Int(width)):\(Int(a.width))x\(Int(a.height))/\(Int(b.width))x\(Int(b.height))")
        }
        row.bind(song: nil, generation: 2) { _, _ in false }
        guard row.isHidden, row.fittingHeight(forWidth: 320) == 0 else { return "clear-fail" }
        return result.joined(separator: ";")
    }
    #endif

    private func updateTextLayout() {
        let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        for label in [titleLabel, artistLabel] {
            label.numberOfLines = isAX ? 0 : 1
            label.lineBreakMode = isAX ? .byCharWrapping : .byTruncatingTail
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateTextLayout()
        progressView.setNeedsDisplay()
    }

    func fittingHeight(forWidth width: CGFloat) -> CGFloat {
        guard !isHidden else { return 0 }
        guard width > BearySpace.xxxl + BearySpace.sm else { return BearyHit44.minSize }
        return max(BearyHit44.minSize, systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height)
    }

    func bind(song: BearySong?, generation: Int, mayPreview: (() -> Bool)? = nil,
              isCurrent: @escaping (BearySong, Int) -> Bool) {
        updateTextLayout()
        let previousIsCurrent = playbackAuthority?() == true
        if !previousIsCurrent {
            playbackButton.retireSongPresentation()
            stopPreview()
        }
        // Always refresh the displayed row's admission, but the active
        // preview keeps its own immutable scope until revoked.
        playbackAuthority = { [weak self] in
            guard let self, let song else { return false }
            return self.representedSong == song && self.representedGeneration == generation && isCurrent(song, generation)
                && mayPreview?() == true
        }
        defer { updateSongPresentation() }
        guard representedSong != song || representedGeneration != generation else { return }
        stopPreview()
        playbackOwner = UUID()
        playbackButton.bind(song: song, showsTransportIcon: true, editorOwner: playbackOwner)
        playbackButton.installArtworkAction { [weak self] _ in self?.performEditorTap(artworkOnly: true) }
        representedSong = song
        representedGeneration = generation
        guard let song else {
            isHidden = true
            titleLabel.text = nil
            artistLabel.text = nil
            artistLabel.isHidden = true
            artworkView.image = nil
            selectionButton.accessibilityLabel = nil
            return
        }
        // Bind complete text before revealing the row (including VoiceOver).
        titleLabel.text = song.title
        artistLabel.text = song.artist
        artistLabel.isHidden = song.artist.nonBlank == nil
        selectionButton.accessibilityLabel = song.artist.nonBlank == nil ? song.title
            : String(format: NSLocalizedString("song.title_artist_format", comment: ""), song.title, song.artist)
        let cached = playbackButton.cachedArtwork()
        artworkView.contentMode = cached == nil ? .scaleAspectFit : .scaleAspectFill
        artworkView.image = cached ?? BearyIconImages.image(named: "icon_music", pointSize: 24)
        isHidden = false
    }
}


/// 选歌行：封面（右下播放标，点封面播）＋歌名＋歌手，点行选歌。
final class BearySongCell: UITableViewCell {
    let artworkView = UIImageView()
    let titleLabel = UILabel()
    let artistLabel = UILabel()
    let playButton = BearySongPlaybackButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        artworkView.contentMode = .scaleAspectFill
        artworkView.clipsToBounds = true
        artworkView.layer.cornerRadius = BearyCorners.groupedCard
        artworkView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.secondaryFont()
        titleLabel.textColor = BearyColors.ink
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        artistLabel.font = BearyDynamicType.captionFont()
        artistLabel.textColor = BearyColors.gray
        artistLabel.translatesAutoresizingMaskIntoConstraints = false
        playButton.backgroundColor = BearyColors.ink
        playButton.tintColor = BearyColors.sheetBackground
        playButton.layer.cornerRadius = BearySpace.sm
        playButton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(artworkView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(artistLabel)
        contentView.addSubview(playButton)
        playButton.pickerArtworkHitView = artworkView
        titleLabel.adjustsFontForContentSizeCategory = true
        artistLabel.adjustsFontForContentSizeCategory = true
        NSLayoutConstraint.activate([
            contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowTwoLineMinHeight).bearyPriority998(),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: BearySpace.sm).bearyPriority998(),
            artistLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -BearySpace.sm).bearyPriority998(),
            artworkView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: BearySpace.lg),
            artworkView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            artworkView.widthAnchor.constraint(equalToConstant: 48),
            artworkView.heightAnchor.constraint(equalToConstant: 48),
            artworkView.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: BearySpace.sm),
            artworkView.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -BearySpace.sm),
            titleLabel.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: BearySpace.md),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -BearySpace.lg),
            titleLabel.bottomAnchor.constraint(equalTo: contentView.centerYAnchor, constant: -2),
            artistLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            artistLabel.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -BearySpace.lg),
            artistLabel.topAnchor.constraint(equalTo: contentView.centerYAnchor, constant: 2),
            playButton.trailingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: BearySpace.xs),
            playButton.bottomAnchor.constraint(equalTo: artworkView.bottomAnchor, constant: BearySpace.xs),
            playButton.widthAnchor.constraint(equalToConstant: 20),
            playButton.heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        playButton.bind(song: nil, showsTransportIcon: true)
    }
}

/// 选歌页：搜歌列表（封面＋歌名＋播放钮，点播、点行选歌）＋
/// ShazamKit 听周围的歌。选中回编辑器的独立歌曲行。
final class BearySongPickerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate, SHSessionDelegate, BearySystemSheetSizing {
    var onPick: ((BearySong) -> Void)?
    fileprivate var isCurrentPresentation: () -> Bool = { true }
    private var canInteract: Bool {
        UIApplication.shared.applicationState == .active
            && viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive
            && !isBeingDismissed && isCurrentPresentation()
    }
    private var songs: [BearySong] = []
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let titleLabel = UILabel()
    private let searchField = UITextField()
    private let dividerView = UIView()
    private var heightRatio: CGFloat = 0.6
    private let listenButton = UIButton(type: .system)
    private let searchRow = UIStackView()
    private var searchHeight: NSLayoutConstraint?
    private var searchTask: Task<Void, Never>?
    private let statusLabel = UILabel()
    private let emptyView = BearyStateView()
    private var shazamSession: SHSession? {
        didSet { updateListenButton() }
    }
    private var audioEngine: AVAudioEngine?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.sheetBackground
        titleLabel.text = NSLocalizedString("song.of_day", comment: "")
        titleLabel.font = BearyDynamicType.captionFont()
        titleLabel.textColor = BearyColors.gray
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholder = NSLocalizedString("song.search_placeholder", comment: "")
        searchField.font = BearyDynamicType.secondaryFont()
        searchField.adjustsFontForContentSizeCategory = true
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchField.textColor = BearyColors.ink
        searchField.tintColor = BearyColors.ink
        searchField.backgroundColor = .clear
        searchField.clearButtonMode = .whileEditing
        searchField.returnKeyType = .search
        searchField.delegate = self
        let searchIcon = UIImageView(image: BearyIconImages.image(named: "icon_search", pointSize: 16))
        searchIcon.tintColor = BearyColors.gray
        searchIcon.contentMode = .center
        searchIcon.isAccessibilityElement = false
        searchIcon.frame = CGRect(x: 0, y: 0, width: 36, height: 20)
        searchField.leftView = searchIcon
        searchField.leftViewMode = .always
        searchField.addTarget(self, action: #selector(searchTextChanged), for: .editingChanged)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        // Use the system's Shazam artwork (the same symbol as before). Fall
        // back to a recognition glyph if a particular symbol catalog lacks it.
        let recognitionIcon = UIImage(systemName: "shazam.logo.fill")
            ?? UIImage(systemName: "shazam.logo")
            ?? UIImage(systemName: "waveform")
        listenButton.setImage(recognitionIcon, for: .normal)
        listenButton.setPreferredSymbolConfiguration(
            UIImage.SymbolConfiguration(pointSize: 20, weight: .regular), forImageIn: .normal)
        listenButton.accessibilityIdentifier = "song.listen"
        listenButton.isAccessibilityElement = true
        listenButton.contentHorizontalAlignment = .center
        listenButton.contentVerticalAlignment = .center
        listenButton.configuration = nil
        listenButton.bearyAddPressFeedback()
        updateListenButton()
        listenButton.addTarget(self, action: #selector(listen), for: .touchUpInside)
        listenButton.translatesAutoresizingMaskIntoConstraints = false
        dividerView.backgroundColor = BearyColors.surface2
        dividerView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.register(BearySongCell.self, forCellReuseIdentifier: "song")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = BearySheetChrome.listRowTwoLineMinHeight
        tableView.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = BearyDynamicType.captionFont()
        statusLabel.textColor = BearyColors.gray
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyView.configure(kind: .empty, title: NSLocalizedString("song.empty_hint", comment: ""),
                            subtitle: nil, iconName: "icon_music", actionTitle: nil)
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)
        searchRow.axis = .horizontal
        // One search surface, with the trailing action *inside* its rounded background.
        // The stack and text field use the inherited layout direction and UIKit's
        // native leading overlay and clear control.
        searchRow.alignment = .center
        searchRow.spacing = 0
        searchRow.backgroundColor = BearyColors.surface2
        searchRow.layer.cornerRadius = BearyCorners.groupedCard
        searchRow.layer.cornerCurve = .continuous
        searchRow.translatesAutoresizingMaskIntoConstraints = false
        searchRow.addArrangedSubview(searchField)
        searchRow.addArrangedSubview(listenButton)
        let fieldHeight = searchField.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize)
        searchHeight = fieldHeight
        view.addSubview(searchRow)
        view.addSubview(dividerView)
        view.addSubview(statusLabel)
        view.addSubview(tableView)
        view.addSubview(emptyView)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: BearySpace.sm),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.lg),
            searchRow.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: BearySpace.sm),
            searchRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            searchRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            fieldHeight,
            listenButton.heightAnchor.constraint(equalToConstant: BearyHit44.minSize),
            listenButton.widthAnchor.constraint(equalToConstant: BearyHit44.minSize),
            dividerView.topAnchor.constraint(equalTo: searchRow.bottomAnchor, constant: BearySpace.xs),
            dividerView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            dividerView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            dividerView.heightAnchor.constraint(equalToConstant: 1),
            statusLabel.topAnchor.constraint(equalTo: dividerView.bottomAnchor, constant: BearySpace.sm),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            tableView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: BearySpace.xs),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            emptyView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyView.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
            emptyView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.lg),
            emptyView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.lg),
        ])
        updateSearchRowLayout()
        showRecent()
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.didBecomeActiveNotification,
                     UIScene.didEnterBackgroundNotification, AVAudioSession.interruptionNotification,
                     .bearyUserDidChange, BearyDiaryLock.revealClearedNotification,
                     BearyAPI.authEpochDidChange, // local-first: allow observe local session invalidation only
                     BearyLocalClearDurableState.didBeginNotification, .bearyLocalDataDidClear] {
            NotificationCenter.default.addObserver(self, selector: #selector(checkPresentation(_:)), name: name, object: nil)
        }
    }

    /// The symbol stays a single 44-point action; AX grows the field vertically
    /// rather than ejecting the symbol to a second row.
    private func updateSearchRowLayout() {
        searchField.font = BearyDynamicType.secondaryFont()
        searchHeight?.constant = max(BearyHit44.minSize, ceil(searchField.font?.lineHeight ?? 0) + BearySpace.md)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if isViewLoaded, previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            updateSearchRowLayout()
        }
    }

    /// 悬浮中高六成；开始搜索展开八成八（v4）。
    func updatePreferredContentSize(extraBottomInset: CGFloat) {
        let screenHeight = view.window?.bounds.height ?? UIScreen.main.bounds.height
        let width = BearySystemSheet.sheetWidth(for: self)
        BearySystemSheet.applyPreferredContentSize(
            CGSize(width: width, height: screenHeight * heightRatio), for: self)
    }

    private func setHeightRatio(_ ratio: CGFloat) {
        guard heightRatio != ratio else { return }
        heightRatio = ratio
        updatePreferredContentSize(extraBottomInset: 0)
    }

    func textFieldDidBeginEditing(_ textField: UITextField) { setHeightRatio(0.88) }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        cancelRequests()
    }

    @objc private func checkPresentation(_ note: Notification) {
        guard isCurrentPresentation() else { cancelRequests(); return }
        if note.name == UIApplication.didEnterBackgroundNotification
            || (note.name == UIScene.didEnterBackgroundNotification && note.object as? UIScene === view.window?.windowScene)
            || note.name == BearyDiaryLock.revealClearedNotification
            || note.name == .bearyLocalDataDidClear || note.name == BearyLocalClearDurableState.didBeginNotification
            || note.name == .bearyUserDidChange || note.name == BearyAPI.authEpochDidChange {
            cancelRequests()
            return
        }
        guard shazamSession != nil else { return }
        if (note.name == AVAudioSession.interruptionNotification && audioEngine?.isRunning == false)
            || AVAudioApplication.shared.recordPermission == .denied {
            stopListening()
        }
    }

    private func cancelRequests() {
        searchTask?.cancel()
        searchTask = nil
        for case let cell as BearySongCell in tableView.visibleCells { cell.playButton.cancelRequests() }
        stopListening()
    }

    private func showRecent() {
        songs = BearySongStore.recent()
        statusLabel.text = songs.isEmpty ? nil : NSLocalizedString("song.recent", comment: "")
        emptyView.isHidden = !songs.isEmpty
        tableView.reloadData()
    }

    @objc private func searchTextChanged() {
        cancelRequests()
        guard canInteract else { return }
        let term = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { showRecent(); return }
        emptyView.isHidden = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, self?.canInteract == true else { return }
            do {
                let found = try await Self.searchCatalog(term: term) { [weak self] in self?.canInteract == true }
                await MainActor.run {
                    guard !Task.isCancelled, self?.canInteract == true else { return }
                    self?.songs = found
                    self?.statusLabel.text = found.isEmpty
                        ? NSLocalizedString("song.no_results", comment: "") : nil
                    self?.tableView.reloadData()
                }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled, self?.canInteract == true else { return }
                    self?.songs = []
                    self?.statusLabel.text = NSLocalizedString("song.search_failed", comment: "")
                    self?.tableView.reloadData()
                }
            }
        }
    }

    /// 目录搜索走 iTunes Search 公开接口：不依赖 MusicKit App 服务/授权/订阅，
    /// 返回封面、预览音频与 Apple Music 链接。country=CN 的 iTunes 目录恒为空
    /// （实测 2026-12-23），地区为 CN 时直接跳过，按语言兜底到 TW/HK/US。
    private struct ITunesResponse: Decodable {
        struct Item: Decodable {
            var trackId: Int?
            var trackName: String?
            var artistName: String?
            var artworkUrl100: String?
            var previewUrl: String?
            var trackViewUrl: String?
        }
        var results: [Item]
    }

    private static func searchCatalog(term: String, session: URLSession = .shared,
                                      isCurrent: () -> Bool) async throws -> [BearySong] {
        let countries = BearySongCatalogLogic.countries(
            region: Locale.current.region?.identifier,
            language: Locale.current.language.languageCode?.identifier)
        var lastError: Error?
        for country in countries {
            // 已取消就不再进下一个国别，取消错误上抛给调用方。
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            var components = URLComponents(string: "https://itunes.apple.com/search")! // local-first: allow song catalog search
            components.queryItems = [
                URLQueryItem(name: "term", value: term),
                URLQueryItem(name: "media", value: "music"),
                URLQueryItem(name: "entity", value: "song"),
                URLQueryItem(name: "country", value: country),
                URLQueryItem(name: "limit", value: "20"),
            ]
            guard let url = components.url else { continue }
            do {
                let (data, response) = try await session.data(from: url) // local-first: allow explicit catalog search
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    throw URLError(.badServerResponse)
                }
                let decoded = try JSONDecoder().decode(ITunesResponse.self, from: data)
                let found = decoded.results.compactMap { item -> BearySong? in
                    guard let title = item.trackName else { return nil }
                    return BearySong(id: item.trackId.map(String.init) ?? title, title: title,
                                     artist: item.artistName ?? "",
                                     artworkURL: item.artworkUrl100,
                                     previewURL: item.previewUrl,
                                     appleMusicURL: item.trackViewUrl)
                }
                if !found.isEmpty { return found }
            } catch {
                if BearySongCatalogLogic.isCancellation(error) { throw error }
                try Task.checkCancellation()
                lastError = error
            }
        }
        if let lastError { throw lastError }
        return []
    }

    // MARK: - ShazamKit 听歌

    private func updateListenButton() {
        let title = shazamSession == nil
            ? NSLocalizedString("song.listen", comment: "")
            : NSLocalizedString("song.listening", comment: "")
        listenButton.accessibilityLabel = title
        listenButton.tintColor = shazamSession == nil ? BearyColors.ink : BearyColors.deepOrangeText
    }

    @objc private func listen() {
        guard canInteract, AVAudioApplication.shared.recordPermission != .denied else {
            stopListening()
            return
        }
        cancelRequests()
        let session = SHSession()
        session.delegate = self
        shazamSession = session
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                finishListening(session)
                return
            }
            input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, time in
                session.matchStreamingBuffer(buffer, at: time)
            }
            audioEngine = engine
            NotificationCenter.default.addObserver(self, selector: #selector(engineChanged(_:)),
                                                   name: .AVAudioEngineConfigurationChange, object: engine)
            try engine.start()
        } catch {
            finishListening(session)
        }
    }

    // Configuration changes arrive on the engine queue. Tear down only after leaving it.
    @objc nonisolated private func engineChanged(_ note: Notification) {
        guard let engine = note.object as? AVAudioEngine else { return }
        DispatchQueue.main.async { [weak self, weak engine] in
            guard let engine, self?.audioEngine === engine, !engine.isRunning else { return }
            self?.stopListening()
        }
    }

    private func stopListening() {
        if let session = shazamSession { finishListening(session) }
    }

    // A fresh SHSession is the identity of one attempt, even for the same song.
    private func finishListening(_ session: SHSession, song: BearySong? = nil) {
        guard shazamSession === session else { return }
        session.delegate = nil
        if let engine = audioEngine {
            NotificationCenter.default.removeObserver(self, name: .AVAudioEngineConfigurationChange, object: engine)
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
        shazamSession = nil
        guard let song, canInteract else { return }
        emptyView.isHidden = true
        statusLabel.text = nil
        songs = [song]
        tableView.reloadData()
    }

    nonisolated func session(_ session: SHSession, didFind match: SHMatch) {
        let song = match.mediaItems.first.flatMap { item -> BearySong? in
            guard let title = item.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return BearySong(id: item.appleMusicID ?? title, title: title,
                               artist: item.artist ?? "",
                               artworkURL: item.artworkURL?.absoluteString,
                               previewURL: nil,
                               appleMusicURL: item.appleMusicURL?.absoluteString)
        }
        DispatchQueue.main.async { [weak self] in
            self?.finishListening(session, song: song)
        }
    }

    nonisolated func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            self?.finishListening(session)
        }
    }

    // MARK: - 列表

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { songs.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "song", for: indexPath) as! BearySongCell
        let song = songs[indexPath.row]
        cell.titleLabel.text = song.title
        cell.artistLabel.text = song.artist
        cell.playButton.bind(song: song, showsTransportIcon: true)
        cell.artworkView.tintColor = BearyColors.gray
        cell.artworkView.image = cell.playButton.cachedArtwork()
            ?? BearyIconImages.image(named: "icon_music", pointSize: 24)
        cell.playButton.tag = indexPath.row
        cell.playButton.removeTarget(nil, action: nil, for: .allEvents)
        cell.playButton.addTarget(self, action: #selector(pickerPrimaryTap(_:)), for: .touchUpInside)
        cell.playButton.installArtworkAction { [weak self] button in self?.playTapped(button, artworkOnly: true) }
        return cell
    }

    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        (cell as? BearySongCell)?.playButton.cancelRequests()
    }

    @objc private func pickerPrimaryTap(_ sender: BearySongPlaybackButton) {
        playTapped(sender, artworkOnly: false)
    }

    private func playTapped(_ sender: BearySongPlaybackButton, artworkOnly: Bool) {
        guard canInteract, sender.admitsTap, songs.indices.contains(sender.tag), let song = sender.boundSong,
              songs[sender.tag] == song else { return }
        let action = BearySongTapAction(song: song, transport: BearySongPlayer.shared.action(for: song),
                                        artworkOnly: artworkOnly)
        action.perform(load: {
            sender.artwork.loadOnTap(song.artworkURL, isCurrent: { [weak self, weak sender] in
                guard let self, let sender else { return false }
                return self.canInteract && sender.admitsTap && sender.boundSong == song
                    && self.songs.indices.contains(sender.tag) && self.songs[sender.tag] == song
            }) { [weak sender] image in
                (sender?.pickerArtworkHitView as? UIImageView)?.image = image
            }
        }, transport: {
            stopListening()
            sender.previewRequest = BearySongPlayer.shared.toggle(song)
        })
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard canInteract, songs.indices.contains(indexPath.row) else { return }
        cancelRequests()
        BearySongStore.recordRecent(songs[indexPath.row])
        onPick?(songs[indexPath.row])
        dismiss(animated: true)
    }
}

extension BearyComposerViewController {
    func loadOriginalEditSongIfNeeded() {
        guard isEditMode, originalEditSong == nil, editDocumentClearIsCurrent,
              !isEditOriginMismatch(), let entryID = editingEntry?.id,
              let baseline = BearyPublishedSongStore.read(entryID: entryID) else { return }
        originalEditSong = baseline
        if editSongIntent == nil { selectedSong = baseline.song }
    }

    private func acceptsSongAction(_ scope: MetadataScope, generation: Int, entryID: String?) -> Bool {
        metadataPickerGeneration == generation && acceptsMetadata(scope)
            && editingEntry?.id == entryID && viewIfLoaded?.window != nil
            && (editingEntry.map { !$0.isFaceLocked || BearyDiaryLock.isRevealed(entry: $0) } ?? true)
            && !isMovingFromParent && parent?.isBeingDismissed != true
            && navigationController?.isBeingDismissed != true
    }

    @objc func didTapSongTool() {
        songMetaButton.stopPreview()
        let scope = currentMetadataScope()
        guard acceptsMetadata(scope), viewIfLoaded?.window != nil else { return }
        metadataPickerGeneration &+= 1
        let generation = metadataPickerGeneration
        let entryID = editingEntry?.id
        let picker = BearySongPickerViewController()
        let isCurrent = { [weak self] in
            guard let self else { return false }
            return self.acceptsSongAction(scope, generation: generation, entryID: entryID)
        }
        picker.isCurrentPresentation = isCurrent
        picker.onPick = { [weak self] song in
            guard isCurrent() else { return }
            self?.setSelectedSong(song)
        }
        BearySystemSheet.present(picker, from: self)
    }

    private func setSelectedSong(_ song: BearySong?) {
        guard acceptsMetadata(currentMetadataScope()) else { return }
        metadataPickerGeneration &+= 1
        if isEditMode {
            loadOriginalEditSongIfNeeded()
            guard var baseline = originalEditSong else {
                showAlert(message: NSLocalizedString("composer.save_failed_retry", comment: ""))
                return
            }
            // Rebase only an exact previous operation, never a matching value
            // produced by a different writer or an intervening ABA.
            if let previous = editSongIntent,
               let live = BearyPublishedSongStore.read(entryID: editingEntry?.id),
               previous.isCompleted(by: live) {
                baseline = live
                originalEditSong = live
            }
            editSongIntent = song == baseline.song ? nil :
                BearyEditSongIntent(original: baseline.song, desired: song, expectedVersion: baseline.version)
        }
        selectedSong = song
        editorEditVersion += 1
        if isEditMode || hasEditorContent() { scheduleDraftSave() }
        refreshMetaRow()
        updatePublishState()
    }

    @objc func didTapSongMeta() {
        songMetaButton.stopPreview()
        let scope = currentMetadataScope()
        guard acceptsMetadata(scope), viewIfLoaded?.window != nil else { return }
        metadataPickerGeneration &+= 1
        let generation = metadataPickerGeneration
        let entryID = editingEntry?.id
        // Unified bottom sheet: a bare actionSheet without a popover anchor
        // crashes on iPad regular width; BearyConfirmSheet needs no anchor.
        BearyConfirmSheet.show(
            from: self,
            title: selectedSong?.title ?? "",
            message: selectedSong?.artist,
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("song.change", comment: ""), style: .default, handler: { [weak self] in
                    guard let self, self.acceptsSongAction(scope, generation: generation, entryID: entryID) else { return }
                    self.didTapSongTool()
                }),
                BearyConfirmSheet.Action(title: NSLocalizedString("common.delete", comment: ""), style: .destructive, handler: { [weak self] in
                    guard let self, self.acceptsSongAction(scope, generation: generation, entryID: entryID) else { return }
                    self.setSelectedSong(nil)
                }),
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
            ]
        )
    }

    #if DEBUG && targetEnvironment(simulator)
    func installSongPreviewProbeIfRequested() {
        guard BearyScreenshotSeed.isSeedEnabled,
              BearyScreenshotSeed.requestedPage == .composer,
              ProcessInfo.processInfo.arguments.contains("-BearySongPreviewProbe"),
              SessionManager.shared.currentUser?.id == BearyScreenshotSeed.seedUserId,
              view.viewWithTag(761933) == nil, !isEditMode else { return }
        // Local fixture is eight-bit zero-amplitude PCM silence; no recording,
        // external asset or user audio. Unique temp path per process and source.
        func silenceFile(seconds: Int, name: String) -> URL? {
            let rate = 8000
            let size = seconds * rate
            var data = Data()
            func ascii(_ text: String) { data.append(contentsOf: text.utf8) }
            func le(_ value: UInt32, bytes: Int) {
                for shift in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (shift * 8))) }
            }
            ascii("RIFF"); le(UInt32(36 + size), bytes: 4); ascii("WAVEfmt ")
            le(16, bytes: 4); le(1, bytes: 2); le(1, bytes: 2)
            le(UInt32(rate), bytes: 4); le(UInt32(rate), bytes: 4)
            le(1, bytes: 2); le(8, bytes: 2); ascii("data"); le(UInt32(size), bytes: 4)
            data.append(Data(repeating: 128, count: size))
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("beary-song-probe-\(UUID().uuidString)-\(name).wav")
            do { try data.write(to: url, options: .atomic); return url }
            catch { return nil }
        }
        guard let first = silenceFile(seconds: 24, name: "a"),
              let second = silenceFile(seconds: 8, name: "b") else { return }
        let invalid = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-song-probe-\(UUID().uuidString)-bad.wav")
        try? Data([0, 1, 2, 3]).write(to: invalid, options: .atomic)
        func show(_ url: URL?, title: String) {
            selectedSong = BearySong(id: "probe-same-id", title: title, artist: "Synthetic silence",
                                     artworkURL: nil, previewURL: url?.absoluteString, appleMusicURL: nil)
            refreshMetaRow()
        }
        show(first, title: "Probe A")
        let digest = UILabel()
        digest.text = BearyComposerSongSelectionControl.probeGeometry()
        digest.accessibilityIdentifier = "beary.songProbe.geometry"
        digest.numberOfLines = 0
        digest.font = BearyDynamicType.captionFont()
        let terminal = UILabel()
        terminal.text = "·"
        terminal.isAccessibilityElement = true
        terminal.accessibilityIdentifier = "beary.songProbe.terminal"
        terminal.font = BearyDynamicType.captionFont()
        BearySongPlayer.shared.probeTerminalLabel = terminal
        BearySongPlayer.shared.setProbeTerminal(.none)
        let panel = UIStackView(arrangedSubviews: [digest, terminal])
        panel.tag = 761933
        panel.axis = .vertical
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.backgroundColor = BearyColors.surface2
        for (id, title, url) in [("A", "Probe A", first as URL?), ("B", "Probe B", second as URL?),
                                  ("bad", "Probe bad", invalid as URL?), ("none", "Probe none", nil)] {
            let button = UIButton(type: .system)
            button.setTitle(title, for: .normal)
            button.accessibilityIdentifier = "beary.songProbe.\(id)"
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                BearySongPlayer.shared.setProbeTerminal(.none)
                self.selectedSong = BearySong(id: "probe-same-id", title: title, artist: "Synthetic silence",
                                               artworkURL: nil, previewURL: url?.absoluteString, appleMusicURL: nil)
                self.refreshMetaRow()
            }, for: .touchUpInside)
            panel.addArrangedSubview(button)
        }
        let cancel = UIButton(type: .system)
        cancel.setTitle(NSLocalizedString("common.cancel", comment: ""), for: .normal)
        cancel.accessibilityIdentifier = "beary.songProbe.cancel"
        cancel.addAction(UIAction { [weak self] _ in self?.songMetaButton.stopPreview() }, for: .touchUpInside)
        panel.addArrangedSubview(cancel)
        view.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 60),
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
        ])
    }
    #endif

    /// 独立歌曲行：不借用 meta 横滚空间；空选择不占位。
    func refreshSongMeta() {
        guard songMetaButton.superview != nil else { return }
        let scope = currentMetadataScope()
        songMetaButton.bind(song: selectedSong, generation: draftDocumentIdentity.generation,
                            mayPreview: { [weak self] in
            guard let self else { return false }
            return self.acceptsMetadata(scope) && self.viewIfLoaded?.window != nil
                && (self.editingEntry.map { !$0.isFaceLocked || BearyDiaryLock.isRevealed(entry: $0) } ?? true)
        }) { [weak self] song, generation in
            guard let self else { return false }
            return self.draftDocumentIdentity.matches(generation) && self.selectedSong == song
        }
    }
}

extension BearyTimelineCell {
    @objc func timelinePrimaryTap(_ sender: BearySongPlaybackButton) {
        songTapped(sender, artworkOnly: false)
    }

    func songTapped(_ sender: BearySongPlaybackButton, artworkOnly: Bool) {
        guard sender.boundEntryID != nil, sender.admitsTap, sender.isDescendant(of: self),
              let entryID = displayedEntryId, entryID == sender.boundEntryID,
              footerRenderedOwner == nil || footerRenderedOwner == BearyBookmarkStore.currentOwner(),
              !isLockFoamActive, let song = sender.boundSong,
              BearySongStore.song(entryId: entryID) == song else { return }
        let action = BearySongTapAction(song: song, transport: BearySongPlayer.shared.action(for: song),
                                        artworkOnly: artworkOnly)
        action.perform(load: {
            sender.artwork.loadOnTap(song.artworkURL, isCurrent: { [weak self, weak sender] in
                guard let self, let sender else { return false }
                return sender.admitsTap && sender.isDescendant(of: self) && !self.isLockFoamActive
                    && (self.footerRenderedOwner == nil || self.footerRenderedOwner == BearyBookmarkStore.currentOwner())
                    && self.displayedEntryId == entryID && sender.boundEntryID == entryID
                    && sender.boundSong == song && BearySongStore.song(entryId: entryID) == song
            }) { [weak sender] image in
                sender?.setImage(image, for: .normal)
            }
        }, transport: {
            sender.previewRequest = BearySongPlayer.shared.toggle(song)
        })
    }
}

