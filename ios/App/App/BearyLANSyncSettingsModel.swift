import Foundation
import Network

// ===== 局域网同步设置模型（LAN piece 3）=====
// 设置专页的逻辑层：会话持有、配对流程状态机、同步状态存取与文案组合。
// 本文件只依赖 Foundation + Network + piece 1 的传输/配对类型，
// 不碰任何 UIKit——测试 target 直接编它（见 BearyLANSyncSettingsTests）。
// 文案一律走 Localizable.xcstrings（settings.lan_sync.*），
// 日期由调用方先用 BearyText.monthDayHourMinuteFormatter 排成串再传进来，
// 本文件不直接碰日期格式（测试 target 里没有 BearyText）。

// MARK: - 会话持有（App 内唯一的 BearyLANSync 实例）

/// BearyLANSync 的最小会话口径：起停 + 在线状态 + 对端上下线。
/// 路由片复用同一持有（起停与选路走同一实例，不另起第二份监听/浏览）。
protocol BearyLANSyncSessioning: AnyObject {
    var isAvailable: Bool { get }
    var onAvailabilityChanged: ((Bool) -> Void)? { get set }
    var onPeerConnected: ((BearyLANSync.PeerInfo) -> Void)? { get set }
    var onPeerDisconnected: ((String) -> Void)? { get set }
    func start(accountId: Int)
    func stop()
}

/// App 内唯一的 LAN 会话：同一账号只建一个 BearyLANSync 实例，
/// 切号时停旧的、建新的；开关关了只停监听/浏览，不丢配对记录。
final class BearyLANSyncSession: BearyLANSyncSessioning {
    static let shared = BearyLANSyncSession()

    private var sync: BearyLANSync?
    private var accountId: Int?

    var onAvailabilityChanged: ((Bool) -> Void)?
    var onPeerConnected: ((BearyLANSync.PeerInfo) -> Void)?
    var onPeerDisconnected: ((String) -> Void)?

    var isAvailable: Bool { sync?.isAvailable ?? false }

    private init() {}

    func start(accountId: Int) {
        if self.accountId != accountId || sync == nil {
            let fresh = BearyLANSync(
                accountId: accountId,
                peerServer: BearyLANLocalStoreServer(accountId: accountId),
                requiresEnabledPreference: true
            )
            fresh.onAvailabilityChanged = { [weak self] available in
                self?.onAvailabilityChanged?(available)
            }
            fresh.onPeerConnected = { [weak self] info in
                self?.onPeerConnected?(info)
            }
            fresh.onPeerDisconnected = { [weak self] peerDeviceId in
                self?.onPeerDisconnected?(peerDeviceId)
            }
            sync?.stop()
            sync = fresh
            self.accountId = accountId
        }
        sync?.start()
    }

    func stop() {
        let old = sync
        sync = nil
        accountId = nil
        old?.stop()
    }
}

// MARK: - 游客局域网身份

/// 游客局域网同步的本地身份（Li 2026-12-08 定：不登录也能用局域网同步）。
/// 局域网全栈只认 accountId：配对 PSK、本地桶、日记/回收站同步轮次都按它分桶，
/// 游客没有账号就用这个哨兵——两台游客设备都是 -1，握手时 accountId 对得上就能配对。
/// 服务端用户 id 恒为正数，-1 永不撞号；服务器同步仍要登录，只放开局域网这一路。
/// 本地游客哨兵的唯一定义：SessionManager.localAccountId 引用
/// 这里（本文件在 App 与测试两个 target 里，SessionManager 只在
/// App target，反向引用会让测试 target 编不过）。
enum BearyGuestLANIdentity {
    static let accountId = -1
}

// MARK: - 同步状态存取（上次局域网同步，按对端记）

/// 上次局域网同步时间：按（账号，对端设备）记，路由片在 LAN 同步
/// 完成/失败时调 noteSyncCompleted / noteSyncFailed 写，设置页只读。
/// 云同步的上次时间不走这里（BearyEntrySync.lastCombinedSyncDate）。
/// 失败只记时间不记原因——原因由 BearyEntrySync 的失败腿即时给出。
final class BearyLANSyncStatusStore {
    private struct PeerStatus: Codable {
        var lastSyncMs: Double?
        var lastFailureMs: Double?
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private static func key(accountId: Int) -> String {
        "beary.lan.sync-status.\(accountId)"
    }

