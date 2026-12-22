import AVFoundation
import MusicKit
import ShazamKit
import UIKit

/// 这一天的歌（2026-12-23 Li 定，借 Boop 轻版）：歌是元信息不进正文，
/// 本地 sidecar 按 entryId 存（同语音/日记本口径，只写本地不动 Entry）；
/// 新建期挂 pending 键，发布成功 adopt 到真 entryId。
struct BearySong: Codable, Equatable {
    var id: String
    var title: String
    var artist: String
    var artworkURL: String?
    var previewURL: String?
    var appleMusicURL: String?
}

enum BearySongStore {
    private static let key = "beary.song.byEntry.v1"
    static let pendingId = "__pending__"

    private static func loadAll() -> [String: BearySong] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let dict = try? JSONDecoder().decode([String: BearySong].self, from: data) else { return [:] }
        return dict
    }

    static func song(entryId: String?) -> BearySong? {
        guard let entryId, !entryId.isEmpty else { return nil }
        return loadAll()[entryId]
    }

    static func set(_ song: BearySong?, entryId: String) {
        var dict = loadAll()
        dict[entryId] = song
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func adoptPending(toEntryId entryId: String) {
        var dict = loadAll()
        guard let song = dict.removeValue(forKey: pendingId) else { return }
        dict[entryId] = song
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// 点封面直接播：有预览音频播预览，没有就打开 Apple Music。
/// 不写「试听」字样（Li 2026-12-23 定），播/停只换图标。
final class BearySongPlayer {
    static let shared = BearySongPlayer()
    private var player: AVPlayer?
    private(set) var playingId: String?
    var onChange: (() -> Void)?

    func toggle(_ song: BearySong) {
        if playingId == song.id {
            stop()
            return
        }
        guard let raw = song.previewURL, let url = URL(string: raw) else {
            if let raw = song.appleMusicURL, let url = URL(string: raw) {
                UIApplication.shared.open(url)
            }
            return
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        player = AVPlayer(url: url)
        playingId = song.id
        NotificationCenter.default.addObserver(self, selector: #selector(didEnd),
                                               name: .AVPlayerItemDidPlayToEndTime,
                                               object: player?.currentItem)
        player?.play()
        onChange?()
    }

    func stop() {
        player?.pause()
        player = nil
        playingId = nil
        onChange?()
    }

    @objc private func didEnd() { stop() }
}

extension UIImageView {
    func bearyLoadSongArtwork(_ raw: String?) {
        image = BearyIconImages.image(named: "icon_music", pointSize: 24)
        tintColor = BearyColors.gray
        guard let raw, let url = URL(string: raw) else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in // local-first: allow song search/artwork
            guard let data, let img = UIImage(data: data) else { return }
            DispatchQueue.main.async { self?.image = img }
        }.resume()
    }
}

/// 选歌页：搜歌列表（封面＋歌名＋播放钮，点播、点行选歌）＋
/// ShazamKit 听周围的歌。选中回编辑器挂 meta 行。
final class BearySongPickerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate, SHSessionDelegate {
    var onPick: ((BearySong) -> Void)?
    private var songs: [BearySong] = []
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let searchBar = UISearchBar()
    private let listenButton = UIButton(type: .system)
    private var searchTask: Task<Void, Never>?
    private var shazamSession: SHSession?
    private var audioEngine: AVAudioEngine?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        title = NSLocalizedString("song.of_day", comment: "")
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: BearyIconImages.image(named: "icon_close", pointSize: 20),
            style: .plain, target: self, action: #selector(close))
        searchBar.placeholder = NSLocalizedString("song.search_placeholder", comment: "")
        searchBar.delegate = self
        searchBar.translatesAutoresizingMaskIntoConstraints = false
        listenButton.setImage(BearyIconImages.image(named: "icon_music", pointSize: 20), for: .normal)
        listenButton.setTitle(NSLocalizedString("song.listen", comment: ""), for: .normal)
        listenButton.tintColor = BearyColors.ink
        listenButton.setTitleColor(BearyColors.ink, for: .normal)
        listenButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        listenButton.addTarget(self, action: #selector(listen), for: .touchUpInside)
        listenButton.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.backgroundColor = .clear
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(searchBar)
        view.addSubview(listenButton)
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            searchBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            listenButton.topAnchor.constraint(equalTo: searchBar.bottomAnchor, constant: BearySpace.sm),
            listenButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            listenButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            tableView.topAnchor.constraint(equalTo: listenButton.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        BearySongPlayer.shared.onChange = { [weak self] in self?.tableView.reloadData() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopListening()
    }

    @objc private func close() { dismiss(animated: true) }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        searchTask?.cancel()
        let term = searchText.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { songs = []; tableView.reloadData(); return }
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            _ = await MusicAuthorization.request()
            var request = MusicCatalogSearchRequest(term: term, types: [Song.self])
            request.limit = 20
            guard let response = try? await request.response(), !Task.isCancelled else { return }
            let found = response.songs.map { song in
                BearySong(id: song.id.rawValue, title: song.title, artist: song.artistName,
                          artworkURL: song.artwork?.url(width: 120, height: 120)?.absoluteString,
                          previewURL: song.previewAssets?.first?.url?.absoluteString,
                          appleMusicURL: song.url?.absoluteString)
            }
            await MainActor.run { self?.songs = found; self?.tableView.reloadData() }
        }
    }

    // MARK: - ShazamKit 听歌

    @objc private func listen() {
        listenButton.setTitle(NSLocalizedString("song.listening", comment: ""), for: .normal)
        let session = SHSession()
        session.delegate = self
        shazamSession = session
        let engine = AVAudioEngine()
        audioEngine = engine
        try? AVAudioSession.sharedInstance().setCategory(.record, mode: .measurement)
        try? AVAudioSession.sharedInstance().setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, time in
            session.matchStreamingBuffer(buffer, at: time)
        }
        try? engine.start()
    }

    private func stopListening() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        shazamSession = nil
    }

    func session(_ session: SHSession, didFind match: SHMatch) {
        guard let item = match.mediaItems.first, let title = item.title else { return }
        let song = BearySong(id: item.appleMusicID ?? title, title: title,
                             artist: item.artist ?? "",
                             artworkURL: item.artworkURL?.absoluteString,
                             previewURL: nil,
                             appleMusicURL: item.appleMusicURL?.absoluteString)
        DispatchQueue.main.async { [weak self] in
            self?.stopListening()
            self?.songs = [song]
            self?.tableView.reloadData()
        }
    }

    func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            self?.stopListening()
            self?.listenButton.setTitle(NSLocalizedString("song.listen", comment: ""), for: .normal)
        }
    }

    // MARK: - 列表

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { songs.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "song")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "song")
        let song = songs[indexPath.row]
        cell.backgroundColor = .clear
        cell.textLabel?.text = song.title
        cell.textLabel?.font = BearyDynamicType.secondaryFont()
        cell.textLabel?.textColor = BearyColors.ink
        cell.detailTextLabel?.text = song.artist
        cell.detailTextLabel?.font = BearyDynamicType.captionFont()
        cell.detailTextLabel?.textColor = BearyColors.gray
        cell.imageView?.bearyLoadSongArtwork(song.artworkURL)
        cell.imageView?.layer.cornerRadius = BearyCorners.small
        cell.imageView?.clipsToBounds = true
        let playing = BearySongPlayer.shared.playingId == song.id
        let play = UIButton(type: .system)
        play.setImage(BearyIconImages.image(named: playing ? "icon_pause" : "icon_play", pointSize: 28), for: .normal)
        play.tintColor = BearyColors.ink
        play.tag = indexPath.row
        play.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        play.addTarget(self, action: #selector(playTapped(_:)), for: .touchUpInside)
        cell.accessoryView = play
        return cell
    }

    @objc private func playTapped(_ sender: UIButton) {
        guard songs.indices.contains(sender.tag) else { return }
        BearySongPlayer.shared.toggle(songs[sender.tag])
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        onPick?(songs[indexPath.row])
        dismiss(animated: true)
    }
}

