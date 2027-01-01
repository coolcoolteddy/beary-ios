import UIKit
import UniformTypeIdentifiers

// 导入协调器：选文件 → 自动识别 → 预览页 → 确认后后台串行导入。
// 设置页「导入日记」与新用户导入引导共用同一条链（2026-12-19 抽出）：
// 不先选来源，选文件自动识别。只写本地落盘，不走登录、不走服务端；
// 游客读 -1 号桶（与 Markdown 导出同口径）。认不出时先试 AI 识别，
// 失败或置信度低时回落手动对字段页（PR-B）；AI 只做映射建议，导入
// 只在用户确认之后开始。纯文本（.md，如一叶日记）走脱敏切篇：本地
// 脱敏后调 segment 模式，按回的行号去本地原文建篇（analyzeThenSegment），
// 切篇不可用时同样回落手动对字段页——手动页的角色对应的是行种类，
// 日期行即分界。

/// Explicit recovery choices are local metadata only. The ordinary restore
/// still runs when no rows are chosen; the writer independently rechecks IDs.
private final class BearyBackupRecoveryPicker: UIStackView, UITableViewDataSource, UITableViewDelegate {
    struct Row {
        let id: String
        let title: String
        let date: String
    }

    nonisolated static func makeRows(_ entries: [Entry]) -> [Row] {
        var seen = Set<String>()
        var formatters = [TimeZone: DateFormatter]()
        return entries.compactMap { entry in
            guard entry.isContentExposable, entry.isSyncable,
                  let id = entry.id, !id.isEmpty, seen.insert(id).inserted else { return nil }
            let title = (entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // Never carry body, attachments, or raw Entry into UIKit.
            let date: String
            if let ms = entry.createdAt, ms != 0, ms != 1 {
                let zone = entry.diaryTimeZone
                let formatter: DateFormatter
                if let known = formatters[zone] {
                    formatter = known
                } else {
                    formatter = DateFormatter()
                    formatter.calendar = entry.diaryCalendar
                    formatter.timeZone = zone
                    formatter.dateStyle = .medium
                    formatter.timeStyle = .short
                    formatters[zone] = formatter
                }
                date = formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
            } else {
                date = NSLocalizedString("profile.photos.unknown_date", comment: "")
            }
            return Row(id: id, title: title.isEmpty ? NSLocalizedString("entry.untitled", comment: "") : String(title.prefix(120)),
                       date: date)
        }
    }

    private var rows: [Row]
    private let current: () -> Bool
    private(set) var selectedIDs = Set<String>()
    private var retired = false
    var isValid: Bool { !retired && current() }

    private let headerButton = UIButton(type: .system)
    private let table = UITableView(frame: .zero, style: .plain)
    private var tableHeight: NSLayoutConstraint?
    private var expanded = false
    private var observers = [NSObjectProtocol]()
    weak var sheetContent: BearyConfirmSheet.InlineContent?

    init(rows: [Row], current: @escaping () -> Bool) {
        self.rows = rows
        self.current = current
        super.init(frame: .zero)
        axis = .vertical
        backgroundColor = BearyColors.sheetCard
        layer.cornerRadius = BearyCorners.single
        clipsToBounds = true
        headerButton.tintColor = BearyColors.ink
        headerButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        headerButton.titleLabel?.adjustsFontForContentSizeCategory = true
        headerButton.titleLabel?.numberOfLines = 0
        headerButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize).isActive = true
        headerButton.addTarget(self, action: #selector(toggle), for: .touchUpInside)
        addArrangedSubview(headerButton)

        table.backgroundColor = .clear
        table.separatorColor = .separator
        table.dataSource = self
        table.delegate = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 56
        table.showsVerticalScrollIndicator = true
        // A bounded, reusable list, independent of the total number of backups.
        let height = table.heightAnchor.constraint(equalToConstant: 0)
        tableHeight = height
        height.isActive = true
        table.isHidden = true
        addArrangedSubview(table)
        updateHeader()
        for name in [UIApplication.willResignActiveNotification,
                     Notification.Name.bearyUserDidChange, BearyAPI.authEpochDidChange,
                     BearyLocalClearDurableState.didBeginNotification, .bearyLocalDataDidClear,
                     .bearyPeoplePrivacySourcesDidChange, .bearyPeopleExposureDidChange,
                     .bearyLocalEntriesDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.retire() }
            })
        }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private func updateHeader() {
        let title = retired ? NSLocalizedString("settings.backup.recover_retired", comment: "")
            : String(format: NSLocalizedString("settings.backup.recover_deleted", comment: ""), rows.count)
        var style = UIButton.Configuration.plain()
        style.title = title
        if !retired && !selectedIDs.isEmpty {
            style.subtitle = String(format: NSLocalizedString("settings.backup.recover_selected", comment: ""), selectedIDs.count)
        }
        style.image = retired ? nil : UIImage(systemName: expanded ? "chevron.up" : "chevron.down")
        style.imagePlacement = .trailing
        style.imagePadding = BearySpace.sm
        style.contentInsets = NSDirectionalEdgeInsets(top: BearySpace.sm, leading: BearySpace.lg, bottom: BearySpace.sm, trailing: BearySpace.lg)
        style.baseForegroundColor = BearyColors.ink
        headerButton.configuration = style
        headerButton.contentHorizontalAlignment = .leading
        headerButton.isEnabled = !retired
        headerButton.accessibilityLabel = title
        headerButton.accessibilityValue = retired ? nil
            : NSLocalizedString(expanded ? "settings.backup.recover_expanded" : "settings.backup.recover_collapsed", comment: "")
                + "，" + String(format: NSLocalizedString("settings.backup.recover_selected", comment: ""), selectedIDs.count)
    }

    @objc private func toggle() {
        guard isValid else { retire(); return }
        expanded.toggle()
        tableHeight?.constant = expanded ? CGFloat(min(rows.count, 3)) * 60 : 0
        table.isHidden = !expanded
        if expanded { table.reloadData() }
        updateHeader()
        sheetContent?.layoutDidChange?()
    }

    private func retire() {
        guard !retired else { return }
        retired = true
        expanded = false
        rows.removeAll()
        selectedIDs.removeAll()
        tableHeight?.constant = 0
        table.isHidden = true
        table.reloadData()
        updateHeader()
        sheetContent?.layoutDidChange?()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        isValid ? rows.count : 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let reuse = "backupRecoveryChoice"
        let cell = tableView.dequeueReusableCell(withIdentifier: reuse)
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: reuse)
        cell.backgroundColor = .clear
        cell.textLabel?.font = .preferredFont(forTextStyle: .body)
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.textLabel?.numberOfLines = 2
        cell.textLabel?.textColor = BearyColors.ink
        cell.detailTextLabel?.font = .preferredFont(forTextStyle: .caption1)
        cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
        cell.detailTextLabel?.textColor = BearyColors.gray
        // Always erase a reused cell before evaluating admission.
        cell.textLabel?.text = nil
        cell.detailTextLabel?.text = nil
        cell.accessoryType = .none
        cell.accessibilityLabel = nil
        cell.accessibilityTraits = [.button]
        guard isValid, rows.indices.contains(indexPath.row) else { return cell }
        let row = rows[indexPath.row]
        cell.textLabel?.text = row.title
        cell.detailTextLabel?.text = row.date
        cell.accessibilityLabel = row.title + "，" + row.date
        if selectedIDs.contains(row.id) {
            cell.accessoryType = .checkmark
            cell.accessibilityTraits.insert(.selected)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard isValid, rows.indices.contains(indexPath.row) else { retire(); return }
        let id = rows[indexPath.row].id
        if !selectedIDs.insert(id).inserted { selectedIDs.remove(id) }
        tableView.reloadRows(at: [indexPath], with: .none)
        updateHeader()
        BearyHaptics.selection()
    }
}

final class BearyDiaryImportCoordinator: NSObject {