    private func load(accountId: Int) -> [String: PeerStatus] {
        guard let data = defaults.data(forKey: Self.key(accountId: accountId)),
              let decoded = try? JSONDecoder().decode([String: PeerStatus].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func save(_ map: [String: PeerStatus], accountId: Int) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: Self.key(accountId: accountId))
    }

    func noteSyncCompleted(accountId: Int, peerDeviceId: String, date: Date = Date()) {
        var map = load(accountId: accountId)
        var status = map[peerDeviceId] ?? PeerStatus()
        status.lastSyncMs = date.timeIntervalSince1970 * 1000
        map[peerDeviceId] = status
        save(map, accountId: accountId)
    }

    func noteSyncFailed(accountId: Int, peerDeviceId: String, date: Date = Date()) {
        var map = load(accountId: accountId)
        var status = map[peerDeviceId] ?? PeerStatus()
        status.lastFailureMs = date.timeIntervalSince1970 * 1000
        map[peerDeviceId] = status
        save(map, accountId: accountId)
    }

    func lastSyncDate(accountId: Int, peerDeviceId: String) -> Date? {
        guard let ms = load(accountId: accountId)[peerDeviceId]?.lastSyncMs else { return nil }
        return Date(millisecondsSince1970: ms)
    }

    func lastFailureDate(accountId: Int, peerDeviceId: String) -> Date? {
        guard let ms = load(accountId: accountId)[peerDeviceId]?.lastFailureMs else { return nil }
        return Date(millisecondsSince1970: ms)
    }

    /// 全局上次局域网同步：各对端里最晚的一次；一台都没同步过即 nil。
    func lastLANSyncDate(accountId: Int) -> Date? {
        load(accountId: accountId).values.compactMap { $0.lastSyncMs }.max().map {
            Date(millisecondsSince1970: $0)
        }
    }

    /// 取消配对时清掉该对端的状态，不留旧时间误显。
    func clear(accountId: Int, peerDeviceId: String) {
        var map = load(accountId: accountId)
        map.removeValue(forKey: peerDeviceId)
        save(map, accountId: accountId)
    }
}

// MARK: - 状态文案（纯组合，日期已由调用方排成串）

/// 局域网同步页的状态文案：只做 key 选择与占位符填充，不读盘、不读时间。
/// 测试里 NSLocalizedString 直接回 key 本身，断言按 key 判分支。
enum BearyLANSyncStatusText {

    static func neverSynced() -> String {
        NSLocalizedString("settings.lan_sync.never_synced", comment: "")
    }

    /// 同步中行：进度没来（路由片未接）时只显“正在通过局域网同步…”不带数字，
    /// 不编造百分比；进度到了再带 %d%%。
    static func syncingDetail(progress: Double?) -> String {
        guard let progress else {
            return NSLocalizedString("settings.lan_sync.syncing", comment: "")
        }
        let percent = Int((progress * 100).rounded())
        return String(
            format: NSLocalizedString("settings.lan_sync.syncing_progress", comment: ""),
            percent
        )
    }

    /// 设备行尾：在离线 + 上次时间两个维度拼一句，不撒谎——没同步过就写尚未同步。
    static func deviceDetail(online: Bool, lastSync: String?) -> String {
        switch (online, lastSync) {
        case (true, let text?):
            return String(
                format: NSLocalizedString("settings.lan_sync.device_online_last_sync", comment: ""),
                text
            )
        case (true, nil):
            return NSLocalizedString("settings.lan_sync.device_online_never", comment: "")
        case (false, let text?):
            return String(
                format: NSLocalizedString("settings.lan_sync.device_offline_last_sync", comment: ""),
                text
            )
        case (false, nil):
            return NSLocalizedString("settings.lan_sync.device_offline_never", comment: "")
        }
    }
}

// MARK: - 配对发现（加入方找正在显示配对码的设备）

/// 一个正在显示配对码的设备：endpoint 供 join 用，设备名取自
/// Bonjour 服务实例名，peerID 取自 TXT 记录（浏览须用
/// bonjourWithTXTRecord 才透传）。peerID 供扫码精确对上是哪台，
/// 同名多台也不用手选；取不到时为 nil，退回按名字对。
struct BearyLANPairingEndpoint: Hashable {
    var endpoint: NWEndpoint
    var deviceName: String?
    var peerID: String?

