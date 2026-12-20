import UIKit

// audit batch3 H: notes title/body single path (alignment kept per sheet)
enum BearySheetNotes {
    static func install(titleLabel: UILabel, bodyLabel: UILabel, notes: BearyAnnouncement, in contentView: UIView, centered: Bool) {
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = notes.title
        titleLabel.font = BearyDynamicType.smallActionFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        if centered { titleLabel.textAlignment = .center }
        titleLabel.numberOfLines = 0
        contentView.addSubview(titleLabel)
        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.text = notes.content
        bodyLabel.font = BearyDynamicType.secondaryFont()
        bodyLabel.adjustsFontForContentSizeCategory = true
        bodyLabel.textColor = BearyColors.gray
        if centered { bodyLabel.textAlignment = .center }
        bodyLabel.numberOfLines = 0
        contentView.addSubview(bodyLabel)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: contentView.topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: BearySpace.lg),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -BearySpace.lg),
            bodyLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: BearySpace.sm),
            bodyLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: BearySpace.lg),
            bodyLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -BearySpace.lg),
            bodyLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }
}

// ===== 强制更新 / 柔性提醒 / 远程开关（2026-11-19）=====
// 后端 GET /beary/api/app-announcements 响应带 config 对象：
// { min_build, force_message, update_url, latest_build, disabled_features }。
// 全空（min_build/latest_build 均为 0、disabled_features 为空）时完全无行为。
// 拉取与公告同一次请求（BearyAnnouncementCenter.checkOnLaunch）；最近一次
// 拉到的 min_build/latest_build/disabled_features 存 UserDefaults，离线时
// 仍按上次拉到的值判断；从没拉到过（无存值）则放行。
// 设置页不设“检查更新”入口。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await。

struct BearyAppConfig: Decodable {
    let minBuild: Int?
    let forceMessage: String?
    let updateUrl: String?
    let latestBuild: Int?
    let disabledFeatures: [String]?

    // 不写显式 CodingKeys：BearyAPI 的 decoder 用 convertFromSnakeCase，
    // 会把服务端 min_build/force_message/update_url/latest_build/
    // disabled_features 转成这些 camelCase 名再匹配（同 BearyAnnouncement）。
}

enum BearyDisabledFeature: String {
    case blindbox
    case wishwall
    case publish
    case dm
    case invite
}

final class BearyForceUpdateCenter {
    static let shared = BearyForceUpdateCenter()

    /// 上架前默认回落公开 TestFlight（商店页未上架，点了是死胡同）；
    /// 上架当天切回商店页。服务端 config 有 update_url 时仍以服务端为准。
    static let defaultUpdateURL = "https://testflight.apple.com/join/CWkN8XuW"

    private let minBuildKey = "beary_appconfig_min_build"
    private let latestBuildKey = "beary_appconfig_latest_build"
    private let disabledFeaturesKey = "beary_appconfig_disabled_features"
    private let updateURLKey = "beary_appconfig_update_url"
    private let forceMessageKey = "beary_appconfig_force_message"
    private let softShownBuildKey = "beary_soft_update_shown_build"
    private let fetchedAtKey = "beary_appconfig_fetched_at"
    private let forceDismissedMinBuildKey = "beary_force_update_dismissed_min_build"

    private init() {}

    static func currentBuild() -> Int {
        let raw = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return Int(raw) ?? 0
    }

    /// 收到 config 即全量存下（字段缺失按 0/空计）；config 本身缺失时不动旧值。
    func store(config: BearyAppConfig) {
        let defaults = UserDefaults.standard
        defaults.set(config.minBuild ?? 0, forKey: minBuildKey)
        defaults.set(config.latestBuild ?? 0, forKey: latestBuildKey)
        defaults.set(config.disabledFeatures ?? [], forKey: disabledFeaturesKey)
        defaults.set(config.updateUrl ?? "", forKey: updateURLKey)
        defaults.set(config.forceMessage ?? "", forKey: forceMessageKey)
        defaults.set(Date().timeIntervalSince1970, forKey: fetchedAtKey)
    }