    /// 在途协调器强持有：引导 sheet 收起后没人持有它，靠此处活到流程结束；
    /// 设置页同走此路，一次只跑一轮导入。
    private static var active: BearyDiaryImportCoordinator?

    private weak var presenter: UIViewController?
    /// 进度文案回调（设置页行尾副文案）；引导侧传 nil，靠 toast 报结果。
    private let onProgress: ((String?) -> Void)?
    /// 导入态变化回调（设置页同步行禁用态）。
    private let onImportingChanged: ((Bool) -> Void)?
    /// 预览／手动页呈现方式：设置页走 presentSettingsPage（EdgeDismiss），
    /// 引导侧由宿主直接 present。
    private let presentPage: (UIViewController) -> Void
    private var isImporting = false
    /// 识别中页（预览 v2 第 1 步）：选完文件先弹它，解析／AI 识别期间
    /// 一直在，认出进预览、认不出进手动、要同意／报错先收它再弹 sheet。
    /// 强持有：延迟呈现前没人持有它，弱引用会在弹出来前就释放；
    /// 收页时置 nil 释放（协调器本身由 active 强持有到流程结束）。
    private var recognizingPage: BearyDiaryImportRecognizingViewController?
    /// 流程代次：识别中页点返回取消后自增，迟到的解析／AI 回调按代次
    /// 不符直接丢弃并清临时文件，不把已取消的导入又弹回来。
    private var flowGeneration = 0
    // Snapshot the chosen file's session, including same-account logout/login.
    private struct GeneralImportScope {
        let accountId: Int
        let authEpoch: Int
        let sessionGeneration: Int

        var isCurrent: Bool {
            let session = SessionManager.shared
            return (session.currentUser?.id ?? -1) == accountId
                && session.currentAuthEpoch == authEpoch
                && session.currentSessionGeneration == sessionGeneration
        }
    }
    private var generalImportScope: GeneralImportScope?
    private var cloudConsentGeneration: Int?

    private func admitsGeneralImport(_ accountId: Int, generation: Int) -> Bool {
        guard generation == flowGeneration, presenter != nil,
              let scope = generalImportScope else { return false }
        if scope.accountId == accountId && scope.isCurrent { return true }
        resetDiaryImportState()
        presenter?.showToast(message: NSLocalizedString("settings.import.cancelled_account_switched", comment: ""))
        return false
    }

    private func allowsCloudImport(_ accountId: Int, generation: Int) -> Bool {
        guard generation == flowGeneration, cloudConsentGeneration == generation,
              let scope = generalImportScope, scope.accountId == accountId else { return false }
        return scope.isCurrent && presenter != nil && !SessionManager.shared.cloudSessionExpired
    }
    /// 是否仍在识别阶段（识别中页延迟呈现的守卫：小文件解析太快时
    /// 识别中页还没弹出来结果就到了，不许它再盖到预览页上）。
    private var isRecognizing = false

    private init(
        presenter: UIViewController,
        onProgress: ((String?) -> Void)?,
        onImportingChanged: ((Bool) -> Void)?,
        presentPage: @escaping (UIViewController) -> Void
    ) {
        self.presenter = presenter
        self.onProgress = onProgress
        self.onImportingChanged = onImportingChanged
        self.presentPage = presentPage
        super.init()
        let session = SessionManager.shared
        generalImportScope = GeneralImportScope(accountId: session.currentUser?.id ?? -1,
                                               authEpoch: session.currentAuthEpoch,
                                               sessionGeneration: session.currentSessionGeneration)
    }

    /// 设置页入口：进度写行尾副文案，预览／手动页走设置页呈现。
    static func startFromSettings(_ settings: BearySettingsViewController) {
        if BearyDiaryImportCoordinator.active?.presenter == nil { BearyDiaryImportCoordinator.active = nil }
        guard active == nil else { return }
        let coordinator = BearyDiaryImportCoordinator(
            presenter: settings,
            onProgress: { [weak settings] text in
                DispatchQueue.main.async {
                    settings?.importExportDetailLabel.text = text ?? ""
                    settings?.diaryImportButton.accessibilityValue = text
                }
            },
            onImportingChanged: { [weak settings] importing in
                settings?.isDiaryImporting = importing
                settings?.diaryImportButton.isEnabled = !importing
            },
            presentPage: { [weak settings] page in
                settings?.presentSettingsPage(page)
            })
        active = coordinator
        coordinator.presentPicker()
    }

    /// 新用户引导入口：宿主直接开文件选择器，进度不写行尾，
    /// 识别中／结果靠 toast（presenter 即 chrome 容器）。
    static func startOnboardingImport(from host: UIViewController) {
        _ = startFromHost(host, fileURL: nil)
    }

    /// 外部打开文件入口（D12 第一刀）：系统把 .zip／.md 拷贝进
    /// Documents/Inbox 后经 SceneDelegate 送到这里，不开选择器，
    /// 直接走与选文件同一条识别→预览→确认链；解析完删 Inbox
    /// 副本（原文件还在来源 App）。已有导入在途返回 false，
    /// 由容器排队重试，不静默吞文件。
    static func startImport(from host: UIViewController, fileURL: URL) -> Bool {
        startFromHost(host, fileURL: fileURL)
    }

    private static func startFromHost(_ host: UIViewController, fileURL: URL?) -> Bool {
        if BearyDiaryImportCoordinator.active?.presenter == nil { BearyDiaryImportCoordinator.active = nil }
        guard active == nil else { return false }
        let coordinator = BearyDiaryImportCoordinator(
            presenter: host,
            onProgress: nil,
            onImportingChanged: nil,
            presentPage: { [weak host] page in
                host?.present(page, animated: BearyMotion.animated(true))
            })
        active = coordinator
        if let fileURL = fileURL {
            coordinator.handleDiaryImportPicked(url: fileURL, deleteAfterParse: true)
        } else {
            coordinator.presentPicker()
        }
        return true
    }