    init(endpoint: NWEndpoint, peerID: String? = nil) {
        self.endpoint = endpoint
        self.peerID = (peerID?.isEmpty == false) ? peerID : nil
        if case .service(let name, _, _, _) = endpoint {
            deviceName = name
        } else {
            deviceName = nil
        }
    }
}

/// 配对浏览口径：测试用假实现直接回 canned endpoints，不碰真网络。
protocol BearyLANPairingBrowsing: AnyObject {
    var onEndpointsChanged: (([BearyLANPairingEndpoint]) -> Void)? { get set }
    func start()
    func stop()
}

/// 真实现：浏览配对服务 _beary-pair._tcp（与同步服务分开，
/// 配对不打扰同步监听）；连上后调用方立刻停浏览（TN3213）。
final class BearyLANPairingBrowser: BearyLANPairingBrowsing {
    var onEndpointsChanged: (([BearyLANPairingEndpoint]) -> Void)?

    private var browser: NWBrowser?

    func start() {
        stop()
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(
                type: BearyLANPairingManager.pairingServiceType, domain: nil
            ),
            using: parameters
        )
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            let found = results
                .map { result -> BearyLANPairingEndpoint in
                    var peerID: String?
                    if case .bonjour(let txt) = result.metadata {
                        peerID = txt.dictionary[BearyLANConstants.txtPeerID]
                    }
                    return BearyLANPairingEndpoint(
                        endpoint: result.endpoint, peerID: peerID
                    )
                }
                .sorted { $0.endpoint.debugDescription < $1.endpoint.debugDescription }
            DispatchQueue.main.async { [weak self] in
                self?.onEndpointsChanged?(found)
            }
        }
        browser.stateUpdateHandler = { _ in }
        self.browser = browser
        browser.start(queue: BearyLANSync.queue)
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}

// MARK: - 配对流程状态机

/// 加入方 join 的默认走法：调 pairingManager.join。
/// 测试注入假实现，不建真连接。
typealias BearyLANJoinRunner = (
    _ code: String,
    _ endpoint: NWEndpoint,
    _ accountId: Int,
    _ completion: @escaping (Result<BearyLANPairingResult, BearyLANPairingError>) -> Void
) -> Void

/// 配对失败原因（供 sheet 选提示文案）。
enum BearyLANPairingFailure: Equatable {
    case malformedCode
    case handshakeFailed
    case timeout
    case codeVoided
    case noDeviceFound
}

/// 局域网同步页的 view-model：配对两端的状态机 + 设备列表 + 在线集合。
/// 状态变迁一律在主线程回调 onStateChanged，页面只管重刷；
/// 网络回调（浏览/join/失败计数）先跳主线程再改状态。
final class BearyLANSyncViewModel {

    enum PairingFlow: Equatable {
        case idle
        case browsingJoin
        case enteringCode(endpoints: [BearyLANPairingEndpoint])
        case joining(endpoint: BearyLANPairingEndpoint)
        case showingCode(code: String, failures: Int)
        case paired(deviceName: String?)
        case failed(BearyLANPairingFailure)
        case codeVoided
    }

    /// 找显示方浏览的超时：超时还没见到设备即报未找到，用户点重新查找再跑。
    static let browseTimeoutSeconds: TimeInterval = 10

    var onStateChanged: (() -> Void)?

    private(set) var flow: PairingFlow = .idle
    private(set) var pairedDevices: [BearyLANPairedDevice] = []
    private(set) var onlinePeerIDs: Set<String> = []
    private(set) var selectedJoinEndpoint: BearyLANPairingEndpoint?

