import UIKit

// MARK: - 同步端到端加密（片 4/4：设置页与恢复码流程）
//
// 入口在同步页「加密」组（预览 2026-12-18 定版）：端到端加密行看状态
// （未开启／已开启／迁移中 x/y），恢复码行已开启才出现、验证身份后查看。
// 默认关、用户主动开启，不进 Plus（隐私不卖钱）。行不带图标，与同步页
// 现有行一致，也避开锁图标与上锁日记撞义。
//
// 对齐集成后控制器已接真实实现：片 1 密钥/恢复码、片 2 三路
// transport 开关、片 3 迁移引擎（文件路）；迁移进度发
// bearySyncEncryptionStateDidChange 通知刷新行尾 x/y。恢复码格式
// （24 组 × 4 位、末组校验）与输错定位由片 1 编解码负责。

/// 加密状态（同步页行尾与管理页共用一份口径）。
enum BearySyncEncryptionState: Equatable {
    /// 未开启（默认）。
    case off
    /// 已开启且云端存量已全部加密。
    case on
    /// 已开启，云端明文存量正在逐个加密替换（done/total）。
    case migrating(done: Int, total: Int)
    /// 云端已加密、本机没有钥匙（新设备且钥匙串没同步到）：解不开，
    /// 只能输入恢复码，或清空云端用本机日记重新同步。
    case lockedMissingKey

    /// 行尾状态文案。
    var detailText: String {
        switch self {
        case .off:
            return NSLocalizedString("settings.sync_encryption.state_off", comment: "")
        case .on:
            return NSLocalizedString("settings.sync_encryption.state_on", comment: "")
        case .migrating(let done, let total):
            return String(
                format: NSLocalizedString("settings.sync_encryption.state_migrating_format", comment: ""),
                done, total
            )
        case .lockedMissingKey:
            return NSLocalizedString("settings.sync_encryption.state_locked", comment: "")
        }
    }

    /// 已开启／迁移中行尾走品牌橙（预览定版），未开启走灰。
    var detailColor: UIColor {
        switch self {
        case .off:
            return BearyColors.gray
        case .on, .migrating:
            return BearyColors.deepOrangeText
        case .lockedMissingKey:
            return BearyColors.destructiveText
        }
    }

    /// 恢复码行是否出现：已开启（含迁移中）才有码可看。
    var showsRecoveryCodeRow: Bool {
        switch self {
        case .on, .migrating:
            return true
        case .off, .lockedMissingKey:
            return false
        }
    }
}

enum BearySyncEncryptionError: Error {
    /// 加密层尚未接通（片 1–3 未合入时的默认实现）。
    case unavailable
    /// 恢复码不对；badGroup 为第几组校验不过（1 起），定位不到时 nil。
    case invalidRecoveryCode(badGroup: Int?)
}

/// UI 与加密层之间的接口缝（对齐点见文件头注释）。
protocol BearySyncEncryptionControlling: AnyObject {
    var state: BearySyncEncryptionState { get }
    /// 生成主密钥并返回分组排版的恢复码；此时尚未真正开启，
    /// 用户确认已保存后调 confirmEnable 才落清单并启动迁移。
    func beginEnable() async throws -> String
    /// 确认开启：写云端清单加密标记，存量明文在同步轮次逐个加密替换。
    func confirmEnable() async throws
    /// 开启流程中途放弃：丢弃待定密钥，不留半开状态。
    func cancelEnable()
    /// 当前恢复码（分组排版）。调用方须先验证身份再调。
    func recoveryCode() async throws -> String
    /// 关闭加密：校验恢复码后逐个解密回明文；码不对抛
    /// invalidRecoveryCode。调用方须先验证身份再调。
    /// 关闭不删密钥（钥匙串保留，再开复用同一把）。
    func disable(recoveryCode: String) async throws
    /// 本机没钥匙时输入恢复码入场；码不对抛 invalidRecoveryCode。
    func importRecoveryCode(_ code: String) async throws
    /// 本机没钥匙且没有恢复码：清空云端密文，用本机日记重新同步。
    func clearCloudAndResync() async throws
    /// 已开启时续跑未完成的存量迁移（含旧明文名改密文名）；
    /// 已全部完成时引擎只读清单即返回。打开加密页时调用。
    func resumeMigrationIfNeeded() async
    /// 上次续跑失败且迁移仍未完成：页面据此显式提示重试，
    /// 不静默吞错。默认 false。
    var migrationResumeFailed: Bool { get }
    /// 未完成的是关闭方向：迁移中也要露出关闭行供重试
    /// （关闭需恢复码授权，不能自动续跑）。默认 false。
    var migrationPendingIsDisable: Bool { get }
}

extension BearySyncEncryptionControlling {
    func resumeMigrationIfNeeded() async {}
    var migrationResumeFailed: Bool { false }
    var migrationPendingIsDisable: Bool { false }
}

extension Notification.Name {
    /// 加密状态变化（开启／关闭／迁移进度 x/y）：同步页与管理页据此刷新。
    static let bearySyncEncryptionStateDidChange =
        Notification.Name("bearySyncEncryptionStateDidChange")
}