    /// 冷启动清 Inbox 孤儿副本：排队中的打开文件在进程被杀后
    /// 只剩副本、意图已丢，不清会一直占存储（大 zip 尤其）。
    /// 本次冷启动刚送达的文件（exceptPaths）保留；路径比对
    /// 走解析符号链接后的形式，防 /private 前缀对不上误删。
    static func cleanStaleInboxCopies(exceptPaths: Set<String>) {
        guard let documents = BearyPaths.documents else { return }
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
        guard let contents = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) else { return }
        for item in contents where !exceptPaths.contains(item.resolvingSymlinksInPath().path) {
            try? FileManager.default.removeItem(at: item)
        }
    }

    private func finish() {
        if BearyDiaryImportCoordinator.active === self {
            BearyDiaryImportCoordinator.active = nil
        }
    }

    /// 开系统文件选择器。认自动识别的 .zip／.md／.lld（榴莲日记导出包）／
    /// .json／.csv／.db／.sqlite（榴莲库单文件），以及只能走脱敏 AI／
    /// 手动对字段兜底的 .txt／.html／.xml／.enex／.jsonl。不放开
    /// UTType.data：未知二进制选进来也认不出，还可能全量读入撑爆内存。
    /// 取消选择即结束本轮（documentPickerWasCancelled 复位）。
    private func presentPicker() {
        guard let presenter = presenter, presenter.presentedViewController == nil else { finish(); return }
        let markdownType = UTType(filenameExtension: "md") ?? UTType.plainText
        func dynamicType(_ ext: String, conformingTo parent: UTType) -> UTType {
            UTType(tag: ext, tagClass: .filenameExtension, conformingTo: parent) ?? parent
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [
            UTType.zip, markdownType, dynamicType("lld", conformingTo: .zip),
            UTType.json, UTType.commaSeparatedText, UTType.plainText, UTType.html,
            UTType.xml, dynamicType("enex", conformingTo: .xml),
            dynamicType("jsonl", conformingTo: .plainText),
            dynamicType("db", conformingTo: .data),
            dynamicType("sqlite", conformingTo: .data),
            // 旧版 Markdown 导出无扩展名、保存后落成 .bin 的包：
            // 放行 .bin 进选择器，解析按 PK 魔数认 zip（parse 先查
            // 魔数不看扩展名），非 zip 的 .bin 认不出照常 toast。
            dynamicType("bin", conformingTo: .data),
        ], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        presenter.present(picker, animated: BearyMotion.animated(true))
    }

    /// 进度文案：识别中／导入进度；nil = 清空。设置页写行尾副文案；
    /// 引导侧无行尾，识别进度由识别中页承担，不再 toast 打扰。
    private func setDiaryImportProgress(_ text: String?) {
        onProgress?(text)
    }

    /// 在途切号守卫：选文件时钉住的账号与当前账号不一致即取消，
    /// 不把整批写进已切走的旧桶（游客 -1 登录后同样取消、重新导入）。
    private func resetDiaryImportState() {
        // 复位即作废在途回调：解析／AI 迟到回来按代次不符丢弃，
        // 不复活已结束的流程（取消路径已自增，这里再增无妨）。
        flowGeneration += 1
        generalImportScope = nil
        cloudConsentGeneration = nil
        isRecognizing = false
        dismissRecognizingPage()
        isImporting = false
        onImportingChanged?(false)
        setDiaryImportProgress(nil)
        finish()
    }

    /// 弹识别中页。文件选择器／同意 sheet 的收起动画还没完时直接
    /// present 会被系统吞掉，延迟一拍再弹；延迟期间结果已到
    /// （isRecognizing 已关）就不弹了。
    private func presentRecognizingPage(state: BearyDiaryImportRecognizingViewController.State) {
        isRecognizing = true
        if let page = recognizingPage {
            page.update(state: state)
            return
        }
        let page = BearyDiaryImportRecognizingViewController(state: state)
        page.modalPresentationStyle = .fullScreen
        page.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        page.onCancel = { [weak self] in
            guard let self = self else { return }
            self.flowGeneration += 1
            self.resetDiaryImportState()
        }
        recognizingPage = page
        scheduleRecognizingPresentation(page: page, attempt: 0)
    }

    /// 延迟呈现识别中页：选择器／sheet 收起未完就隔一拍重试，
    /// 最多约 2 秒；结果先到（isRecognizing 关）自然放弃不弹。
    private func scheduleRecognizingPresentation(
        page: BearyDiaryImportRecognizingViewController, attempt: Int
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self, weak page] in
            guard let self = self, let page = page,
                  self.isRecognizing, self.recognizingPage === page,
                  page.presentingViewController == nil else { return }
            if self.presenter?.presentedViewController != nil {
                if attempt < 5 {
                    self.scheduleRecognizingPresentation(page: page, attempt: attempt + 1)
                } else {
                    // 重试耗尽放弃本页并清状态，后续 AI 阶段还能重新弹，
                    // 不留一个永远弹不出来的 recognizingPage 占位。
                    self.recognizingPage = nil
                    self.isRecognizing = false
                }
                return
            }
            self.presentPage(page)
        }
    }

    /// 收识别中页，收完再走下一步呈现（预览／手动／sheet），
    /// 防两个全屏页叠着 present 被吞。没弹出来过就直接走。
    private func dismissRecognizingPage(completion: (() -> Void)? = nil) {
        isRecognizing = false
        guard let page = recognizingPage else {
            completion?()
            return
        }
        recognizingPage = nil
        page.suppressCancelReport = true
        if page.isBeingPresented, let coordinator = page.transitionCoordinator {
            // 呈现动画还没完就收页：等动画结束再 dismiss，
            // 直接 dismiss 可能被系统忽略、completion 不来。
            coordinator.animate(alongsideTransition: nil) { _ in
                page.dismiss(animated: BearyMotion.animated(true)) {
                    completion?()
                }
            }
        } else if page.presentingViewController != nil {
            page.dismiss(animated: BearyMotion.animated(true)) {
                completion?()
            }
        } else {
            completion?()
        }
    }

    /// 选完文件：后台解析；认出了进预览页等用户确认（确认前不写盘）；
    /// 没认出、但结构可辨（CSV 列／JSON 键／纯文本行）时先试 AI 识别，
    /// 失败回落手动；连结构都没有只 toast、不进预览页。
    /// 纯文本走脱敏切篇（analyzeThenSegment），CSV/JSON 走字段映射（analyzeThenMap）。
    private func handleDiaryImportPicked(url: URL, deleteAfterParse: Bool = false) {
        isImporting = true
        onImportingChanged?(true)
        setDiaryImportProgress(NSLocalizedString("settings.import.picking", comment: ""))
        flowGeneration += 1
        let generation = flowGeneration
        presentRecognizingPage(state: .recognizing)
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        cloudConsentGeneration = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // ZIP 流式解压到临时文件，不整包读进内存；认不出走兜底
            // 探测时才读文件，且限大小（超限不读、直接 toast）。
            let result = BearyDiaryImport.parse(url: url, fileName: url.lastPathComponent)
            var structure: BearyDiaryImport.UnrecognizedStructure?
            if result == nil || (result?.restoreSpaceIssue == nil && result?.entries.isEmpty == true && result?.backup == nil && result?.backupInvalid != true && result?.budgetExceeded != true && result?.extractionIncomplete != true && result?.protectionRejectedEntries == 0 && result?.collectionLimitIssue == nil) {
                result?.cleanupTempFiles()
                let size = Int(FileManager.default.fileSize(at: url) ?? 0)
                if size <= BearyDiaryImport.maxTextFileBytes,
                   let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) {
                    structure = BearyDiaryImport.inspectUnrecognized(data: data, fileName: url.lastPathComponent)
                }
            }
            // Decide whether text can be segmented before showing any AI
            // consent or analysis UI. Work on the existing parse queue once.
            let segmentInput: BearyDiaryImportDesensitize.Desensitized?
            if accountId != SessionManager.localAccountId, let lines = structure?.textLines {
                segmentInput = BearyDiaryImportDesensitize.completeAutomaticInput(lines: lines)
            } else {
                segmentInput = nil
            }
            // 外部打开的 Inbox 副本：解析／结构探测已同步读完
            // （zip 解到临时目录、.md 读进内存），下游只用结果
            // 与文件名，副本到此删除，不占存储。选择器 asCopy
            // 的临时副本不走此路（系统自管）。
            if deleteAfterParse {
                try? FileManager.default.removeItem(at: url)
            }
            DispatchQueue.main.async {
                guard let self = self, generation == self.flowGeneration else {
                    result?.cleanupTempFiles()
                    return
                }
                // 先收识别中页再分流呈现（预览／手动／sheet／toast）。
                self.dismissRecognizingPage { [weak self] in
                guard let self = self, generation == self.flowGeneration else {
                    result?.cleanupTempFiles()
                    return
                }
                guard let presenter = self.presenter else {
                    result?.cleanupTempFiles()
                    self.resetDiaryImportState()
                    return
                }
                guard self.admitsGeneralImport(accountId, generation: generation) else {
                    result?.cleanupTempFiles()
                    return
                }
                if let result = result, let issue = result.collectionLimitIssue {
                    result.cleanupTempFiles()
                    self.resetDiaryImportState()
                    self.showCollectionLimit(issue)
                    return
                }
                // 真备份包：校验没过整包拒绝明说；校验过先明说
                // 范围与计数、确认后合并恢复（不进导入预览）。
                if let issue = result?.restoreSpaceIssue {
                    result?.cleanupTempFiles()
                    self.resetDiaryImportState()
                    presenter.showToast(message: Self.restoreSpaceMessage(issue))
                    return
                }
                if let result = result, result.backupInvalid {
                    result.cleanupTempFiles()
                    self.resetDiaryImportState()
                    presenter.showToast(message: NSLocalizedString(result.budgetExceeded
                        ? "settings.import.budget_exceeded" : "settings.backup.invalid", comment: ""))
                    return
                }
                if let result = result, let package = result.backup {
                    self.presentBackupRestoreConfirm(
                        result: result, package: package, accountId: accountId)
                    return
                }
                if let result = result, !result.entries.isEmpty {
                    if result.budgetExceeded || result.extractionIncomplete {
                        // 部分内容因超限／损坏未解出：先明说再进预览，
                        // 不让用户以为整包都认全了。损坏口径优先于
                        // 超限口径（两者同现时「没解开」仍属实）。
                        guard presenter.presentedViewController == nil else {
                            result.cleanupTempFiles()
                            self.resetDiaryImportState()
                            return
                        }
                        BearyConfirmSheet.show(
                            from: presenter,
                            title: NSLocalizedString("settings.import.budget_exceeded_title", comment: ""),
                            message: NSLocalizedString(result.extractionIncomplete
                                ? "settings.import.extraction_incomplete_partial"
                                : "settings.import.budget_exceeded_partial", comment: ""),
                            actions: [
                                BearyConfirmSheet.Action(title: NSLocalizedString("settings.import.budget_exceeded_continue", comment: ""), style: .default, handler: { [weak self] in
                                    guard let self, self.admitsGeneralImport(accountId, generation: generation) else {
                                        result.cleanupTempFiles()
                                        return
                                    }
                                    self.presentImportPreview(result: result, accountId: accountId)
                                }),
                                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel, handler: { [weak self] in
                                    result.cleanupTempFiles()
                                    self?.resetDiaryImportState()
                                }),
                            ],
                            onDismissWithoutAction: { [weak self] in
                                result.cleanupTempFiles()
                                self?.resetDiaryImportState()
                            }
                        )
                        return
                    }
                    self.presentImportPreview(result: result, accountId: accountId)
                    return
                }
                if let result = result, result.budgetExceeded || result.extractionIncomplete {
                    result.cleanupTempFiles()
                    self.resetDiaryImportState()
                    self.presenter?.showToast(message: NSLocalizedString(result.extractionIncomplete
                        ? "settings.import.extraction_incomplete"
                        : "settings.import.budget_exceeded", comment: ""))
                    return
                }
                // 认出榴莲库却一篇都没有：说清是库里没可导的篇，
                // 不再落到笼统的「没有认出日记」让人以为格式不支持。
                if let result = result, result.kind == .durian {
                    result.cleanupTempFiles()
                    self.resetDiaryImportState()
                    self.presenter?.showToast(message: NSLocalizedString("settings.import.durian_empty", comment: ""))
                    return
                }
                if let result = result, result.protectionRejectedEntries > 0 {
                    result.cleanupTempFiles()
                    self.resetDiaryImportState()
                    presenter.showToast(message: NSLocalizedString("settings.import.empty", comment: "")
                        + " · " + String(format: NSLocalizedString("settings.import.skipped", comment: ""), result.skippedEntries))
                    return
                }
                guard let structure = structure else {
                    self.resetDiaryImportState()
                    let lower = url.lastPathComponent.lowercased()
                    let isArchive = lower.hasSuffix(".zip") || lower.hasSuffix(".lld")
                        || lower.hasSuffix(".db") || lower.hasSuffix(".sqlite")
                        || lower.hasSuffix(".bin")
                    // 识别失败页同一联系入口：认不出时不只 toast，
                    // 给「联系 Beary 团队适配」直达反馈页预填。
                    BearyConfirmSheet.show(
                        from: presenter,
                        title: NSLocalizedString(
                            isArchive ? "settings.import.unrecognized_file" : "settings.import.empty",
                            comment: ""),
                        message: nil,
                        actions: [
                            BearyConfirmSheet.Action(
                                title: NSLocalizedString("onboarding.import.contact_action", comment: ""),
                                style: .default,
                                handler: {
                                    BearyImportOnboarding.presentContactFeedback(from: presenter)
                                }),
                            BearyConfirmSheet.Action(
                                title: NSLocalizedString("common.cancel", comment: ""),
                                style: .cancel,
                                handler: {}),
                        ])
                    return
                }
                // AI 识别门（纯本地定版＋续查 17）：默认手动对字段；
                // 未登录不发请求。云端分析为可选：每次导入都独立明示
                // 脱敏非 100%，用户点确认才发，取消走手动映射，
                // 不因曾经同意过而默认自动发送。
                if !structure.allowsCloudAnalysis || accountId == SessionManager.localAccountId || SessionManager.shared.cloudSessionExpired {
                    self.presentManualMapping(structure: structure, suggestion: nil, noteKey: nil, accountId: accountId)
                } else if structure.textLines != nil && segmentInput == nil {
                    self.presentManualMapping(structure: structure, suggestion: nil,
                        noteKey: "settings.import.ai_text_too_long", accountId: accountId)
                } else {
                    BearyConfirmSheet.show(
                        from: presenter,
                        title: NSLocalizedString("settings.import.ai_consent_title", comment: ""),
                        message: NSLocalizedString("settings.import.ai_consent_message", comment: ""),
                        actions: [
                            BearyConfirmSheet.Action(title: NSLocalizedString("settings.import.ai_consent_confirm", comment: ""), style: .default, handler: { [weak self] in
                                guard let self, self.admitsGeneralImport(accountId, generation: generation) else { return }
                                self.cloudConsentGeneration = generation
                                BearyDiaryImportAnalyze.recordConsent(accountId: accountId)
                                if let segmentInput {
                                    self.analyzeThenSegment(structure: structure, input: segmentInput, accountId: accountId)
                                } else {
                                    self.analyzeThenMap(structure: structure, accountId: accountId)
                                }
                            }),
                            BearyConfirmSheet.Action(title: NSLocalizedString("settings.import.manual_title", comment: ""), style: .cancel, handler: { [weak self] in
                                guard let self, self.admitsGeneralImport(accountId, generation: generation) else { return }
                                self.presentManualMapping(structure: structure, suggestion: nil, noteKey: nil, accountId: accountId)
                            }),
                        ],
                        onDismissWithoutAction: { [weak self] in
                            guard let self, self.admitsGeneralImport(accountId, generation: generation) else { return }
                            self.presentManualMapping(structure: structure, suggestion: nil, noteKey: nil, accountId: accountId)
                        }
                    )
                }
                }
            }
        }
    }

    /// 备份恢复确认：清单计数＋范围明说（不含暗格、本机更新
    /// 的篇保留、包内缺媒体数），确认才合并恢复。
    private func backupCount(_ key: String, _ count: Int) -> String {
        NSString.localizedStringWithFormat(NSLocalizedString(key, comment: "") as NSString, count) as String
    }

    private func presentBackupRestoreConfirm(
        result: BearyDiaryImport.ParseResult,
        package: BearyBackup.RestorePackage,
        accountId: Int
    ) {
        guard let presenter = presenter, presenter.presentedViewController == nil else {
            result.cleanupTempFiles()
            resetDiaryImportState()
            return
        }
        let originalFlow = flowGeneration
        guard let scope = generalImportScope, scope.accountId == accountId, scope.isCurrent else {
            result.cleanupTempFiles()
            resetDiaryImportState()
            return
        }
        // Fence the choice to the actual session and local library, not merely
        // the account ID. The same guard is carried through the restore.
        let owner = BearyPeoplePublicationFence.shared.rowOwnerGeneration
        let clear = BearyCloudKitCheckpointStore.currentClearEpoch
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        let purge = BearyEntrySync.shared.purgeGeneration(forAccountId: accountId)
        let current: () -> Bool = {
            scope.isCurrent
                && BearyPeoplePublicationFence.shared.rowOwnerGeneration == owner
                && BearyCloudKitCheckpointStore.currentClearEpoch == clear
                && BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purge
                && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak presenter] in
            let rows = current()
                ? BearyBackupRecoveryPicker.makeRows(package.recoverableDiaries(accountId: accountId))
                : []
            DispatchQueue.main.async {
                guard let self, self.flowGeneration == originalFlow else {
                    result.cleanupTempFiles()
                    return
                }
                guard current(), self.admitsGeneralImport(accountId, generation: originalFlow),
                      let presenter, self.presenter === presenter, presenter.presentedViewController == nil else {
                    result.cleanupTempFiles()
                    if self.flowGeneration == originalFlow { self.resetDiaryImportState() }
                    return
                }
                self.showBackupRestoreConfirmation(result: result, package: package, accountId: accountId,
                                                   rows: rows, current: current, originalFlow: originalFlow)
            }
        }
    }

    private func showBackupRestoreConfirmation(
        result: BearyDiaryImport.ParseResult,
        package: BearyBackup.RestorePackage,
        accountId: Int,
        rows: [BearyBackupRecoveryPicker.Row],
        current: @escaping () -> Bool,
        originalFlow: Int
    ) {
        guard let presenter, presenter.presentedViewController == nil else {
            result.cleanupTempFiles()
            if flowGeneration == originalFlow { resetDiaryImportState() }
            return
        }
        let selection = rows.isEmpty ? nil : BearyBackupRecoveryPicker(rows: rows, current: current)
        let inlineContent = selection.map { BearyConfirmSheet.InlineContent(view: $0) }
        selection?.sheetContent = inlineContent
        let counts = package.manifest.counts
        var message = String(
            format: NSLocalizedString("settings.backup.restore_message", comment: ""),
            backupCount("settings.backup.diary_count", counts.diaries),
            backupCount("settings.backup.draft_count", counts.drafts),
            backupCount("settings.backup.trash_count", counts.trash),
            backupCount("settings.backup.media_count", counts.mediaFiles))
        if let markers = package.payload.diaryBackupRetiredHashes, !markers.isEmpty {
            message += "\n" + String(format: NSLocalizedString("settings.backup.v3_restore", comment: ""), markers.count)
        }
        if package.conflictCount > 0 {
            message += "\n" + backupCount("settings.backup.conflicts.import", package.conflictCount)
        }
        if package.manifest.missingMedia > 0 {
            message += " " + (NSString.localizedStringWithFormat(
                NSLocalizedString("settings.backup.missing_media", comment: "") as NSString,
                package.manifest.missingMedia) as String)
        }
        BearyConfirmSheet.show(
            from: presenter,
            title: NSLocalizedString("settings.backup.restore_title", comment: ""),
            message: message,
            actions: [
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("settings.backup.restore_confirm", comment: ""),
                    style: .default, handler: { [weak self] in
                        guard let self, self.admitsGeneralImport(accountId, generation: originalFlow),
                              current(), selection?.isValid != false else {
                            result.cleanupTempFiles()
                            if let self, self.flowGeneration == originalFlow { self.resetDiaryImportState() }
                            return
                        }
                        var prepared = package
                        prepared.recoverAsCopies = selection?.selectedIDs ?? []
                        self.runBackupRestore(
                            result: result, package: prepared, accountId: accountId, originalScope: current)
                    }),
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("common.cancel", comment: ""),
                    style: .cancel, handler: { [weak self] in
                        result.cleanupTempFiles()
                        if let self, self.flowGeneration == originalFlow { self.resetDiaryImportState() }
                    }),
            ],
            inlineContent: inlineContent,
            onDismissWithoutAction: { [weak self] in
                result.cleanupTempFiles()
                if let self, self.flowGeneration == originalFlow { self.resetDiaryImportState() }
            })
    }

    private static func restoreSpaceMessage(_ issue: BearyBackupPackage.RestoreSpaceIssue) -> String {
        switch issue {
        case .unavailable:
            return NSLocalizedString("settings.backup.space_unknown", comment: "")
        case .shortage(let bytes):
            let amount = ByteCountFormatter.string(fromByteCount: max(1_000_000, bytes), countStyle: .file)
            return String(format: NSLocalizedString("settings.backup.space_short", comment: ""), amount)
        }
    }

    private func runBackupRestore(
        result: BearyDiaryImport.ParseResult,
        package: BearyBackup.RestorePackage,
        accountId: Int,
        retry: BearyBackup.DiaryRetry? = nil,
        originalScope: (() -> Bool)? = nil
    ) {
        let flow = flowGeneration
        guard let scope = generalImportScope, scope.accountId == accountId, scope.isCurrent else {
            result.cleanupTempFiles()
            resetDiaryImportState()
            presenter?.showToast(message: NSLocalizedString("settings.import.cancelled_account_switched", comment: ""))
            return
        }
        let owner = BearyPeoplePublicationFence.shared.rowOwnerGeneration
        let clear = BearyCloudKitCheckpointStore.currentClearEpoch
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        let purge = BearyEntrySync.shared.purgeGeneration(forAccountId: accountId)
        let current: () -> Bool = originalScope ?? {
            scope.isCurrent
                && BearyPeoplePublicationFence.shared.rowOwnerGeneration == owner
                && BearyCloudKitCheckpointStore.currentClearEpoch == clear
                && BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purge
                && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
        }
        setDiaryImportProgress(NSLocalizedString("settings.backup.restoring", comment: ""))
        BearyBackup.restore(package, accountId: accountId, retry: retry, shouldContinue: current) { [weak self] report in
            guard let self, self.flowGeneration == flow else {
                result.cleanupTempFiles()
                return
            }
            let finish: () -> Void = { [weak self] in
                result.cleanupTempFiles()
                guard let self, self.flowGeneration == flow else { return }
                self.resetDiaryImportState()
            }
            guard current() else {
                finish()
                self.presenter?.showToast(message: NSLocalizedString("settings.import.cancelled_account_switched", comment: ""))
                return
            }
            if let issue = report.collectionLimitIssue {
                finish()
                self.showCollectionLimit(issue)
                return
            }
            if let issue = report.spaceIssue, retry == nil {
                finish()
                self.presenter?.showToast(message: Self.restoreSpaceMessage(issue))
                return
            }
            var parts: [String] = [
                String(format: NSLocalizedString("settings.backup.restored", comment: ""),
                       self.backupCount("settings.backup.diary_count", report.diaries),
                       self.backupCount("settings.backup.draft_count", report.drafts),
                       self.backupCount("settings.backup.trash_count", report.trash)),
            ]
            if report.restoredConflictCount > 0 {
                parts.append(self.backupCount("settings.backup.conflicts.restored", report.restoredConflictCount))
            }
            if report.existingConflictCount > 0 {
                parts.append(self.backupCount("settings.backup.conflicts.existing", report.existingConflictCount))
            }
            if report.skippedConflictCount > 0 {
                parts.append(self.backupCount("settings.backup.conflicts.skipped", report.skippedConflictCount))
            }
            if report.incompleteStickerLibrary {
                parts.append(NSLocalizedString("settings.backup.incomplete_sticker_library", comment: ""))
            }
            if report.deferredAttachmentDeletes > 0 {
                parts.append(String(format: NSLocalizedString("settings.backup.deferred_attachment_deletes", comment: ""),
                                    report.deferredAttachmentDeletes))
            }
            if report.interrupted {
                parts.append(NSLocalizedString("settings.backup.interrupted", comment: ""))
            }
            if report.keptCrossDay > 0 {
                parts.append(String(format: NSLocalizedString("settings.backup.cross_day", comment: ""), report.keptCrossDay))
            }
            if report.skippedRelatedRecords > 0 {
                parts.append(String(format: NSLocalizedString("settings.backup.skipped_related", comment: ""),
                                    report.skippedRelatedRecords))
            }
            if report.skippedRetiredDiaries > 0 {
                parts.append(String(format: NSLocalizedString("settings.backup.skipped_retired", comment: ""),
                                    report.skippedRetiredDiaries))
            }
            if report.acceptedDiaryMarkers > 0 {
                parts.append(String(format: NSLocalizedString("settings.backup.marker_saved", comment: ""),
                                    report.acceptedDiaryMarkers))
            }
            if report.ignoredDiaryMarkers > 0 {
                parts.append(String(format: NSLocalizedString("settings.backup.marker_ignored", comment: ""),
                                    report.ignoredDiaryMarkers))
            }
            if report.protectedDiaries > 0 {
                parts.append(String(format: NSLocalizedString("settings.backup.protected_diaries", comment: ""),
                                    report.protectedDiaries))
            }
            if report.keptUnverified > 0 {
                parts.append(String(format: NSLocalizedString("settings.backup.unverified", comment: ""), report.keptUnverified))
            }
            if report.diariesSkippedNewer > 0 {
                parts.append(NSString.localizedStringWithFormat(
                    NSLocalizedString("settings.backup.skipped_newer", comment: "") as NSString,
                    report.diariesSkippedNewer) as String)
            }
            if report.missingMedia > 0 {
                parts.append(NSString.localizedStringWithFormat(
                    NSLocalizedString("settings.backup.missing_media", comment: "") as NSString,
                    report.missingMedia) as String)
            }
            if report.failed > 0 {
                parts.append(String(
                    format: NSLocalizedString("settings.backup.restore_failed_count", comment: ""),
                    report.failed))
            }
            if report.cancelled {
                parts.append(NSLocalizedString("settings.backup.restore_cancelled", comment: ""))
            }
            let message = report.spaceIssue.map { Self.restoreSpaceMessage($0) }
                ?? parts.joined(separator: NSLocalizedString("common.list_separator", comment: ""))
            BearyDevLastTransfer.record(message)
            let failures = report.spaceIssue == nil ? report.retry : (retry ?? report.retry)
            guard failures.count > 0, !report.cancelled, !report.interrupted,
                  let host = self.presenter, host.viewIfLoaded?.window != nil,
                  host.presentedViewController == nil, UIApplication.shared.applicationState == .active else {
                finish()
                self.presenter?.showToast(message: message)
                return
            }
            BearyConfirmSheet.show(
                from: host, title: NSLocalizedString("settings.backup.restore_title", comment: ""),
                message: message, actions: [
                    BearyConfirmSheet.Action(
                        title: NSLocalizedString("settings.backup.retry_failed_diaries", comment: ""),
                        style: .default, handler: { [weak self] in
                            guard let self, self.flowGeneration == flow, current(),
                                  self.presenter?.viewIfLoaded?.window != nil,
                                  UIApplication.shared.applicationState == .active else {
                                finish()
                                return
                            }
                            self.runBackupRestore(result: result, package: package, accountId: accountId,
                                                  retry: failures, originalScope: current)
                        }),
                    BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""),
                                             style: .cancel, handler: finish)
                ], onDismissWithoutAction: finish)
        }
    }

    private func presentImportPreview(result: BearyDiaryImport.ParseResult, accountId: Int) {
        let generation = flowGeneration
        guard admitsGeneralImport(accountId, generation: generation), let scope = generalImportScope else {
            result.cleanupTempFiles()
            return
        }
        // 预告要读本机全量日记算重复，走后台算完再弹预览，首帧数字即准；
        // 顺序传 result.entries 原序，与 runImport 实际导入顺序一致。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard scope.isCurrent else {
                DispatchQueue.main.async {
                    _ = self?.admitsGeneralImport(accountId, generation: generation)
                    result.cleanupTempFiles()
                }
                return
            }
            var forecast = BearyDiaryImport.previewForecast(
                entries: result.entries, accountId: accountId,
                batchSkippedMedia: result.skippedMedia,
                batchSkippedVoice: result.skippedVoice,
                batchSkippedVideo: result.skippedVideo)
            forecast.otherSkipped += result.skippedEntries
            let finalForecast = forecast
            DispatchQueue.main.async {
                guard let self, self.admitsGeneralImport(accountId, generation: generation) else {
                    result.cleanupTempFiles()
                    return
                }
                let preview = BearyDiaryImportPreviewViewController(entries: result.entries, forecast: finalForecast)
                preview.modalPresentationStyle = .fullScreen
                preview.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
                preview.onConfirm = { [weak self, weak preview] in
                    preview?.dismiss(animated: BearyMotion.animated(true))
                    guard let self, self.admitsGeneralImport(accountId, generation: generation) else {
                        result.cleanupTempFiles()
                        return
                    }
                    self.runDiaryImport(result: result, accountId: accountId)
                }
                preview.onCancel = { [weak self] in
                    result.cleanupTempFiles()
                    self?.resetDiaryImportState()
                }
                self.dismissRecognizingPage { [weak self] in
                    guard let self, self.admitsGeneralImport(accountId, generation: generation) else {
                        result.cleanupTempFiles()
                        return
                    }
                    self.presentPage(preview)
                }
            }
        }
    }

    /// 自动识别认不出、但结构可辨：先试 AI 拿映射建议；置信度低或映射
    /// 缺日期／正文时不采信建议，纯手动；AI 不可用／限流／断网时带一句
    /// 提示回落手动。未登录（401）等其余失败静默回落手动。
    private func analyzeThenMap(structure: BearyDiaryImport.UnrecognizedStructure, accountId: Int) {
        let generation = flowGeneration
        guard admitsGeneralImport(accountId, generation: generation) else { return }
        guard structure.allowsCloudAnalysis,
              allowsCloudImport(accountId, generation: generation) else {
            presentManualMapping(structure: structure, suggestion: nil, noteKey: nil, accountId: accountId)
            return
        }
        setDiaryImportProgress(NSLocalizedString("settings.import.ai_analyzing", comment: ""))
        presentRecognizingPage(state: .analyzing)
        BearyDiaryImportAnalyze.analyze(structure: structure, authorized: { [weak self] in
            self?.allowsCloudImport(accountId, generation: generation) == true
        }) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, generation == self.flowGeneration else { return }
                guard self.admitsGeneralImport(accountId, generation: generation) else { return }
                switch result {
                case .success(let mapping)
                    where mapping.isUsable && mapping.confidence >= BearyDiaryImportAnalyze.lowConfidenceThreshold:
                    self.presentManualMapping(
                        structure: structure, suggestion: mapping.fieldMapping,
                        noteKey: "settings.import.ai_suggestion", accountId: accountId)
                case .success:
                    self.presentManualMapping(
                        structure: structure, suggestion: nil,
                        noteKey: nil, accountId: accountId)
                case .failure(let failure):
                    let noteKey: String? = {
                        switch failure {
                        case .unavailable, .modelError, .network:
                            return "settings.import.ai_unavailable"
                        case .rateLimited:
                            return "settings.import.ai_rate_limited"
                        default:
                            return nil
                        }
                    }()
                    self.presentManualMapping(
                        structure: structure, suggestion: nil,
                        noteKey: noteKey, accountId: accountId)
                }
            }
        }
    }

    /// 纯文本（.md）认不出时：本地脱敏后调 segment 模式切篇；切篇可用
    /// 且置信度够时，按回的行号去本地原文建篇，建出篇来进预览页等用户
    /// 确认（预览里看到的是本地原文，不是 AI 回的内容）；切篇一篇都建
    /// 不出来、低置信度、或 AI 不可用／限流／断网时，回落手动对字段页
    /// （roles 可预填 segment 的映射建议，日期行即分界）。绝不编造日期。
    private func analyzeThenSegment(structure: BearyDiaryImport.UnrecognizedStructure,
                                    input desensitized: BearyDiaryImportDesensitize.Desensitized,
                                    accountId: Int) {
        let generation = flowGeneration
        guard admitsGeneralImport(accountId, generation: generation) else { return }
        guard structure.allowsCloudAnalysis, allowsCloudImport(accountId, generation: generation) else {
            presentManualMapping(structure: structure, suggestion: nil, noteKey: nil, accountId: accountId)
            return
        }
        guard let textLines = structure.textLines, !desensitized.wasTruncated,
              desensitized.sentLines.count == textLines.count else {
            presentManualMapping(structure: structure, suggestion: nil,
                noteKey: "settings.import.ai_text_too_long", accountId: accountId)
            return
        }
        setDiaryImportProgress(NSLocalizedString("settings.import.ai_analyzing", comment: ""))
        presentRecognizingPage(state: .analyzing)
        BearyDiaryImportAnalyze.segment(
            fileKind: structure.fileKind,
            structure: desensitized.structure,
            samples: desensitized.samples,
            authorized: { [weak self] in
                self?.allowsCloudImport(accountId, generation: generation) == true
            }
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, generation == self.flowGeneration else { return }
                guard self.admitsGeneralImport(accountId, generation: generation) else { return }
                switch result {
                case .success(let segment)
                    where segment.isUsable && segment.mapping.confidence >= BearyDiaryImportAnalyze.lowConfidenceThreshold:
                    let built = BearyDiaryImport.buildEntriesFromSegments(
                        lines: textLines, segments: segment.entries,
                        mapping: segment.mapping, visibleLineCount: desensitized.sentLines.count)
                    if built.entries.isEmpty {
                        self.presentManualMapping(
                            structure: structure, suggestion: segment.mapping.fieldMapping,
                            noteKey: "settings.import.ai_suggestion", accountId: accountId)
                    } else {
                        let result = BearyDiaryImport.ParseResult(
                            kind: .generic, entries: built.entries,
                            skippedEntries: built.skipped,
                            skippedMedia: structure.skippedImageCount)
                        self.presentImportPreview(result: result, accountId: accountId)
                    }
                case .success(let segment):
                    let suggestion = segment.mapping.confidence >= BearyDiaryImportAnalyze.lowConfidenceThreshold
                        ? segment.mapping.fieldMapping : nil
                    self.presentManualMapping(
                        structure: structure, suggestion: suggestion,
                        noteKey: suggestion == nil ? nil : "settings.import.ai_suggestion",
                        accountId: accountId)
                case .failure(let failure):
                    let noteKey: String? = {
                        switch failure {
                        case .unavailable, .modelError, .network:
                            return "settings.import.ai_unavailable"
                        case .rateLimited:
                            return "settings.import.ai_rate_limited"
                        default:
                            return nil
                        }
                    }()
                    self.presentManualMapping(
                        structure: structure, suggestion: nil,
                        noteKey: noteKey, accountId: accountId)
                }
            }
        }
    }

    private func presentManualMapping(
        structure: BearyDiaryImport.UnrecognizedStructure,
        suggestion: BearyDiaryImport.FieldMapping?,
        noteKey: String?,
        accountId: Int
    ) {
        let generation = flowGeneration
        guard admitsGeneralImport(accountId, generation: generation) else { return }
        setDiaryImportProgress(nil)
        let manual = BearyDiaryImportManualMappingViewController(
            structure: structure, suggestion: suggestion, noteKey: noteKey,
            cloudAuthorized: { [weak self] in
                self?.allowsCloudImport(accountId, generation: generation) == true
            })
        manual.modalPresentationStyle = .fullScreen
        manual.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        manual.onConfirm = { [weak self, weak manual] mapping in
            // 等 dismiss 动画完成再弹预览：动画期间 presentedViewController
            // 仍是手动页，presentSettingsPage 的 guard 会把预览吞掉且
            // 导入行锁死（D11-1）。
            manual?.dismiss(animated: BearyMotion.animated(true)) {
                guard let self, self.admitsGeneralImport(accountId, generation: generation) else { return }
                self.confirmManualMapping(structure: structure, mapping: mapping, accountId: accountId)
            }
        }
        manual.onCancel = { [weak self] in
            self?.resetDiaryImportState()
        }
        dismissRecognizingPage { [weak self] in
            guard let self, self.admitsGeneralImport(accountId, generation: generation) else { return }
            self.presentPage(manual)
        }
    }

    /// 手动页确认映射后：按映射建待导入篇，0 篇仍 toast；有篇进现有预览页，
    /// 再由用户点「导入」才开始导。
    private func confirmManualMapping(
        structure: BearyDiaryImport.UnrecognizedStructure,
        mapping: BearyDiaryImport.FieldMapping,
        accountId: Int
    ) {
        guard admitsGeneralImport(accountId, generation: flowGeneration) else { return }
        let built = BearyDiaryImport.buildEntries(from: structure, mapping: mapping)
        guard !built.entries.isEmpty else {
            resetDiaryImportState()
            let empty = NSLocalizedString("settings.import.empty", comment: "")
            let message = built.skipped > 0
                ? empty + " · " + String(format: NSLocalizedString("settings.import.skipped", comment: ""), built.skipped)
                : empty
            presenter?.showToast(message: message)
            return
        }
        let result = BearyDiaryImport.ParseResult(
            kind: .generic, entries: built.entries,
            skippedEntries: built.skipped,
            skippedMedia: structure.skippedImageCount)
        presentImportPreview(result: result, accountId: accountId)
    }

    /// 预览页确认后：后台串行导，行副文案显示进度；完成 toast 说清完整度
    /// （导入／跳过含解析跳过／失败／未导照片），部分失败不吞失败篇数。
    /// 整批失败（0 篇导入且无跳过）才报失败重试。
    private func showCollectionLimit(_ issue: BearyExportCollections.CollectionLimitIssue) {
        let section: String
        switch issue.section {
        case .comments: section = NSLocalizedString("settings.import.collection_limit.comments", comment: "")
        case .snapshotGroups: section = NSLocalizedString("settings.import.collection_limit.snapshot_groups", comment: "")
        case .snapshots: section = NSLocalizedString("settings.import.collection_limit.snapshots", comment: "")
        case .books: section = NSLocalizedString("settings.import.collection_limit.books", comment: "")
        case .bookAssignments: section = NSLocalizedString("settings.import.collection_limit.book_assignments", comment: "")
        case .bookmarks: section = NSLocalizedString("settings.import.collection_limit.bookmarks", comment: "")
        }
        let actual = NumberFormatter.localizedString(from: NSNumber(value: issue.count), number: .decimal)
        let maximum = NumberFormatter.localizedString(from: NSNumber(value: issue.limit), number: .decimal)
        let message = String(format: NSLocalizedString("settings.import.collection_limit.message", comment: ""),
                             section, actual, maximum)
        BearyDevLastTransfer.record(message)
        guard let presenter else { return }
        BearyConfirmSheet.show(from: presenter,
            title: NSLocalizedString("settings.import.collection_limit.title", comment: ""),
            message: message,
            actions: [BearyConfirmSheet.Action(title: NSLocalizedString("common.got_it", comment: ""), style: .default, handler: {})])
    }

    private func runDiaryImport(result: BearyDiaryImport.ParseResult, accountId: Int) {
        guard admitsGeneralImport(accountId, generation: flowGeneration), let scope = generalImportScope else {
            result.cleanupTempFiles()
            return
        }
        BearyDiaryImport.runImport(entries: result.entries, collections: result.collections, accountId: accountId, shouldContinue: {
            scope.isCurrent
        }, progress: { [weak self] done, total in
            self?.setDiaryImportProgress(String(format: NSLocalizedString("settings.import.importing", comment: ""), done, total))
        }, completion: { [weak self] outcome in
            result.cleanupTempFiles()
            guard let self = self else { return }
            self.resetDiaryImportState()
            if outcome.cancelledAccountSwitched {
                BearyDevLastTransfer.record(NSLocalizedString("settings.import.cancelled_account_switched", comment: ""))
                self.presenter?.showToast(message: NSLocalizedString("settings.import.cancelled_account_switched", comment: ""))
                return
            }
            if let issue = outcome.collectionLimitIssue {
                self.showCollectionLimit(issue)
                return
            }
            let skipped = outcome.skipped + result.skippedEntries
            if outcome.failed > 0, outcome.imported == 0, skipped == 0 {
                BearyDevLastTransfer.record(NSLocalizedString("settings.import.failed_retry", comment: ""))
                self.presenter?.showToast(message: NSLocalizedString("settings.import.failed_retry", comment: ""))
                return
            }
            var parts: [String] = []
            if outcome.imported > 0 || skipped == 0 {
                parts.append(String(format: NSLocalizedString("settings.import.imported", comment: ""), outcome.imported, skipped))
            } else {
                parts.append(String(format: NSLocalizedString("settings.import.skipped", comment: ""), skipped))
            }
            if outcome.failed > 0 {
                parts.append(String(format: NSLocalizedString("settings.import.failed_count", comment: ""), outcome.failed))
            }
            let mediaSkipped = outcome.photosSkipped + result.skippedMedia
            if mediaSkipped > 0 {
                parts.append(NSString.localizedStringWithFormat(NSLocalizedString("settings.import.no_photos", comment: "") as NSString, mediaSkipped) as String)
            }
            if outcome.voiceSkipped + result.skippedVoice > 0 {
                parts.append(NSString.localizedStringWithFormat(NSLocalizedString("settings.import.no_voice", comment: "") as NSString, outcome.voiceSkipped + result.skippedVoice) as String)
            }
            if outcome.videoSkipped + result.skippedVideo > 0 {
                parts.append(NSString.localizedStringWithFormat(NSLocalizedString("settings.import.no_videos", comment: "") as NSString, outcome.videoSkipped + result.skippedVideo) as String)
            }
            BearyDevLastTransfer.record(parts.joined(separator: NSLocalizedString("common.list_separator", comment: "")))
            self.presenter?.showToast(message: parts.joined(separator: NSLocalizedString("common.list_separator", comment: "")))
        })
    }
}