    /// 纯游客清旧 config：曾登录清库回游客后，旧更新提示／远程开关
    /// 不得在游客态继续生效（游客拉公告时 config 本就不存，见
    /// BearyAnnouncementCenter）。只清 config 本体键；softShown／
    /// forceDismissed 是本机提醒去重账，保留不清。重复调用无害。
    func clearStoredConfig() {
        let defaults = UserDefaults.standard
        for key in [minBuildKey, latestBuildKey, disabledFeaturesKey,
                    updateURLKey, forceMessageKey, fetchedAtKey] {
            defaults.removeObject(forKey: key)
        }
    }

    /// 远程配置只做提示（2026-12-17 纯本地定版）：缓存超 7 天即失效
    /// 放行，离线/服务器永久不可用不得锁本地读写。无拉取时间的旧
    /// 缓存同样按过期计。
    var isConfigFresh: Bool {
        let fetchedAt = UserDefaults.standard.double(forKey: fetchedAtKey)
        guard fetchedAt > 0 else { return false }
        let age = Date().timeIntervalSince1970 - fetchedAt
        return age >= 0 && age < 7 * 24 * 3600
    }

    /// 用户点「先继续使用本地日记」后，本 min_build 不再弹强更；
    /// 服务端抬高 min_build 后会再提示一次（仍可继续本地使用）。
    func noteForceDismissed() {
        UserDefaults.standard.set(storedMinBuild, forKey: forceDismissedMinBuildKey)
    }

    var storedMinBuild: Int { UserDefaults.standard.integer(forKey: minBuildKey) }
    var storedLatestBuild: Int { UserDefaults.standard.integer(forKey: latestBuildKey) }
    var storedDisabledFeatures: [String] {
        UserDefaults.standard.stringArray(forKey: disabledFeaturesKey) ?? []
    }
    var storedUpdateURL: String {
        let url = UserDefaults.standard.string(forKey: updateURLKey) ?? ""
        // B17：空串已有默认回落，非空但无效（无 scheme／无 host）
        // 同样回落——更新按钮点了没反应会把人困在提示里。
        return Self.validatedUpdateURL(url) == nil ? Self.defaultUpdateURL : url
    }

    /// 只认带 host 的 https：相对串、拼写错误、明文 http 一律
    /// 无效（远程配置不得把更新入口降到明文站点）。
    static func validatedUpdateURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              url.host != nil else { return nil }
        return url
    }

    /// 打开更新链接：链接无效或系统打不开时回落默认 Release 页，
    /// 不让强更提示的更新按钮变成死胡同（B17）。
    static func openUpdateURL(_ raw: String) {
        let fallback = URL(string: defaultUpdateURL)
        let target = validatedUpdateURL(raw) ?? fallback
        guard let target = target else { return }
        UIApplication.shared.open(target) { success in
            if !success, let fallback = fallback, target != fallback {
                UIApplication.shared.open(fallback)
            }
        }
    }
    var storedForceMessage: String {
        UserDefaults.standard.string(forKey: forceMessageKey) ?? ""
    }

    var isForceRequired: Bool {
        let min = storedMinBuild
        return isConfigFresh && min > 0 && Self.currentBuild() < min
            && UserDefaults.standard.integer(forKey: forceDismissedMinBuildKey) != min
    }

    var isSoftUpdateAvailable: Bool {
        let latest = storedLatestBuild
        return isConfigFresh && latest > 0 && Self.currentBuild() < latest
    }

    func isFeatureDisabled(_ feature: BearyDisabledFeature) -> Bool {
        // 写日记入口绝不被云配置锁（纯本地定版）；其余远程开关
        // 7 天失效放行。
        if feature == .publish { return false }
        return isConfigFresh && storedDisabledFeatures.contains(feature.rawValue)
    }

    /// 强制 > 柔性 > 无。返回 true 表示已弹出更新 UI，调用方不再弹公告。
    /// 须在主线程调用；冷启动锁还挂着、或已有 modal 在上时不弹、不记状态。
    @discardableResult
    func tryPresentUpdate(from presenter: UIViewController, announcements: [BearyAnnouncement]) -> Bool {
        guard !BearyAppLockManager.shared.isColdLocked,
              presenter.presentedViewController == nil else { return false }
        if isForceRequired {
            let notes = releaseNotes(for: storedLatestBuild, in: announcements)
            return BearyForceUpdateSheet.showForce(from: presenter, message: storedForceMessage, updateURL: storedUpdateURL, notes: notes)
        }
        if isSoftUpdateAvailable {
            let latest = storedLatestBuild
            // 每构建号只弹一次：present 真发起了才记（B18 同口径，
            // 守卫吞掉不烧掉本构建号的提醒机会）。
            guard UserDefaults.standard.integer(forKey: softShownBuildKey) != latest else { return false }
            let notes = releaseNotes(for: latest, in: announcements)
            guard BearyForceUpdateSheet.showSoft(from: presenter, updateURL: storedUpdateURL, notes: notes) else { return false }
            UserDefaults.standard.set(latest, forKey: softShownBuildKey)
            return true
        }
        return false
    }

    /// target_build == latest_build 的那条 after-update 公告（标题＋内容）；
    /// 没有对应公告时返回 nil，调用方不显示说明区、不另写文案源。
    private func releaseNotes(for latestBuild: Int, in list: [BearyAnnouncement]) -> BearyAnnouncement? {
        guard latestBuild > 0 else { return nil }
        return list.first { $0.isAfterUpdate && $0.targetBuild == latestBuild }
    }
}