extension BearyComposerViewController {
    @objc func didTapSongTool() {
        let picker = BearySongPickerViewController()
        picker.onPick = { [weak self] song in self?.setSelectedSong(song) }
        let nav = UINavigationController(rootViewController: picker)
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: true)
    }

    func setSelectedSong(_ song: BearySong?) {
        selectedSong = song
        BearySongStore.set(song, entryId: editingEntry?.id ?? BearySongStore.pendingId)
        refreshMetaRow()
    }

    @objc func didTapSongMeta() {
        let sheet = UIAlertController(title: selectedSong?.title, message: selectedSong?.artist, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: NSLocalizedString("song.change", comment: ""), style: .default) { [weak self] _ in
            self?.didTapSongTool()
        })
        sheet.addAction(UIAlertAction(title: NSLocalizedString("common.delete", comment: ""), style: .destructive) { [weak self] _ in
            self?.setSelectedSong(nil)
        })
        sheet.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        present(sheet, animated: true)
    }

    /// meta 行歌 pill 刷新：有歌显封面＋歌名，无歌隐藏不占位。
    func refreshSongMeta() {
        guard let song = selectedSong else {
            songMetaButton.isHidden = true
            return
        }
        songMetaButton.isHidden = false
        songMetaButton.setTitle(song.title, for: .normal)
        songMetaButton.accessibilityLabel = String(format: NSLocalizedString("song.title_artist_format", comment: ""), song.title, song.artist)
        if let raw = song.artworkURL, let url = URL(string: raw) {
            URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in // local-first: allow song search/artwork
                guard let data, let img = UIImage(data: data) else { return }
                DispatchQueue.main.async {
                    self?.songMetaButton.setImage(img.withRenderingMode(.alwaysOriginal), for: .normal)
                }
            }.resume()
        } else {
            songMetaButton.setImage(BearyIconImages.image(named: "icon_music", pointSize: 15), for: .normal)
        }
    }
}

extension BearyTimelineCell {
    @objc func songTapped() {
        guard let song = BearySongStore.song(entryId: displayedEntryId) else { return }
        BearySongPlayer.shared.toggle(song)
    }
}