extension BearyDiaryImportCoordinator: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { resetDiaryImportState(); return }
        handleDiaryImportPicked(url: url)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        // 取消即不导入：复位并释放本轮协调器，下次点按重新开。
        resetDiaryImportState()
    }
}

extension BearySettingsViewController {

    /// 导入行点按：直开文件选择器自动识别，不先选来源
    /// （2026-12-19 与新用户引导口径一致，来源一步去掉）。
    @objc func importDiaryButtonTapped() {
        BearyDiaryImportCoordinator.startFromSettings(self)
    }
}

/// 识别中页（预览 v2 第 1 步「自动识别」）：选完文件先到这里，
/// 已知格式直接认、认不出才 AI 分篇；清单只列会认的几项，
/// 右侧圆圈是待认状态、不冒充已认完。返回即取消本轮导入。
final class BearyDiaryImportRecognizingViewController: UIViewController {

    enum State {
        case recognizing
        case analyzing
    }

    var onCancel: (() -> Void)?
    /// 协调器主动收页进下一步时置位，viewDidDisappear 不误报取消；
    /// 左边缘滑出没置位，补报取消复位协调器。
    var suppressCancelReport = false
    private var columnWidthConstraint: NSLayoutConstraint?

    private var state: State
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private var didReportCancel = false