    /// A scanned pairing code waiting for its device to be browsed.
    /// Cleared on cancel and once a join attempt starts, so a failed
    /// attempt never auto-retries against the attempt cap.
    private var pendingScannedPairing: BearyLANPairingQRPayload?
    /// 已扫到码、还在等设备被浏览到（sheet 据此明示等待，不静默）。
    var hasPendingScannedPairing: Bool { pendingScannedPairing != nil }

    /// 路由片喂的 LAN 同步进度（0…1）：未接前为 nil，状态行不带百分比。
    var lanSyncProgress: Double?

    /// 路由片的接线口：LAN 同步跑起来后按进度调，设置页状态行即带百分比。
    func noteLANSyncProgress(_ progress: Double?) {
        lanSyncProgress = progress
        emitStateChanged()
    }

    var isPeerOnline: Bool { session.isAvailable }

    let accountId: Int?
    /// 实际跑同步用的账号：登录用户用真号，游客用哨兵 -1。
    /// accountId 仍保留原始值（设置页据此判断是否切号重建 view-model）。
    var effectiveAccountId: Int { accountId ?? BearyGuestLANIdentity.accountId }
    let statusStore: BearyLANSyncStatusStore
    private let pairingManager: BearyLANPairingManager
    private let session: BearyLANSyncSessioning
    private let browserFactory: () -> BearyLANPairingBrowsing
    private let joinRunner: BearyLANJoinRunner?
    private var activeJoinAttempt: BearyLANJoinAttempt?
    private var browseTimeoutID = UUID()

    private var browser: BearyLANPairingBrowsing?
    private var browseTimeoutWorkItem: DispatchWorkItem?
    private var displaySession: BearyLANPairingSession?

    init(
        accountId: Int?,
        pairingManager: BearyLANPairingManager = .shared,
        session: BearyLANSyncSessioning = BearyLANSyncSession.shared,
        statusStore: BearyLANSyncStatusStore = BearyLANSyncStatusStore(),
        browserFactory: @escaping () -> BearyLANPairingBrowsing = { BearyLANPairingBrowser() },
        joinRunner: BearyLANJoinRunner? = nil
    ) {
        self.accountId = accountId
        self.pairingManager = pairingManager
        self.session = session
        self.statusStore = statusStore
        self.browserFactory = browserFactory
        self.joinRunner = joinRunner
        session.onAvailabilityChanged = { [weak self] _ in
            self?.onMain { self?.emitStateChanged() }
        }
        session.onPeerConnected = { [weak self] info in
            self?.onMain { [weak self] in
                self?.onlinePeerIDs.insert(info.peerDeviceId)
                self?.emitStateChanged()
            }
        }
        session.onPeerDisconnected = { [weak self] peerDeviceId in
            self?.onMain { [weak self] in
                self?.onlinePeerIDs.remove(peerDeviceId)
                self?.emitStateChanged()
            }
        }
        pairingManager.onPairingFailureCountChanged = { [weak self] count in
            self?.onMain { self?.handleFailureCountChanged(count) }
        }
        refreshDevices()
    }

    deinit {
        activeJoinAttempt?.cancel()
        browseTimeoutWorkItem?.cancel()
        browser?.stop()
    }

    private func retireJoinAttempt() {
        let attempt = activeJoinAttempt
        activeJoinAttempt = nil
        attempt?.cancel()
    }

    // MARK: - 开关

    /// 开关翻档：开即起会话（监听+浏览）、关即停；游客用哨兵 -1 起会话，
    /// 与登录用户同一路（Li 2026-12-08 定：不登录也能用局域网同步）。
    func applyEnabledChange(isOn: Bool) {
        if isOn {
            session.start(accountId: effectiveAccountId)
        } else {
            cancelJoining()
            session.stop()
            // 路由层自建的 LAN transport 是另一份实例：关开关须一并停掉，
            // 否则监听/浏览/自动同步照常（流程断点 10-3）。lanTransport
            // 本身也查开关，这里是立即停、不等下一轮 kick。
            BearySyncRouter.stopLANTransport(for: effectiveAccountId)
        }
        emitStateChanged()
    }

    /// 进页时补起：开关开着、App 重启后会话还没起，在此补起；
    /// 路由片接手启动时接线后本调用即多余、无害（start 幂等）。
    func ensureSessionStartedIfEnabled(isOn: Bool) {
        guard isOn else { return }
        applyEnabledChange(isOn: true)
    }