/// 真实实现（对齐集成）：片 1 密钥/恢复码 + 片 2 开关 +
/// 片 3 迁移引擎。文件路（WebDAV/Dropbox）开启/关闭走迁移
/// 引擎逐个替换存量；iCloud 路加密在 encPayload 字段，
/// 开关即生效、存量随下轮同步重写。状态缓存供同步页同步读，
/// 迁移进度变化发通知刷新。
final class BearySyncEncryptionController: BearySyncEncryptionControlling {
    static let shared = BearySyncEncryptionController()

    private let lock = NSLock()
    private var pendingKey: BearySyncMasterKey?
    private var cachedState: BearySyncEncryptionState
    /// 迁移/关闭/清空进行中标记：续跑与用户动作互斥，避免
    /// 两轮引擎并发（引擎本身也会抛 busy，这里先挡住误报）。
    private var operationInFlight = false

    private static let progressDoneKey = "beary.sync.e2e.progress.done"
    private static let progressTotalKey = "beary.sync.e2e.progress.total"
    /// 未完成迁移的持久化标记：开启/导入/关闭开始前落盘，
    /// 全部完成才清。异常中断或杀进程后仍在，状态行显示
    /// 迁移中，回到前台或打开加密页自动续跑，不靠用户
    /// 恰好再进页面。值为 enable/disable，续跑只续 enable
    /// （关闭需恢复码授权，只能由用户重走关闭流程重试）。
    private static let pendingMigrationKey = "beary.sync.e2e.migration.pending"
    private static let resumeFailedKey = "beary.sync.e2e.migration.resumeFailed"
    /// 清空云端未完成标记：开始前落盘、全部删完才清，中途
    /// 失败状态保持锁定待重试，不显示已开启/已关闭。
    private static let pendingClearKey = "beary.sync.e2e.clear.pending"

