import UIKit

// MARK: - 同步端到端加密（片 4/4：设置页与恢复码流程）
//
// 入口在同步页「加密」组（预览 2026-12-18 定版）：端到端加密行看状态
// （未开启／已开启／待恢复），恢复码行已开启才出现、验证身份后查看。
// 默认关、用户主动开启，不进 Plus（隐私不卖钱）。行不带图标，与同步页
// 现有行一致，也避开锁图标与上锁日记撞义。
//
// 控制器接真实实现：密钥/恢复码与 iCloud 载荷加密开关；状态变化发
// bearySyncEncryptionStateDidChange 通知刷新行尾。恢复码格式
// （24 组 × 4 位、末组校验）与输错定位由片 1 编解码负责。

/// 加密状态（同步页行尾与管理页共用一份口径）。
enum BearySyncEncryptionState: Equatable {
    /// 未开启（默认）。
    case off
    /// 已开启且本机有密钥。
    case on
    /// 云端已加密、本机没有钥匙（新设备，钥匙不走 iCloud 同步）：解不开，
    /// 只能输入恢复码；清空云端重新同步目前不可用、无此入口。
    case lockedMissingKey

    /// 行尾状态文案。
    var detailText: String {
        switch self {
        case .off:
            return NSLocalizedString("settings.sync_encryption.state_off", comment: "")
        case .on:
            return NSLocalizedString("settings.sync_encryption.state_on", comment: "")
        case .lockedMissingKey:
            return NSLocalizedString("settings.sync_encryption.state_locked", comment: "")
        }
    }

    /// 已开启行尾走品牌橙（预览定版），未开启走灰。
    var detailColor: UIColor {
        switch self {
        case .off:
            return BearyColors.gray
        case .on:
            return BearyColors.deepOrangeText
        case .lockedMissingKey:
            return BearyColors.destructiveText
        }
    }