    init(state: State) {
        self.state = state
        super.init(nibName: nil, bundle: nil)
        self.title = ""
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func update(state: State) {
        self.state = state
        if isViewLoaded {
            fillText()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildLayout()
        fillText()
    }

    private func fillText() {
        switch state {
        case .recognizing:
            titleLabel.text = NSLocalizedString("settings.import.recognizing_title", comment: "")
            subtitleLabel.text = NSLocalizedString("settings.import.recognizing_subtitle", comment: "")
        case .analyzing:
            titleLabel.text = NSLocalizedString("settings.import.ai_analyzing", comment: "")
            subtitleLabel.text = NSLocalizedString("settings.import.recognizing_ai_subtitle", comment: "")
        }
        view.accessibilityLabel = titleLabel.text
    }

    private func buildLayout() {
        let topBar = BearyTopBar(
            title: NSLocalizedString("settings.import.title", comment: ""),
            backLeadingInset: 0, adaptiveHeight: true
        ) { [weak self] in self?.cancelTapped() }

        let sparkle = UIImageView(image: BearyIconImages.image(named: "icon_sparkles", pointSize: 40))
        sparkle.translatesAutoresizingMaskIntoConstraints = false
        sparkle.tintColor = BearyColors.ink
        sparkle.contentMode = .scaleAspectFit
        sparkle.isAccessibilityElement = false

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.largeTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = BearyDynamicType.secondaryFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0

        // 清单卡：日期／标题·正文／标签／地点／图片／录音·视频，
        // 与预览页确认口径同一组（图片／录音／视频真导入，
        // 多余段与附件只计数提示）。
        let items: [(icon: String, key: String)] = [
            ("icon_calendar", "settings.import.manual_role_date"),
            ("icon_file_text", "settings.import.recognizing_item_title_body"),
            ("icon_tag", "settings.import.manual_role_tags"),
            ("icon_location", "settings.import.manual_role_location"),
            ("icon_image", "settings.import.recognizing_item_photos"),
            ("icon_import_audio_video", "settings.import.recognizing_item_media"),
        ]
        let grouped = BearySettingsUI.makeGroupCard(
            title: nil,
            rows: items.map { makeChecklistRow(icon: $0.icon, titleKey: $0.key) },
            repinCoverButtons: false
        )

        let stack = UIStackView(arrangedSubviews: [sparkle, titleLabel, subtitleLabel, grouped.card])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = BearySpace.lg
        stack.setCustomSpacing(BearySpace.md, after: titleLabel)
        stack.setCustomSpacing(BearySpace.xxl, after: subtitleLabel)

        view.addSubview(topBar)
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.lg),
            topBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.lg),
            sparkle.widthAnchor.constraint(equalToConstant: 40),
            sparkle.heightAnchor.constraint(equalToConstant: 40),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topBar.bottomAnchor, constant: BearySpace.lg),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.lg),
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.lg),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.lg),
            grouped.card.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        columnWidthConstraint = stack.widthAnchor.constraint(equalToConstant: 0)
        columnWidthConstraint?.isActive = true
        // 识别中高栈（非空态）保持原位：屏中上移 96，让位于上下界，
        // 大字号／小屏时不压顶栏、不出屏；不套整页空态上三分之一。
        let centerY = stack.centerYAnchor.constraint(
            equalTo: view.centerYAnchor, constant: -96)
        centerY.priority = .defaultHigh
        centerY.isActive = true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 列宽与导入预览页同口径：iPad 宽屏锁 600，其余撑满。
        let target = BearySettingsUI.columnWidth(forViewWidth: view.bounds.width)
        if view.bounds.width > 0, columnWidthConstraint?.constant != target {
            columnWidthConstraint?.constant = target
        }
    }

    private func makeChecklistRow(icon: String, titleKey: String) -> UIView {
        let iconView = UIImageView(image: BearyIconImages.image(named: icon, pointSize: 24))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.diaryBodyFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.text = NSLocalizedString(titleKey, comment: "")
        label.numberOfLines = 0
        // This controller represents recognition/analysis, never per-item success.
        let pending = UIImageView(image: BearyIconImages.image(named: "icon_clock", pointSize: 24))
        pending.translatesAutoresizingMaskIntoConstraints = false
        pending.tintColor = BearyColors.gray
        pending.contentMode = .scaleAspectFit
        pending.isAccessibilityElement = false
        let row = UIStackView(arrangedSubviews: [iconView, label, pending])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.md
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            pending.widthAnchor.constraint(equalToConstant: 24),
            pending.heightAnchor.constraint(equalToConstant: 24),
        ])
        return row
    }

    private func cancelTapped() {
        // 协调器已在收页进下一步时点返回不算取消，防流程被复活/误杀。
        guard !didReportCancel, !suppressCancelReport else { return }
        didReportCancel = true
        onCancel?()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed, !didReportCancel, !suppressCancelReport {
            didReportCancel = true
            onCancel?()
        }
    }
}