    private init() {
        cachedState = Self.deriveState()
        // 回到前台续跑未完成迁移（启动续跑靠 shared 首次
        // 被访问时下面的检查；真正的 App 启动/同步轮次
        // 钩子在其他文件，本文件内以这两处为现有入口）。
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            Task { await self?.resumeMigrationIfNeeded() }
        }
        if Self.pendingMigrationKind == "enable" {
            Task { [weak self] in await self?.resumeMigrationIfNeeded() }
        }
    }

    private static var pendingMigrationKind: String? {
        UserDefaults.standard.string(forKey: pendingMigrationKey)
    }

    private static var hasFileRoute: Bool {
        BearyWebDAVEnabled.isEnabled || BearyDropboxEnabled.isEnabled
    }

    var migrationResumeFailed: Bool {
        UserDefaults.standard.bool(forKey: Self.resumeFailedKey)
    }

    var migrationPendingIsDisable: Bool {
        Self.pendingMigrationKind == "disable"
    }

    private func beginOperation() -> Bool {
        lock.withLock {
            if operationInFlight { return false }
            operationInFlight = true
            return true
        }
    }

    private func endOperation() {
        lock.withLock { operationInFlight = false }
    }

    private func markPendingMigration(_ kind: String) {
        let defaults = UserDefaults.standard
        defaults.set(kind, forKey: Self.pendingMigrationKey)
        defaults.set(false, forKey: Self.resumeFailedKey)
        refreshState()
    }

    /// 迁移/关闭全部完成才调用：清未完成标记与进度。
    /// 不清 pendingClearKey：清空未完成时 deriveState 靠它
    /// 保持锁定，只有 clearCloudAndResync 全部删完的成功
    /// 路径才清它，迁移收尾不得顺手解除锁定。
    private func finishPendingMigration() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.pendingMigrationKey)
        defaults.set(false, forKey: Self.resumeFailedKey)
        defaults.set(0, forKey: Self.progressDoneKey)
        defaults.set(0, forKey: Self.progressTotalKey)
        refreshState()
    }

    private static func deriveState() -> BearySyncEncryptionState {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: pendingClearKey) {
            return .lockedMissingKey
        }
        let total = defaults.integer(forKey: progressTotalKey)
        let done = defaults.integer(forKey: progressDoneKey)
        if pendingMigrationKind == "enable" {
            // 开启已确认但开关还没置位（确认流程中途中断）：
            // 有钥匙显示迁移中待续跑补置开关，没钥匙显示
            // 锁定，不被 isEnabled=false 掩盖成未开启。
            guard BearySyncEncryption.masterKey() != nil else {
                return .lockedMissingKey
            }
            let shownTotal = max(total, 1)
            return .migrating(done: min(done, shownTotal), total: shownTotal)
        }
        guard BearySyncEncryption.isEnabled else { return .off }
        guard BearySyncEncryption.masterKey() != nil else {
            return .lockedMissingKey
        }
        if pendingMigrationKind != nil {
            // 未完成标记在：哪怕还没报过进度也显示迁移中，
            // 不显示已开启掩盖明文残留。
            let shownTotal = max(total, 1)
            return .migrating(done: min(done, shownTotal), total: shownTotal)
        }
        if total > 0, done < total {
            return .migrating(done: done, total: total)
        }
        return .on
    }

    var state: BearySyncEncryptionState {
        lock.withLock { cachedState }
    }

    private func refreshState(notify: Bool = true) {
        let next = Self.deriveState()
        lock.withLock { cachedState = next }
        if notify {
            NotificationCenter.default.post(
                name: .bearySyncEncryptionStateDidChange, object: nil)
        }
    }

    private func recordProgress(_ progress: BearySyncMigrationProgress) {
        let defaults = UserDefaults.standard
        defaults.set(progress.done, forKey: Self.progressDoneKey)
        defaults.set(progress.total, forKey: Self.progressTotalKey)
        refreshState()
    }

    private func engine(
        key: BearySyncMasterKey
    ) -> BearySyncEncryptionMigrationEngine? {
        guard let store = BearySyncRemoteFileMigrationStore.makeForCurrentRoute()
        else { return nil }
        return BearySyncEncryptionMigrationEngine(
            store: store, cipher: BearySyncContainerCipher(key: key))
    }

    func beginEnable() async throws -> String {
        // 已有钥匙（关闭后重开/钥匙串同步到）复用同一把，
        // 旧密文仍可解；没有才新生成待定密钥。
        let key = BearySyncEncryption.masterKey() ?? BearySyncMasterKey.generate()
        lock.withLock { pendingKey = key }
        return BearySyncRecoveryCode.encode(key)
    }

    func confirmEnable() async throws {
        guard let key = lock.withLock({ pendingKey }) else {
            throw BearySyncEncryptionError.unavailable
        }
        guard beginOperation() else {
            throw BearySyncEncryptionError.unavailable
        }
        defer { endOperation() }
        // 顺序：先存钥匙串，成功才落未完成标记、置开关。
        // 钥匙串失败时不留 pending、不置开关，pendingKey
        // 保留供重试，刷新缓存后抛错（回滚到未开启）。
        do {
            try key.saveToKeychain()
        } catch {
            refreshState()
            throw error
        }
        BearySyncEncryption.invalidateCachedKey()
        // 落未完成标记再动云端：中途失败/杀进程后靠标记
        // 续跑，状态行保持迁移中；标记后、开关置位前中断
        // 由 resumeMigrationIfNeeded 补置开关。
        markPendingMigration("enable")
        BearySyncEncryption.isEnabled = true
        lock.withLock { pendingKey = nil }
        refreshState()
        do {
            if let engine = engine(key: key) {
                _ = try await engine.enable(
                    minimumDeviceVersion: "0",
                    thisDeviceId: nil,
                    allowStaleDevices: true,
                    progress: { [weak self] in self?.recordProgress($0) })
                finishPendingMigration()
            } else if Self.hasFileRoute {
                // 文件路开着但原始客户端暂不可用：保持未完成
                // 标记并显式报错，回前台/进加密页自动续跑，
                // 不假装迁移完成。
                throw BearySyncEncryptionError.unavailable
            } else {
                // 纯 iCloud 路载荷开关即生效，无文件存量要迁。
                finishPendingMigration()
            }
        } catch {
            // enable 失败：pending 保留待续跑，记录失败并
            // 刷新缓存状态，不让缓存与持久状态不一致。
            UserDefaults.standard.set(true, forKey: Self.resumeFailedKey)
            refreshState()
            throw error
        }
        refreshState()
    }

    func cancelEnable() {
        lock.withLock { pendingKey = nil }
    }

    func recoveryCode() async throws -> String {
        guard let key = BearySyncEncryption.masterKey() else {
            throw BearySyncEncryptionError.unavailable
        }
        return BearySyncRecoveryCode.encode(key)
    }

    func disable(recoveryCode code: String) async throws {
        let key = try decode(code)
        guard let current = BearySyncEncryption.masterKey(),
              current.data == key.data else {
            throw BearySyncEncryptionError.invalidRecoveryCode(badGroup: nil)
        }
        guard beginOperation() else {
            throw BearySyncEncryptionError.unavailable
        }
        defer { endOperation() }
        markPendingMigration("disable")
        do {
            if let engine = engine(key: key) {
                _ = try await engine.disable(
                    authorization: BearySyncEncryptionDisableAuthorization(),
                    progress: { [weak self] in self?.recordProgress($0) })
            } else if Self.hasFileRoute {
                // 文件路存量还没解密回明文：保持开启与未完成
                // 标记显式报错，不先关开关留半密文云端。
                throw BearySyncEncryptionError.unavailable
            }
        } catch {
            // 关闭失败：开关保持开启、pending 保留供重试，
            // 记录失败并刷新缓存状态后抛错。
            UserDefaults.standard.set(true, forKey: Self.resumeFailedKey)
            refreshState()
            throw error
        }
        BearySyncEncryption.isEnabled = false
        refreshState()
        finishPendingMigration()
        refreshState()
    }

    func importRecoveryCode(_ code: String) async throws {
        let key = try decode(code)
        guard beginOperation() else {
            throw BearySyncEncryptionError.unavailable
        }
        defer { endOperation() }
        // 顺序同 confirmEnable：先存钥匙串，成功才落
        // pending、置开关；钥匙串失败不留 pending、不置
        // 开关，刷新缓存后抛错回滚。
        do {
            try key.saveToKeychain()
        } catch {
            refreshState()
            throw error
        }
        BearySyncEncryption.invalidateCachedKey()
        markPendingMigration("enable")
        BearySyncEncryption.isEnabled = true
        refreshState()
        do {
            if let engine = engine(key: key) {
                _ = try await engine.migrateRemaining(
                    progress: { [weak self] in self?.recordProgress($0) })
                finishPendingMigration()
            } else if Self.hasFileRoute {
                throw BearySyncEncryptionError.unavailable
            } else {
                finishPendingMigration()
            }
        } catch {
            // 迁移失败：pending 保留待续跑，记录失败并
            // 刷新缓存状态后抛错。
            UserDefaults.standard.set(true, forKey: Self.resumeFailedKey)
            refreshState()
            throw error
        }
        refreshState()
    }

    func resumeMigrationIfNeeded() async {
        // 只续开启方向的未完成迁移；关闭方向需恢复码授权，
        // 保持标记等用户重走关闭流程，不自动反向加密。
        guard Self.pendingMigrationKind == "enable" else { return }
        // 清空进行中/中断待重试时禁止自动续迁移，防关闭
        // 中断后 resume 反向补置启用。
        guard !UserDefaults.standard.bool(forKey: Self.pendingClearKey)
        else { return }
        // 先占 operation 再补置/清理：与确认/关闭/清空
        // 互斥，防补置开关与清空关开关竞态互相覆盖；
        // 已有操作在跑时由它收尾，不算静默卡住。
        guard beginOperation() else { return }
        defer { endOperation() }
        guard let key = BearySyncEncryption.masterKey() else {
            // pending=enable 但钥匙不可用：不静默 return。
            // 记录失败并刷新（deriveState 显示锁定，页面据
            // migrationResumeFailed 提示）；开关未置说明
            // 开启从未真正生效（钥匙串没存成），回滚清理
            // pending 回到未开启；开关已置则云端可能已
            // 加密，保留 pending 等钥匙回来/导入恢复码续跑。
            if !BearySyncEncryption.isEnabled {
                UserDefaults.standard.removeObject(
                    forKey: Self.pendingMigrationKey)
            }
            UserDefaults.standard.set(true, forKey: Self.resumeFailedKey)
            refreshState()
            return
        }
        if !BearySyncEncryption.isEnabled {
            // 确认流程在落 pending 后、置开关前中断：钥匙
            // 已在钥匙串，补置开关并刷新后继续续跑。
            BearySyncEncryption.isEnabled = true
            refreshState()
        }
        guard let engine = engine(key: key) else {
            if Self.hasFileRoute {
                UserDefaults.standard.set(true, forKey: Self.resumeFailedKey)
                refreshState()
            } else {
                finishPendingMigration()
            }
            return
        }
        do {
            _ = try await engine.migrateRemaining(
                progress: { [weak self] in self?.recordProgress($0) })
            finishPendingMigration()
        } catch {
            // 不吞错：未完成标记保留、状态行保持迁移中，
            // 失败标记供页面显式提示；回前台/进页面再重试。
            UserDefaults.standard.set(true, forKey: Self.resumeFailedKey)
            refreshState()
        }
    }

    func clearCloudAndResync() async throws {
        guard let store = BearySyncRemoteFileMigrationStore.makeForCurrentRoute()
        else {
            throw BearySyncEncryptionError.unavailable
        }
        guard beginOperation() else {
            throw BearySyncEncryptionError.unavailable
        }
        defer { endOperation() }
        // 先落未完成标记：中途失败状态保持锁定，用户可
        // 重走清空重试；删除本身幂等，重试只删剩下的。
        UserDefaults.standard.set(true, forKey: Self.pendingClearKey)
        refreshState()
        // 删除顺序：根 profile-assets 先删，四桶文件随后
        // （清单跳过），清单最后删。任一步失败清单都还在，
        // 云端仍是可识别的已加密状态，不留已启用但清单
        // 缺失的半破坏状态；全部删完才关开关清标记。
        try await store.delete(path: "profile-assets.json")
        for bucket in BearySyncEncryptionMigrationEngine.buckets {
            for object in try await store.list(prefix: bucket)
            where object.path != BearySyncEncryptionMigrationEngine.manifestPath {
                try await store.delete(path: object.path)
            }
        }
        try await store.delete(
            path: BearySyncEncryptionMigrationEngine.manifestPath)
        // 全部删完才收尾，顺序防中断复活：先清 pending
        // 迁移标记（否则关开关后中断，resume 会把开关
        // 补置回来），再清 pendingClearKey（仅此全成功
        // 路径清，finishPendingMigration 不清它），最后
        // 关开关、收尾刷新。
        UserDefaults.standard.removeObject(forKey: Self.pendingMigrationKey)
        BearySyncEncryption.isEnabled = false
        // pendingClearKey 最后清：中断时仍留关闭标记可续跑。
        UserDefaults.standard.removeObject(forKey: Self.pendingClearKey)
        refreshState()
        finishPendingMigration()
        refreshState()
    }

    private func decode(_ code: String) throws -> BearySyncMasterKey {
        do {
            return try BearySyncRecoveryCode.decode(code)
        } catch BearySyncRecoveryCode.DecodeError.invalidCharacter(let group) {
            throw BearySyncEncryptionError.invalidRecoveryCode(badGroup: group)
        } catch BearySyncRecoveryCode.DecodeError.groupChecksumMismatch(let groups) {
            throw BearySyncEncryptionError.invalidRecoveryCode(badGroup: groups.first)
        } catch {
            throw BearySyncEncryptionError.invalidRecoveryCode(badGroup: nil)
        }
    }
}