    /// 恢复码行是否出现：已开启才有码可看。
    var showsRecoveryCodeRow: Bool {
        switch self {
        case .on:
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
    /// 用户确认已保存后调 confirmEnable 才保存密钥并打开开关。
    func beginEnable() async throws -> String
    /// 确认开启：保存密钥并打开加密开关，之后同步写入的内容加密；
    /// D21：引擎下一轮同步写云端启用标记并全量重写存量明文，
    /// 剩余条数在管理页明示，未重写完不宣称云端只有密文。
    func confirmEnable() async throws
    /// 开启流程中途放弃：丢弃待定密钥，不留半开状态。
    func cancelEnable()
    /// 当前恢复码（分组排版）。调用方须先验证身份再调。
    func recoveryCode() async throws -> String
    /// 关闭加密：校验恢复码后关掉加密开关并待删云端启用标记，
    /// 之后同步写入的内容不再加密，记录重写时改存明文；iCloud
    /// 存量密文不逐个解密，未重写前仍是密文，靠保留的本机密钥
    /// 双读（新机见到存量密文仍会进待恢复）。码不对抛
    /// invalidRecoveryCode。调用方须先验证
    /// 身份再调。关闭不删密钥（钥匙串保留，再开复用同一把）。
    func disable(recoveryCode: String) async throws
    /// 本机没钥匙时输入恢复码入场；码不对抛 invalidRecoveryCode。
    func importRecoveryCode(_ code: String) async throws
}

/// 真实实现：密钥/恢复码 + 加密开关。iCloud 路加密在 encPayload
/// 字段；D21 起开启后引擎全量重写存量明文并写云端启用标记，
/// 新机拉到标记采纳开启态进待恢复。状态现读现算（引擎对账
/// 可能在后台采纳标记），状态变化发通知刷新。
final class BearySyncEncryptionController: BearySyncEncryptionControlling {
    static let shared = BearySyncEncryptionController()

    private let lock = NSLock()
    private var pendingKey: BearySyncMasterKey?
    private var cachedState: BearySyncEncryptionState

    private init() {
        cachedState = Self.deriveState()
    }

    private static func deriveState() -> BearySyncEncryptionState {
        guard BearySyncEncryption.isEnabled else { return .off }
        // 无密钥、或本机密钥与云端标记对不上，都进待恢复。
        guard BearySyncEncryption.masterKey() != nil,
              !BearySyncEncryption.cloudKeyMismatch else {
            return .lockedMissingKey
        }
        return .on
    }

    var state: BearySyncEncryptionState {
        // 现读现算：引擎拉取对账采纳云端标记后，本机状态随之
        // 变待恢复／已开启，不等下一次本机操作才刷新。
        Self.deriveState()
    }

    private func refreshState(notify: Bool = true) {
        let next = Self.deriveState()
        lock.withLock { cachedState = next }
        if notify {
            // 本控制器非隔离，async 方法在协作池执行；观察者收到
            // 通知会直接重建界面，广播必须回主线程发，否则后台
            // 线程动 Auto Layout 直接闪退（150 真机实证）。
            DispatchQueue.main.async {
                BearyBroadcast.post(
                    name: .bearySyncEncryptionStateDidChange, object: nil)
            }
        }
    }

    func beginEnable() async throws -> String {
        // 已有钥匙（关闭后重开/本机已恢复）复用同一把，
        // 旧密文仍可解；没有才新生成待定密钥。
        let key = BearySyncEncryption.masterKey() ?? BearySyncMasterKey.generate()
        lock.withLock { pendingKey = key }
        return BearySyncRecoveryCode.encode(key)
    }

    func confirmEnable() async throws {
        guard let key = lock.withLock({ pendingKey }) else {
            throw BearySyncEncryptionError.unavailable
        }
        try key.saveToKeychain()
        BearySyncEncryption.invalidateCachedKey()
        BearySyncEncryption.isEnabled = true
        BearySyncEncryption.markerRemovalPending = false
        // 云端已有标记 keyID 时不覆盖：对不上说明云端是另一把
        // 钥匙，本机进待恢复而不是把标记改成自己的。
        if BearySyncEncryption.cloudKeyIDHex?.isEmpty != false {
            BearySyncEncryption.cloudKeyIDHex = key.keyIDHex
        }
        BearySyncEncryption.markRewritePending()
        lock.withLock { pendingKey = nil }
        refreshState()
        // 立刻踢一轮同步：写云端启用标记＋全量重写存量明文，
        // 不等用户下次手动同步才开始。
        BearyEntrySync.shared.kickForCurrentUser(force: true)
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
        BearySyncEncryption.isEnabled = false
        // 待引擎删云端启用标记；存量密文不逐个解密（见协议注释）。
        BearySyncEncryption.markerRemovalPending = true
        refreshState()
        BearyEntrySync.shared.kickForCurrentUser(force: true)
    }

    func importRecoveryCode(_ code: String) async throws {
        let key = try decode(code)
        // 云端标记带了 keyID 时先核对：输错另一把钥匙的恢复码
        // 当场拦下，不等同步时整片解不开才发现。
        if let expected = BearySyncEncryption.cloudKeyIDHex,
           !expected.isEmpty, key.keyIDHex != expected {
            throw BearySyncEncryptionError.invalidRecoveryCode(badGroup: nil)
        }
        try key.saveToKeychain()
        BearySyncEncryption.invalidateCachedKey()
        BearySyncEncryption.isEnabled = true
        BearySyncEncryption.markerRemovalPending = false
        BearySyncEncryption.cloudKeyIDHex = key.keyIDHex
        // 恢复后存量明文（开启前遗留）由本机接手重写。
        BearySyncEncryption.markRewritePending()
        refreshState()
        BearyEntrySync.shared.kickForCurrentUser(force: true)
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
/// 恢复码／关闭，本机没钥匙走输入恢复码（清空云端目前不可用）。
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
            renderOn()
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

    private func renderOn() {
        var rows: [UIView] = [statusRow()]
        let recoveryTitle = NSLocalizedString("settings.sync_encryption.recovery_code", comment: "")
        let recoveryDetail = NSLocalizedString("settings.sync_encryption.recovery_code_view", comment: "")
        rows.append(BearySettingsUI.makeTappableRow(
            content: bearySettingsNavContent(title: recoveryTitle, detail: recoveryDetail),
            accessibilityLabel: recoveryTitle,
            accessibilityValue: recoveryDetail,
            target: self, action: #selector(recoveryCodeTapped), pressStyle: .buttonAlpha
        ))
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
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
        // D21 存量重写状态明示：剩余条数如实报，未扫过不报完成。
        let rewriteLabel = makeLabel(
            font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        switch BearySyncEncryption.rewriteRemainingCount {
        case nil:
            rewriteLabel.text = NSLocalizedString(
                "settings.sync_encryption.rewrite_pending", comment: "")
        case .some(0):
            rewriteLabel.text = NSLocalizedString(
                "settings.sync_encryption.rewrite_done", comment: "")
        case .some(let remaining):
            rewriteLabel.text = String(
                format: NSLocalizedString(
                    "settings.sync_encryption.rewrite_remaining_format", comment: ""),
                remaining)
        }
        contentStack.addArrangedSubview(rewriteLabel)
        contentStack.addArrangedSubview(noteLabel(key: "settings.sync_encryption.enable_note"))
    }

    private func renderLocked() {
        // 解不开文案（方案定版原样）。
        contentStack.addArrangedSubview(noteLabel(key: "settings.sync_encryption.locked_note"))
        let importTitle = NSLocalizedString("settings.sync_encryption.input_title", comment: "")
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [
            BearySettingsUI.makeTappableRow(
                content: bearySettingsNavContent(title: importTitle, detail: nil),
                accessibilityLabel: importTitle,
                target: self, action: #selector(importTapped), pressStyle: .buttonAlpha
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
                let vc = BearySyncRecoveryCodeViewController(
                    mode: .enable(requiresSavedConfirmation: false),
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
        BearyClipboard.copyLocalOnly(code)
        BearyToast.show(
            in: view,
            message: NSLocalizedString("common.copied", comment: "")
        )
    }

    @objc private func saveToFileTapped() {
        let url = BearyPaths.temporary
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
        field.adjustsFontForContentSizeCategory = true
        // 内边距与全部多行输入框同档（12），文字不贴圆角边。
        field.textContainerInset = UIEdgeInsets(top: BearySpace.md, left: BearySpace.md, bottom: BearySpace.md, right: BearySpace.md)
        field.textContainer.lineFragmentPadding = 0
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
            .trimmed.isEmpty
        submitButton?.setEnabledVisual(filled && !isBusy)
    }

    @objc private func submitTapped() {
        guard !isBusy else { return }
        let code = (textView?.text ?? "")
            .trimmed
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