    // MARK: - 设备列表

    func refreshDevices() {
        pairedDevices = pairingManager.pairedDevices(accountId: effectiveAccountId)
        emitStateChanged()
    }

    func lastSyncDate(peerDeviceId: String) -> Date? {
        return statusStore.lastSyncDate(accountId: effectiveAccountId, peerDeviceId: peerDeviceId)
    }

    func lastLANSyncDate() -> Date? {
        return statusStore.lastLANSyncDate(accountId: effectiveAccountId)
    }

    /// Records the first-sync confirmation after a same-account
    /// discovery pairing, when the user opts into auto sync.
    func markFirstSyncConfirmed(peerDeviceId: String) {
        pairingManager.markFirstSyncConfirmed(peerDeviceId: peerDeviceId)
    }

    func unpair(peerDeviceId: String) {
        pairingManager.unpair(accountId: effectiveAccountId, peerDeviceId: peerDeviceId)
        statusStore.clear(accountId: effectiveAccountId, peerDeviceId: peerDeviceId)
        onlinePeerIDs.remove(peerDeviceId)
        refreshDevices()
    }

    // MARK: - 显示方：亮码

    /// 生成新码并开监听：旧码即作废（generateCode 的语义），
    /// 监听只接受拿新码来握手的对端。
    /// 终态（已配对/码作废/失败）复位回闲态：sheet 关掉后调，
    /// 同页再配一台不被 idle guard 静默挡下（流程断点 10-5）。
    func resetTerminalFlow() {
        switch flow {
        case .paired, .codeVoided, .failed:
            stopJoinBrowser()
            flow = .idle
            emitStateChanged()
        default:
            break
        }
    }

    func startDisplaying() {
        resetTerminalFlow()
        guard flow == .idle else { return }
        let code = pairingManager.generateCode()
        guard let session = pairingManager.startDisplaying(accountId: effectiveAccountId) else { return }
        displaySession = session
        session.onPaired = { [weak self] result in
            self?.onMain { [weak self] in
                guard let self else { return }
                self.displaySession = nil
                self.flow = .paired(deviceName: result.peerDeviceName)
                self.refreshDevices()
            }
        }
        flow = .showingCode(code: code.code, failures: pairingManager.pairingFailureCount)
        emitStateChanged()
    }

    /// 关掉亮码：停监听、释会话（不点的码不留监听占着配对槽位）。
    func cancelDisplaying() {
        guard case .showingCode = flow else { return }
        displaySession?.cancel()
        displaySession = nil
        flow = .idle
        emitStateChanged()
    }

    /// 显示方失败计数变迁：码被 5 次失败打作废时 currentCode 已空，
    /// 亮码页即收起、提示重新生成；其余情况只刷新失败次数。
    private func handleFailureCountChanged(_ count: Int) {
        guard case .showingCode(let code, _) = flow else { return }
        if pairingManager.currentCode == nil {
            displaySession = nil
            flow = .codeVoided
        } else {
            flow = .showingCode(code: code, failures: count)
        }
        emitStateChanged()
    }

    /// 亮码页的码（sheet 据 createdAt 算剩余有效期）。
    var currentDisplayCode: BearyLANPairingCode? {
        pairingManager.currentCode
    }

    /// 亮码页二维码载荷：现行 6 位码＋本机设备名＋peerID，
    /// 对方扫到即对上本机直接配对，不填数字、不手选设备。
    var currentDisplayQRPayload: String? {
        guard let code = pairingManager.currentCode else { return nil }
        return BearyLANPairingQRPayload(
            code: code.code,
            deviceName: pairingManager.localDeviceName,
            peerID: pairingManager.localPeerID
        ).encoded
    }

    // MARK: - 加入方：找设备、输码