/// 子页呈现（与同步页子页同款：全页视差过渡，EdgeDismiss 须由
/// 呈现方强持有，返回值存进呈现方的属性）。
@discardableResult
func bearyPresentSyncEncryptionSubpage(
    _ vc: UIViewController, from presenter: UIViewController
) -> BearyEdgeDismissController {
    vc.modalPresentationStyle = .fullScreen
    let edgeDismiss = BearyEdgeDismissController()
    edgeDismiss.attach(to: vc)
    vc.transitioningDelegate = edgeDismiss
    presenter.present(vc, animated: BearyMotion.animated(true))
    return edgeDismiss
}

/// 查看恢复码：先验证身份（面容／触控／设备密码，文案按设备出名），
/// 通过才取码展示。同步页恢复码行与管理页恢复码行共用。
func bearyShowSyncRecoveryCode(
    from presenter: UIViewController,
    controller: BearySyncEncryptionControlling,
    retain: @escaping (BearyEdgeDismissController) -> Void
) {
    let reason = String(
        format: NSLocalizedString("settings.sync_encryption.auth_reason_view_format", comment: ""),
        BearyAppLockSettings.biometryName
    )
    BearyAppLockSettings.evaluate(reason: reason) { [weak presenter] success in
        guard success, let presenter else { return }
        Task { @MainActor in
            do {
                let code = try await controller.recoveryCode()
                let vc = BearySyncRecoveryCodeViewController(mode: .view, code: code)
                retain(bearyPresentSyncEncryptionSubpage(vc, from: presenter))
            } catch {
                BearyToast.show(
                    in: presenter.view,
                    message: BearyRepeatedCopy.operationFailedRetry
                )
            }
        }
    }
}