enum BearyForceUpdateSheet {

    // MARK: - 强制更新：可关闭的底 sheet

    /// 强更提示底 sheet（2026-12-17 纯本地定版）：可关闭，带
    /// [先继续使用本地日记] 出口，远程配置不得锁死本地读写。
    @discardableResult
    static func showForce(from presenter: UIViewController, message: String, updateURL: String, notes: BearyAnnouncement?) -> Bool {
        let vc = BearyForceUpdateViewController(message: message, updateURL: updateURL, notes: notes)
        return BearySystemSheet.present(vc, from: presenter)
    }

    // MARK: - 柔性提醒：可关底 sheet

    /// “有新版本”底 sheet：走系统底部 sheet（UISheetPresentationController，见
    /// BearySystemSheet）。
    /// [立即更新]（打开 update_url）／[稍后再说]（关闭）。
    @discardableResult
    static func showSoft(from presenter: UIViewController, updateURL: String, notes: BearyAnnouncement?) -> Bool {
        let sheet = BearySoftUpdateSheetViewController(updateURL: updateURL, notes: notes)
        return BearySystemSheet.present(sheet, from: presenter)
    }
}

// MARK: - 强制更新底 sheet（可关闭，带继续本地使用出口）

final class BearyForceUpdateViewController: UIViewController, BearySystemSheetSizing {

    private let message: String
    private let updateURL: String
    private let notes: BearyAnnouncement?

    private let titleLabel = UILabel()
    private let bodyLabel = UILabel()
    // p3-27：更新说明走滚动区（照公告 sheet），长文＋大字号时
    // 说明在区内滚、按钮贴底不动，不再被 88% 封顶挤压裁切。
    private let notesScrollView = UIScrollView()
    private let notesContentView = UIView()
    private let notesTitleLabel = UILabel()
    private let notesBodyLabel = UILabel()
    private let buttonStack = UIStackView()
    private let updateButton = BearyButton(style: .primaryPill(.ink))
    private let continueButton = UIButton(type: .system)