    func startJoining() {
        resetTerminalFlow()
        guard flow == .idle else { return }
        let browser = browserFactory()
        self.browser = browser
        browser.onEndpointsChanged = { [weak self, weak browser] endpoints in
            self?.onMain { [weak self, weak browser] in
                guard let self, let browser, self.browser === browser else { return }
                self.handleJoinEndpoints(endpoints)
            }
        }
        // 先置 browsingJoin 再 start：浏览回调可能同步回包（测试假实现），
        // 晚置会把第一批设备丢掉。
        flow = .browsingJoin
        emitStateChanged()
        guard self.browser === browser else { return }
        browser.start()
        if case .browsingJoin = flow { scheduleBrowseTimeout(seconds: Self.browseTimeoutSeconds) }
    }

    private func scheduleBrowseTimeout(seconds: TimeInterval) {
        browseTimeoutWorkItem?.cancel()
        let id = UUID()
        browseTimeoutID = id
        let timeout = DispatchWorkItem { [weak self] in
            self?.onMain { [weak self] in
                guard let self, self.browseTimeoutID == id, case .browsingJoin = self.flow else { return }
                self.stopJoinBrowser()
                self.flow = .failed(.noDeviceFound)
                self.emitStateChanged()
            }
        }
        browseTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timeout)
    }

    /// 加入方取消：停浏览、回闲态（sheet 下滑关闭同款）。
    func cancelJoining() {
        switch flow {
        case .browsingJoin, .enteringCode, .joining, .failed:
            retireJoinAttempt()
            pendingScannedPairing = nil
            stopJoinBrowser()
            flow = .idle
            emitStateChanged()
        default:
            break
        }
    }

    /// 加入方重找：失败后点“重新查找”即再跑一轮浏览。
    func retryJoining() {
        guard case .failed = flow else { return }
        flow = .idle
        emitStateChanged()
        startJoining()
    }

    /// 浏览到设备：只有一台即自动选中，多台由用户在 sheet 里点选。
    private func handleJoinEndpoints(_ endpoints: [BearyLANPairingEndpoint]) {
        guard case .browsingJoin = flow else {
            if case .enteringCode = flow {
                updateJoinEndpoints(endpoints)
            }
            return
        }
        browseTimeoutWorkItem?.cancel()
        browseTimeoutWorkItem = nil
        if endpoints.isEmpty { return }
        if endpoints.count == 1 {
            selectedJoinEndpoint = endpoints[0]
        }
        flow = .enteringCode(endpoints: endpoints)
        emitStateChanged()
        joinPendingScannedPairingIfMatched(endpoints: endpoints)
    }

    private func updateJoinEndpoints(_ endpoints: [BearyLANPairingEndpoint]) {
        if let selected = selectedJoinEndpoint,
           !endpoints.contains(selected) {
            selectedJoinEndpoint = endpoints.count == 1 ? endpoints[0] : nil
        }
        flow = .enteringCode(endpoints: endpoints)
        emitStateChanged()
        joinPendingScannedPairingIfMatched(endpoints: endpoints)
    }

    /// 扫码配对：码已扫到，peerID 对上已浏览到的设备即选中并配对，
    /// 不填数字、不手选；还没浏览到就先记下，浏览到时自动配对。
    /// 旧版码无 peerID 时退回设备名唯一对上才配；同名多台不自动选。
    /// 浏览已超时失败时先重开一轮浏览，不让扫码等死。
    func applyScannedPairing(_ payload: BearyLANPairingQRPayload) {
        switch flow {
        case .browsingJoin:
            pendingScannedPairing = payload
            // 扫码后重新计时并放宽：原 10 秒从开页算，用户扫码
            // 往往已耗掉大半，设备还没浏览到就超时失败、界面像
            // 没反应（2026-12-23 真机）。
            scheduleBrowseTimeout(seconds: 30)
            emitStateChanged()
        case .enteringCode(let endpoints):
            pendingScannedPairing = payload
            joinPendingScannedPairingIfMatched(endpoints: endpoints)
            emitStateChanged()
        case .failed:
            flow = .idle
            startJoining()
            pendingScannedPairing = payload
            scheduleBrowseTimeout(seconds: 30)
            emitStateChanged()
        default:
            break
        }
    }

    private func joinPendingScannedPairingIfMatched(endpoints: [BearyLANPairingEndpoint]) {
        guard let pending = pendingScannedPairing else { return }
        let matched: BearyLANPairingEndpoint?
        if let peerID = pending.peerID {
            // peerID 精确对：同名多台也分得清；还没浏览到就等下一批，
            // 不退回按名字猜（猜错会配到另一台）。
            // 只浏览到一台却对不上 peerID（TXT 还没透传/为空）也认
            // 这一台：码的握手本身会验真伪，不再干等到超时。
            matched = endpoints.first { $0.peerID == peerID }
                ?? (endpoints.count == 1 ? endpoints[0] : nil)
            guard matched != nil else { return }
        } else if let name = pending.deviceName {
            let sameName = endpoints.filter { $0.deviceName == name }
            matched = sameName.count == 1 ? sameName[0] : nil
            if sameName.count > 1 {
                // 同名多台：名字分不出是哪台，不自动选也不自动配对。
                pendingScannedPairing = nil
                return
            }
        } else if endpoints.count > 1 {
            // 无设备名且多台：同样分不出是哪台，清掉待配对，
            // 防之后只剩一台时自动配到另一台设备上。
            pendingScannedPairing = nil
            return
        } else {
            matched = endpoints.count == 1 ? endpoints[0] : nil
        }
        guard let matched else { return }
        pendingScannedPairing = nil
        selectedJoinEndpoint = matched
        join(code: pending.code)
    }

    func selectJoinEndpoint(_ endpoint: BearyLANPairingEndpoint) {
        guard case .enteringCode = flow else { return }
        selectedJoinEndpoint = endpoint
        emitStateChanged()
    }

    /// 输码配对：码形不对（非 6 位数字）即报 malformed，不建连接；
    /// 码形对即停浏览、建握手，结果回主线程改状态。
    func join(code: String) {
        // 失败态也认：输错码/超时/握手失败后主按钮恢复可点，
        // 同一 sheet 内改码重试须真能再跑（流程断点 10-4）；
        // 选中的设备在失败后仍保留，直接复用。
        let retryable: Bool = {
            switch flow {
            case .enteringCode, .failed: return true
            default: return false
            }
        }()
        guard retryable,
              let endpoint = selectedJoinEndpoint else { return }
        guard BearyLANPairingPolicy.isWellFormedCode(code) else {
            flow = .failed(.malformedCode)
            emitStateChanged()
            return
        }
        pendingScannedPairing = nil
        stopJoinBrowser()
        retireJoinAttempt()
        let attempt = BearyLANJoinAttempt()
        activeJoinAttempt = attempt
        flow = .joining(endpoint: endpoint)
        emitStateChanged()
        guard activeJoinAttempt === attempt, case .joining = flow else { return }
        let completion: (Result<BearyLANPairingResult, BearyLANPairingError>) -> Void = { [weak self, weak attempt] result in
            self?.onMain { [weak self, weak attempt] in
                guard let self, let attempt, self.activeJoinAttempt === attempt,
                      case .joining = self.flow else { return }
                self.activeJoinAttempt = nil
                switch result {
                case .success(let pairing):
                    self.flow = .paired(deviceName: pairing.peerDeviceName)
                    self.refreshDevices()
                case .failure(let error):
                    switch error {
                    case .malformedCode:
                        self.flow = .failed(.malformedCode)
                    case .codeVoided:
                        self.flow = .failed(.codeVoided)
                    case .timeout:
                        self.flow = .failed(.timeout)
                    case .handshakeFailed:
                        self.flow = .failed(.handshakeFailed)
                    }
                    self.emitStateChanged()
                }
            }
        }
        if let joinRunner {
            joinRunner(code, endpoint.endpoint, effectiveAccountId, completion)
        } else {
            pairingManager.join(code: code, endpoint: endpoint.endpoint, accountId: effectiveAccountId,
                                attempt: attempt, completion: completion)
        }
    }

    private func stopJoinBrowser() {
        browseTimeoutID = UUID()
        browseTimeoutWorkItem?.cancel()
        browseTimeoutWorkItem = nil
        let retiring = browser
        browser = nil
        retiring?.stop()
    }

    // MARK: - 线程

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private func emitStateChanged() {
        onMain { [weak self] in self?.onStateChanged?() }
    }
}