// MARK: - 端到端加密管理页

/// 点同步页「端到端加密」行进入：未开启走开启流程，已开启看状态／
/// 恢复码／关闭，迁移中看进度，本机没钥匙走输入恢复码或清空云端。
final class BearySyncEncryptionViewController: BearySettingsSubpageViewController {
    private let controller: BearySyncEncryptionControlling
    private var subpageEdgeDismiss: BearyEdgeDismissController?
    private var isBusy = false

    init(controller: BearySyncEncryptionControlling = BearySyncEncryptionController.shared) {
        self.controller = controller
        super.init(title: NSLocalizedString("settings.sync_encryption.title", comment: ""))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(
            self, selector: #selector(encryptionStateChanged),
            name: .bearySyncEncryptionStateDidChange, object: nil
        )
        render()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await controller.resumeMigrationIfNeeded()
            if controller.migrationResumeFailed {
                render()
                BearyToast.show(
                    in: view,
                    message: BearyRepeatedCopy.operationFailedRetry
                )
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if isViewLoaded { render() }
    }

    @objc private func encryptionStateChanged() {
        if isViewLoaded { render() }
    }

    private func render() {
        BearyMotion.crossfade(contentStack) { self.renderContent() }
    }

    private func renderContent() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        switch controller.state {
        case .off:
            renderOff()
        case .on:
            renderOn(migrating: nil)
        case .migrating(let done, let total):
            renderOn(migrating: (done, total))
        case .lockedMissingKey:
            renderLocked()
        }
    }