    init(message: String, updateURL: String, notes: BearyAnnouncement?) {
        self.message = message
        self.updateURL = updateURL
        self.notes = notes
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = NSLocalizedString("force_update.required_title", comment: "")
        // 强更阻断属后果确认，保留 15 semibold 墨色小标题。
        BearySheetChrome.configureConsequenceTitle(titleLabel)
        titleLabel.numberOfLines = 0
        view.addSubview(titleLabel)

        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.text = message.isEmpty ? NSLocalizedString("force_update.too_old_body", comment: "") : message
        bodyLabel.font = BearyDynamicType.secondaryFont()
        bodyLabel.adjustsFontForContentSizeCategory = true
        bodyLabel.textColor = BearyColors.gray
        bodyLabel.textAlignment = .center
        bodyLabel.numberOfLines = 0
        view.addSubview(bodyLabel)

        if let notes = notes {
            notesScrollView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(notesScrollView)
            notesContentView.translatesAutoresizingMaskIntoConstraints = false
            notesScrollView.addSubview(notesContentView)

            BearySheetNotes.install(titleLabel: notesTitleLabel, bodyLabel: notesBodyLabel, notes: notes, in: notesContentView, centered: false)
        }

        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .vertical
        buttonStack.spacing = BearySpace.sm
        updateButton.translatesAutoresizingMaskIntoConstraints = false
        updateButton.setTitle(NSLocalizedString("force_update.go_update", comment: ""), for: .normal)
        updateButton.addTarget(self, action: #selector(updateTapped), for: .touchUpInside)
        updateButton.bearyAddPressFeedback()
        let topSpacer = UIView()
        topSpacer.setContentHuggingPriority(UILayoutPriority(rawValue: 1), for: .vertical)
        topSpacer.setContentCompressionResistancePriority(UILayoutPriority(rawValue: 1), for: .vertical)
        BearySheetSizing.pinSpacerHeightToZeroForFitting(topSpacer)
        buttonStack.addArrangedSubview(topSpacer)
        updateButton.setContentHuggingPriority(.required, for: .vertical)
        buttonStack.addArrangedSubview(updateButton)
        continueButton.translatesAutoresizingMaskIntoConstraints = false
        continueButton.setTitle(NSLocalizedString("force_update.continue_local", comment: ""), for: .normal)
        continueButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        continueButton.titleLabel?.adjustsFontForContentSizeCategory = true
        continueButton.setTitleColor(BearyColors.gray, for: .normal)
        continueButton.addTarget(self, action: #selector(continueTapped), for: .touchUpInside)
        continueButton.bearyAddPressFeedback()
        continueButton.setContentHuggingPriority(.required, for: .vertical)
        buttonStack.addArrangedSubview(continueButton)
        continueButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        view.addSubview(buttonStack)

        NSLayoutConstraint.activate([
            // 标题顶距 16（强更可下滑关闭，抓手由系统 sheet 显示）。
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            bodyLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            bodyLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            bodyLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            buttonStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            buttonStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            // 按钮贴底固定（==）：滚动结构下底锚须钉死，封顶压缩时
            // 先断滚动区底边（999），按钮不浮起、不被挤出（公告同款）。
            buttonStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])
        if notes != nil {
            // SheetScrollPin 把滚动区顶钉到容器顶，这里标题／正文固定
            // 在滚动区上方，故手写同款 pin（顶改挂正文下方）。
            let scrollBottom = notesScrollView.bottomAnchor.constraint(equalTo: buttonStack.topAnchor, constant: -24)
            scrollBottom.priority = UILayoutPriority(rawValue: 999)
            NSLayoutConstraint.activate([
                notesScrollView.topAnchor.constraint(equalTo: bodyLabel.bottomAnchor, constant: 24),
                notesScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                notesScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                scrollBottom,
                notesContentView.topAnchor.constraint(equalTo: notesScrollView.contentLayoutGuide.topAnchor),
                notesContentView.bottomAnchor.constraint(equalTo: notesScrollView.contentLayoutGuide.bottomAnchor),
                notesContentView.leadingAnchor.constraint(equalTo: notesScrollView.contentLayoutGuide.leadingAnchor),
                notesContentView.trailingAnchor.constraint(equalTo: notesScrollView.contentLayoutGuide.trailingAnchor),
                notesContentView.widthAnchor.constraint(equalTo: notesScrollView.frameLayoutGuide.widthAnchor),
            ])
        } else {
            buttonStack.topAnchor.constraint(equalTo: bodyLabel.bottomAnchor, constant: 24).isActive = true
        }
        // 宽屏（≥821）不另收窄：sheet 宽由 BearySystemSheet.present 按 600 居中定。
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 微明度分组只换色（2026-12-14 首期）：present 后写 surface3，
        // 故灰底在 willAppear 覆盖。
        view.backgroundColor = BearyColors.groupedSheetBackground
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高。
    /// 滚动区无固有高：标题／说明／滚动内容／按钮分别 fitting 相加
    /// （公告 sheet 同款），封顶 0.88 仍由容器做，超高时说明滚动。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = view.bounds.width > 0 ? view.bounds.width : bearyFallbackWidth(for: view)
        let labelTarget = CGSize(width: max(width - 32, 1), height: UIView.layoutFittingCompressedSize.height)
        let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        func fittingHeight(_ view: UIView, _ size: CGSize) -> CGFloat {
            ceil(view.systemLayoutSizeFitting(size, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
        }
        var height: CGFloat = 16 + fittingHeight(titleLabel, labelTarget)
            + 12 + fittingHeight(bodyLabel, labelTarget) + 24
        if notes != nil {
            height += fittingHeight(notesContentView, target) + 24
        }
        height += fittingHeight(buttonStack, labelTarget) + 16
            + BearySystemSheet.bottomSafeAreaInset(safeBottom: view.safeAreaInsets.bottom, extraBottomInset: extraBottomInset)
        BearySystemSheet.applyPreferredContentSize(CGSize(width: width, height: height), for: self)
    }

    @objc private func updateTapped() {
        BearyForceUpdateCenter.openUpdateURL(updateURL)
    }

    @objc private func continueTapped() {
        BearyForceUpdateCenter.shared.noteForceDismissed()
        dismiss(animated: BearyMotion.animated(true))
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 下滑关闭同样记已提示，本 min_build 不再反复弹。
        if isBeingDismissed {
            BearyForceUpdateCenter.shared.noteForceDismissed()
        }
    }
}

// MARK: - 柔性提醒底 sheet

final class BearySoftUpdateSheetViewController: UIViewController, BearySystemSheetSizing {

    private let updateURL: String
    private let notes: BearyAnnouncement?

    private let titleLabel = UILabel()
    // p3-27：同强制版，更新说明走滚动区、按钮组贴底。
    private let notesScrollView = UIScrollView()
    private let notesContentView = UIView()
    private let notesTitleLabel = UILabel()
    private let notesBodyLabel = UILabel()
    private let buttonStack = UIStackView()

    init(updateURL: String, notes: BearyAnnouncement?) {
        self.updateURL = updateURL
        self.notes = notes
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = NSLocalizedString("force_update.new_version_title", comment: "")
        BearySheetChrome.configureTitle(titleLabel)
        titleLabel.numberOfLines = 0
        view.addSubview(titleLabel)

        if let notes = notes {
            notesScrollView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(notesScrollView)
            notesContentView.translatesAutoresizingMaskIntoConstraints = false
            notesScrollView.addSubview(notesContentView)

            BearySheetNotes.install(titleLabel: notesTitleLabel, bodyLabel: notesBodyLabel, notes: notes, in: notesContentView, centered: false)
        }

        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .vertical
        buttonStack.spacing = BearySpace.sm
        // 两行操作进一张分组卡（2026-11-30 Li 定）：立即更新在上、稍后在下，
        // 行间 1px 分隔线；字色都走 ink（稍后是取消等价项、垫底即可）。
        let card = BearySheetCardView()
        card.backgroundColor = BearyColors.sheetCard
        let updateRow = BearySheetCardView.makeActionRow(title: NSLocalizedString("force_update.update_now", comment: ""), textColor: BearyColors.ink, isSelected: false, isEnabled: true)
        updateRow.addTarget(self, action: #selector(updateTapped), for: .touchUpInside)
        updateRow.bearyAddPressFeedback()
        card.addRow(updateRow)
        let laterRow = BearySheetCardView.makeActionRow(title: NSLocalizedString("force_update.later", comment: ""), textColor: BearyColors.ink, isSelected: false, isEnabled: true)
        laterRow.addTarget(self, action: #selector(laterTapped), for: .touchUpInside)
        laterRow.bearyAddPressFeedback()
        card.addRow(laterRow)
        let topSpacer = UIView()
        topSpacer.setContentHuggingPriority(UILayoutPriority(rawValue: 1), for: .vertical)
        topSpacer.setContentCompressionResistancePriority(UILayoutPriority(rawValue: 1), for: .vertical)
        BearySheetSizing.pinSpacerHeightToZeroForFitting(topSpacer)
        buttonStack.addArrangedSubview(topSpacer)
        card.setContentHuggingPriority(.required, for: .vertical)
        buttonStack.addArrangedSubview(card)
        view.addSubview(buttonStack)

        NSLayoutConstraint.activate([
            // 顶部留白与旧抓手区等高（抓手顶 10＋高 4＋标题间距 16）：系统抓手
            // 占顶区，标题位置不动。
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySheetChrome.titleTopInset),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            buttonStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            buttonStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            // 按钮组贴底固定（==），理由同强制版滚动结构。
            buttonStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])
        if notes != nil {
            // 同强制版：标题固定在滚动区上方，手写 pin 不用 SheetScrollPin。
            let scrollBottom = notesScrollView.bottomAnchor.constraint(equalTo: buttonStack.topAnchor, constant: -16)
            scrollBottom.priority = UILayoutPriority(rawValue: 999)
            NSLayoutConstraint.activate([
                notesScrollView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 16),
                notesScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                notesScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                scrollBottom,
                notesContentView.topAnchor.constraint(equalTo: notesScrollView.contentLayoutGuide.topAnchor),
                notesContentView.bottomAnchor.constraint(equalTo: notesScrollView.contentLayoutGuide.bottomAnchor),
                notesContentView.leadingAnchor.constraint(equalTo: notesScrollView.contentLayoutGuide.leadingAnchor),
                notesContentView.trailingAnchor.constraint(equalTo: notesScrollView.contentLayoutGuide.trailingAnchor),
                notesContentView.widthAnchor.constraint(equalTo: notesScrollView.frameLayoutGuide.widthAnchor),
            ])
        } else {
            buttonStack.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8).isActive = true
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 微明度分组只换色（2026-12-14 首期）：present 后写 surface3，
        // 故灰底在 willAppear 覆盖。
        view.backgroundColor = BearyColors.groupedSheetBackground
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高。
    /// 滚动区无固有高：各段分别 fitting 相加（公告 sheet 同款）。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = view.bounds.width > 0 ? view.bounds.width : bearyFallbackWidth(for: view)
        let labelTarget = CGSize(width: max(width - 32, 1), height: UIView.layoutFittingCompressedSize.height)
        let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        func fittingHeight(_ view: UIView, _ size: CGSize) -> CGFloat {
            ceil(view.systemLayoutSizeFitting(size, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
        }
        var height: CGFloat = BearySheetChrome.titleTopInset
            + fittingHeight(titleLabel, labelTarget)
        if notes != nil {
            height += 16 + fittingHeight(notesContentView, target) + 16
        } else {
            height += 8
        }
        height += fittingHeight(buttonStack, labelTarget)
            + 16
            + BearySystemSheet.bottomSafeAreaInset(safeBottom: view.safeAreaInsets.bottom, extraBottomInset: extraBottomInset)
        BearySystemSheet.applyPreferredContentSize(CGSize(width: width, height: height), for: self)
    }

    @objc private func updateTapped() {
        BearyForceUpdateCenter.openUpdateURL(updateURL)
        dismiss(animated: BearyMotion.animated(true))
    }

    @objc private func laterTapped() {
        dismiss(animated: BearyMotion.animated(true))
    }
}