    /// 状态行（标题＋行尾状态，行尾色随状态）。
    private func statusRow() -> UIView {
        let state = controller.state
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        titleLabel.text = NSLocalizedString("settings.sync_encryption.title", comment: "")
        let detailLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: state.detailColor, lines: 0)
        detailLabel.text = state.detailText
        let content = UIStackView(arrangedSubviews: [
            titleLabel, BearySettingsUI.makeRowSpacer(), detailLabel,
        ])
        content.axis = .horizontal
        content.spacing = BearySpace.md
        content.alignment = .center
        return content
    }

    private func noteLabel(key: String) -> UILabel {
        let label = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        label.text = NSLocalizedString(key, comment: "")
        return label
    }

    private func primaryButton(titleKey: String, action: Selector) -> BearyButton {
        let button = BearyButton(style: .primaryPill(.orange))
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(NSLocalizedString(titleKey, comment: ""), for: .normal)
        button.addTarget(self, action: action, for: .touchUpInside)
        button.bearyAddPressFeedback()
        button.heightAnchor.constraint(equalToConstant: button.style.height).isActive = true
        button.setEnabledVisual(!isBusy)
        return button
    }

    private func renderOff() {
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [statusRow()]))
        // 开启确认文案（方案定版原样）。
        contentStack.addArrangedSubview(noteLabel(key: "settings.sync_encryption.enable_note"))
        contentStack.addArrangedSubview(primaryButton(
            titleKey: "settings.sync_encryption.enable_button",
            action: #selector(enableTapped)
        ))
    }

    private func renderOn(migrating: (done: Int, total: Int)?) {
        var rows: [UIView] = [statusRow()]
        if let migrating {
            let progress = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
            progress.text = String(
                format: NSLocalizedString("settings.sync_encryption.migrating_detail_format", comment: ""),
                migrating.done, migrating.total
            )
            rows.append(progress)
        }
        let recoveryTitle = NSLocalizedString("settings.sync_encryption.recovery_code", comment: "")
        let recoveryDetail = NSLocalizedString("settings.sync_encryption.recovery_code_view", comment: "")
        rows.append(BearySettingsUI.makeTappableRow(
            content: bearySettingsNavContent(title: recoveryTitle, detail: recoveryDetail),
            accessibilityLabel: recoveryTitle,
            accessibilityValue: recoveryDetail,
            target: self, action: #selector(recoveryCodeTapped), pressStyle: .buttonAlpha
        ))
        // 迁移中不给关闭：半途回滚与迁移轮次竞态，迁完再关。
        // 例外：未完成的就是关闭方向，露出关闭行供重试。
        if migrating == nil || controller.migrationPendingIsDisable {
            let disableTitle = NSLocalizedString("settings.sync_encryption.disable_title", comment: "")
            let disableLabel = makeLabel(
                font: BearyDynamicType.secondaryFont(),
                color: BearyColors.destructiveText, lines: 0
            )
            disableLabel.text = disableTitle
            rows.append(BearySettingsUI.makeTappableRow(
                content: disableLabel,
                accessibilityLabel: disableTitle,
                target: self, action: #selector(disableTapped), pressStyle: .buttonAlpha
            ))
        }
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
        contentStack.addArrangedSubview(noteLabel(key: "settings.sync_encryption.enable_note"))
    }

    private func renderLocked() {
        // 解不开文案（方案定版原样）。
        contentStack.addArrangedSubview(noteLabel(key: "settings.sync_encryption.locked_note"))
        let importTitle = NSLocalizedString("settings.sync_encryption.input_title", comment: "")
        let clearTitle = NSLocalizedString("settings.sync_encryption.clear_cloud", comment: "")
        let clearLabel = makeLabel(
            font: BearyDynamicType.secondaryFont(),
            color: BearyColors.destructiveText, lines: 0
        )
        clearLabel.text = clearTitle
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [
            BearySettingsUI.makeTappableRow(
                content: bearySettingsNavContent(title: importTitle, detail: nil),
                accessibilityLabel: importTitle,
                target: self, action: #selector(importTapped), pressStyle: .buttonAlpha
            ),
            BearySettingsUI.makeTappableRow(
                content: clearLabel,
                accessibilityLabel: clearTitle,
                target: self, action: #selector(clearCloudTapped), pressStyle: .buttonAlpha
            ),
        ]))
    }

    // MARK: 动作

    @objc private func enableTapped() {
        guard !isBusy else { return }
        isBusy = true
        render()
        Task { @MainActor [self] in
            defer {
                isBusy = false
                if isViewLoaded { render() }
            }
            do {
                let code = try await controller.beginEnable()
                // WebDAV／Dropbox 没有 iCloud 钥匙串兜底，必须强制确认
                // 已保存恢复码才能完成开启；iCloud 路恢复码照样展示，
                // 不强制勾选。
                let requiresConfirmation =
                    BearyWebDAVEnabled.isEnabled || BearyDropboxEnabled.isEnabled
                let vc = BearySyncRecoveryCodeViewController(
                    mode: .enable(requiresSavedConfirmation: requiresConfirmation),
                    code: code
                )
                let controller = self.controller
                vc.onConfirmEnable = {
                    try await controller.confirmEnable()
                }
                vc.onAbandonEnable = { [weak self] in
                    self?.controller.cancelEnable()
                }
                vc.onDidConfirmEnable = { [weak self] in
                    guard let self else { return }
                    render()
                    BearyToast.show(
                        in: view,
                        message: NSLocalizedString("settings.sync_encryption.enabled_toast", comment: "")
                    )
                }
                subpageEdgeDismiss = bearyPresentSyncEncryptionSubpage(vc, from: self)
            } catch BearySyncEncryptionError.unavailable {
                BearyToast.show(
                    in: view,
                    message: NSLocalizedString("settings.sync_encryption.unavailable_toast", comment: "")
                )
            } catch {
                BearyToast.show(in: view, message: BearyRepeatedCopy.operationFailedRetry)
            }
        }
    }

    @objc private func recoveryCodeTapped() {
        bearyShowSyncRecoveryCode(from: self, controller: controller) { [weak self] edgeDismiss in
            self?.subpageEdgeDismiss = edgeDismiss
        }
    }

    /// 关闭需先验证身份，再输入恢复码确认（两道都过才关）。
    @objc private func disableTapped() {
        let reason = String(
            format: NSLocalizedString("settings.sync_encryption.auth_reason_disable_format", comment: ""),
            BearyAppLockSettings.biometryName
        )
        BearyAppLockSettings.evaluate(reason: reason) { [weak self] success in
            guard success, let self else { return }
            let controller = self.controller
            let vc = BearySyncRecoveryCodeInputViewController(mode: .disable) { code in
                try await controller.disable(recoveryCode: code)
            }
            vc.onDidSubmit = { [weak self] in
                guard let self else { return }
                render()
                BearyToast.show(
                    in: view,
                    message: NSLocalizedString("settings.sync_encryption.disabled_toast", comment: "")
                )
            }
            subpageEdgeDismiss = bearyPresentSyncEncryptionSubpage(vc, from: self)
        }
    }

    @objc private func importTapped() {
        let controller = self.controller
        let vc = BearySyncRecoveryCodeInputViewController(mode: .importCode) { code in
            try await controller.importRecoveryCode(code)
        }
        vc.onDidSubmit = { [weak self] in
            guard let self else { return }
            render()
            BearyToast.show(
                in: view,
                message: NSLocalizedString("settings.sync_encryption.enabled_toast", comment: "")
            )
        }
        subpageEdgeDismiss = bearyPresentSyncEncryptionSubpage(vc, from: self)
    }

    @objc private func clearCloudTapped() {
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("settings.sync_encryption.clear_cloud_title", comment: ""),
            message: NSLocalizedString("settings.sync_encryption.clear_cloud_message", comment: ""),
            actions: [
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("settings.sync_encryption.clear_cloud", comment: ""),
                    style: .destructive,
                    handler: { [weak self] in self?.applyClearCloud() }
                ),
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("common.cancel", comment: ""),
                    style: .cancel
                ),
            ]
        )
    }

    private func applyClearCloud() {
        guard !isBusy else { return }
        isBusy = true
        Task { @MainActor [self] in
            defer {
                isBusy = false
                if isViewLoaded { render() }
            }
            do {
                try await controller.clearCloudAndResync()
                BearyToast.show(
                    in: view,
                    message: NSLocalizedString("settings.sync_encryption.cleared_toast", comment: "")
                )
            } catch {
                BearyToast.show(in: view, message: BearyRepeatedCopy.operationFailedRetry)
            }
        }
    }
}

// MARK: - 恢复码展示页

/// 恢复码页：分组排版展示、可复制、可存文件。开启流程里带完成按钮，
/// 第三方云同步开着时须先确认已保存才能完成；查看模式只有展示。
final class BearySyncRecoveryCodeViewController: BearySettingsSubpageViewController {
    enum Mode {
        case view
        case enable(requiresSavedConfirmation: Bool)
    }

    private let mode: Mode
    private let code: String
    private var savedConfirmed = false
    private var isBusy = false
    private var didConfirm = false
    private weak var confirmButton: BearyButton?

    /// 完成开启（确认已保存后调）；抛错则停留在本页。
    var onConfirmEnable: (() async throws -> Void)?
    /// 开启流程中途返回放弃（未确认就离开本页）。
    var onAbandonEnable: (() -> Void)?
    /// 开启成功且本页已关后回调（管理页刷新＋提示）。
    var onDidConfirmEnable: (() -> Void)?

    init(mode: Mode, code: String) {
        self.mode = mode
        self.code = code
        super.init(title: NSLocalizedString("settings.sync_encryption.recovery_code", comment: ""))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        render()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 分享存文件不触发本页消失；只有真正关掉本页才算放弃／完成。
        guard isBeingDismissed || isMovingFromParent else { return }
        if case .enable = mode {
            if didConfirm {
                onDidConfirmEnable?()
            } else {
                onAbandonEnable?()
            }
        }
    }

    private var requiresSavedConfirmation: Bool {
        if case .enable(let required) = mode { return required }
        return false
    }

    private var isEnableMode: Bool {
        if case .enable = mode { return true }
        return false
    }

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 恢复码页文案（方案定版原样）。
        let note = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        note.text = NSLocalizedString("settings.sync_encryption.recovery_code_note", comment: "")
        contentStack.addArrangedSubview(note)

        let codeLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        if let descriptor = codeLabel.font.fontDescriptor.withDesign(.monospaced) {
            codeLabel.font = UIFont(descriptor: descriptor, size: codeLabel.font.pointSize)
        }
        codeLabel.text = code
        codeLabel.accessibilityLabel = code

        let copyTitle = NSLocalizedString("common.copy", comment: "")
        let saveTitle = NSLocalizedString("settings.sync_encryption.save_to_file", comment: "")
        var rows: [UIView] = [
            codeLabel,
            BearySettingsUI.makeTappableRow(
                content: bearySettingsNavContent(title: copyTitle, detail: nil),
                accessibilityLabel: copyTitle,
                target: self, action: #selector(copyTapped), pressStyle: .buttonAlpha
            ),
            BearySettingsUI.makeTappableRow(
                content: bearySettingsNavContent(title: saveTitle, detail: nil),
                accessibilityLabel: saveTitle,
                target: self, action: #selector(saveToFileTapped), pressStyle: .buttonAlpha
            ),
        ]
        if requiresSavedConfirmation {
            rows.append(bearySettingsSwitchContent(
                title: NSLocalizedString("settings.sync_encryption.saved_confirm", comment: ""),
                detail: nil,
                isOn: savedConfirmed,
                target: self,
                action: #selector(savedConfirmChanged(_:))
            ).row)
        }
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))

        if isEnableMode {
            let button = BearyButton(style: .primaryPill(.orange))
            button.translatesAutoresizingMaskIntoConstraints = false
            button.setTitle(
                NSLocalizedString("settings.sync_encryption.finish_enable", comment: ""),
                for: .normal
            )
            button.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)
            button.bearyAddPressFeedback()
            button.heightAnchor.constraint(equalToConstant: button.style.height).isActive = true
            confirmButton = button
            contentStack.addArrangedSubview(button)
            refreshConfirmEnabled()
        }
    }

    private func refreshConfirmEnabled() {
        let enabled = !isBusy && (!requiresSavedConfirmation || savedConfirmed)
        confirmButton?.setEnabledVisual(enabled)
    }

    @objc private func savedConfirmChanged(_ sender: UISwitch) {
        savedConfirmed = sender.isOn
        refreshConfirmEnabled()
    }

    @objc private func copyTapped() {
        UIPasteboard.general.string = code
        BearyToast.show(
            in: view,
            message: NSLocalizedString("common.copied", comment: "")
        )
    }

    @objc private func saveToFileTapped() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Beary-Recovery-Code.txt")
        do {
            // 恢复码即主密钥明文：完整文件保护落盘，分享结束即删，
            // 不在临时目录长期残留。
            try Data((code + "\n").utf8).write(
                to: url, options: [.atomic, .completeFileProtection])
        } catch {
            BearyToast.show(in: view, message: BearyRepeatedCopy.operationFailedRetry)
            return
        }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        BearyShareSheet.present(
            activity, from: self, sourceView: view,
            sourceRect: CGRect(
                x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1
            )
        ) { _, _, _, _ in
            try? FileManager.default.removeItem(at: url)
        }
    }

    @objc private func confirmTapped() {
        guard !isBusy, !requiresSavedConfirmation || savedConfirmed else { return }
        isBusy = true
        refreshConfirmEnabled()
        Task { @MainActor [self] in
            do {
                try await onConfirmEnable?()
                didConfirm = true
                dismiss(animated: BearyMotion.animated(true))
            } catch {
                isBusy = false
                refreshConfirmEnabled()
                BearyToast.show(in: view, message: BearyRepeatedCopy.operationFailedRetry)
            }
        }
    }
}

// MARK: - 恢复码输入页

/// 输入恢复码：关闭加密确认与本机没钥匙入场共用。校验（含哪一组
/// 不对）由加密层负责，本页只收输入并把错误说清。
final class BearySyncRecoveryCodeInputViewController: BearySettingsSubpageViewController {
    enum Mode {
        case disable
        case importCode
    }

    private let mode: Mode
    private let submit: (String) async throws -> Void
    private weak var textView: UITextView?
    private weak var errorLabel: UILabel?
    private weak var submitButton: BearyButton?
    private var isBusy = false

    /// 提交成功且本页已关后回调（管理页刷新＋提示）。
    var onDidSubmit: (() -> Void)?
    private var didSubmit = false

    init(mode: Mode, submit: @escaping (String) async throws -> Void) {
        self.mode = mode
        self.submit = submit
        super.init(title: NSLocalizedString(
            mode == .disable
                ? "settings.sync_encryption.disable_title"
                : "settings.sync_encryption.input_title",
            comment: ""
        ))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        render()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard didSubmit, isBeingDismissed || isMovingFromParent else { return }
        onDidSubmit?()
    }

    private func render() {
        let note = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        note.text = NSLocalizedString(
            mode == .disable
                ? "settings.sync_encryption.disable_note"
                : "settings.sync_encryption.input_note",
            comment: ""
        )
        contentStack.addArrangedSubview(note)

        let field = UITextView()
        field.translatesAutoresizingMaskIntoConstraints = false
        field.backgroundColor = BearyColors.surface2
        field.layer.cornerRadius = BearyCorners.single
        field.textColor = BearyColors.ink
        field.font = BearyDynamicType.secondaryFont()
        if let descriptor = field.font?.fontDescriptor.withDesign(.monospaced) {
            field.font = UIFont(descriptor: descriptor, size: field.font?.pointSize ?? 15)
        }
        field.autocapitalizationType = .allCharacters
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.accessibilityLabel = NSLocalizedString(
            "settings.sync_encryption.input_title", comment: ""
        )
        field.delegate = self
        field.heightAnchor.constraint(equalToConstant: 120).isActive = true
        textView = field
        contentStack.addArrangedSubview(field)

        let error = makeLabel(
            font: BearyDynamicType.captionFont(),
            color: BearyColors.destructiveText, lines: 0
        )
        error.isHidden = true
        errorLabel = error
        contentStack.addArrangedSubview(error)

        let button = BearyButton(style: mode == .disable
            ? .destructiveOutline(.regular)
            : .primaryPill(.orange))
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(NSLocalizedString(
            mode == .disable
                ? "settings.sync_encryption.disable_title"
                : "settings.sync_encryption.import_button",
            comment: ""
        ), for: .normal)
        button.addTarget(self, action: #selector(submitTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        button.heightAnchor.constraint(equalToConstant: button.style.height).isActive = true
        submitButton = button
        contentStack.addArrangedSubview(button)
        refreshSubmitEnabled()
    }

    private func refreshSubmitEnabled() {
        let filled = !(textView?.text ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        submitButton?.setEnabledVisual(filled && !isBusy)
    }

    @objc private func submitTapped() {
        guard !isBusy else { return }
        let code = (textView?.text ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        isBusy = true
        errorLabel?.isHidden = true
        refreshSubmitEnabled()
        Task { @MainActor [self] in
            do {
                try await submit(code)
                didSubmit = true
                dismiss(animated: BearyMotion.animated(true))
            } catch BearySyncEncryptionError.invalidRecoveryCode(let badGroup) {
                isBusy = false
                refreshSubmitEnabled()
                if let badGroup {
                    errorLabel?.text = String(
                        format: NSLocalizedString(
                            "settings.sync_encryption.invalid_code_group_format", comment: ""
                        ),
                        badGroup
                    )
                } else {
                    errorLabel?.text = NSLocalizedString(
                        "settings.sync_encryption.invalid_code", comment: ""
                    )
                }
                errorLabel?.isHidden = false
            } catch {
                isBusy = false
                refreshSubmitEnabled()
                BearyToast.show(in: view, message: BearyRepeatedCopy.operationFailedRetry)
            }
        }
    }
}

extension BearySyncRecoveryCodeInputViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        refreshSubmitEnabled()
    }
}
