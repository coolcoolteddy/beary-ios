import UIKit

// O-2 拆分：行/卡片搭建＋buildLayout＋各分区搭建＋同步状态行（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    // MARK: - 布局

    /// F3：行图标容器（网页 row-icon 口径：36 圆角 12、底色取页面 bg、内 18 灰 svg）。
    /// 图标一律走 BearyIconImages（官方 sprite 渲染的黑色描边 PNG + alwaysTemplate），
    /// 不用 SF Symbol；iconName 为 nil 的行（网页本身无图标的 Plus/ID 卡行）不补图标。
    func makeRowIcon(_ iconName: String) -> UIView {
        BearySettingsUI.makeRowIcon(iconName)
    }

    // 第十轮审计文案 a：可点行删「查看」二字——行标题＋行尾箭头已表达可进入。
    // detailLabel 传 nil 时不占位；showChevron 时行尾补官方右箭头（与 Plus
    // 入口行同款：spacer 吸剩余宽度、箭头顶到行尾）。
    func makeRow(title: String, detailLabel: UILabel? = nil, iconName: String? = nil, showChevron: Bool = false, onIconImageView: ((UIImageView) -> Void)? = nil) -> UIStackView {
        BearySettingsUI.makeNavContent(title: title, detailLabel: detailLabel, iconName: iconName, showChevron: showChevron, onIconImageView: onIconImageView)
    }

    func makeCardView() -> UIView {
        BearySettingsUI.makeCardView()
    }

    func makeCard(_ inner: UIStackView) -> UIView {
        let card = makeCardView()
        inner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
        ])
        return card
    }

    func makeDisclosureCard(title: String, rows: [UIView]) -> SettingsDisclosure {
        let card = BearySettingsUI.makeGroupedCardView()
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 0
        stack.alignment = .fill
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        // 标题行：组标题 + 吸宽 spacer + 下箭头，可点区域盖满整行留白。
        let titleLabelValue = BearySettingsUI.makeSectionTitle(title)
        titleLabelValue.translatesAutoresizingMaskIntoConstraints = false
        let chevron = UIImageView(image: BearyIconImages.image(named: "icon_chevron_down", pointSize: 16))
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.tintColor = BearyColors.gray
        chevron.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            chevron.widthAnchor.constraint(equalToConstant: 16),
            chevron.heightAnchor.constraint(equalToConstant: 16),
        ])
        let headerContent = UIStackView(arrangedSubviews: [titleLabelValue, makeRowSpacer(), chevron])
        headerContent.translatesAutoresizingMaskIntoConstraints = false
        headerContent.axis = .horizontal
        headerContent.spacing = BearySpace.md
        headerContent.alignment = .center
        let headerWrap = UIView()
        headerWrap.translatesAutoresizingMaskIntoConstraints = false
        headerWrap.addSubview(headerContent)
        let headerButton = UIButton(type: .custom)
        headerButton.translatesAutoresizingMaskIntoConstraints = false
        headerButton.accessibilityLabel = title
        headerButton.accessibilityValue = NSLocalizedString("settings.faq.collapsed", comment: "")
        headerWrap.addSubview(headerButton)
        headerWrap.bearyAddRowPressFeedback()
        NSLayoutConstraint.activate([
            headerContent.topAnchor.constraint(equalTo: headerWrap.topAnchor, constant: BearySpace.cardInset),
            headerContent.leadingAnchor.constraint(equalTo: headerWrap.leadingAnchor, constant: 16),
            headerContent.trailingAnchor.constraint(equalTo: headerWrap.trailingAnchor, constant: -16),
            headerContent.bottomAnchor.constraint(equalTo: headerWrap.bottomAnchor, constant: -BearySpace.cardInset),
            headerButton.topAnchor.constraint(equalTo: headerWrap.topAnchor),
            headerButton.leadingAnchor.constraint(equalTo: headerWrap.leadingAnchor),
            headerButton.trailingAnchor.constraint(equalTo: headerWrap.trailingAnchor),
            headerButton.bottomAnchor.constraint(equalTo: headerWrap.bottomAnchor),
        ])
        stack.addArrangedSubview(headerWrap)
        // 体：首位是标题行与体之间的分隔线，随体一并显隐，收起时不留 stray 线。
        let bodyStack = UIStackView()
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        bodyStack.axis = .vertical
        bodyStack.spacing = 0
        bodyStack.alignment = .fill
        bodyStack.isHidden = true
        bodyStack.addArrangedSubview(BearyDividerView.make())
        let grouped = BearySettingsUI.appendGroupRows(to: bodyStack, rows: rows, repinCoverButtons: true)
        let wrappers = grouped.wrappers
        let separators = grouped.separators
        stack.addArrangedSubview(bodyStack)
        return SettingsDisclosure(card: card, headerButton: headerButton, bodyStack: bodyStack, bodyWrappers: wrappers, bodySeparators: separators, chevron: chevron)
    }

    /// 视觉批：折叠翻转——体显隐 + 箭头旋转 π（通知卡 setChevronExpanded
    /// 同款）同在局部状态 0.18s 内完成；减动效时直落终态（BearyMotion 门控）。
    func setDisclosureExpanded(_ disclosure: SettingsDisclosure, _ expanded: Bool, animated: Bool) {
        disclosure.isExpanded = expanded
        disclosure.headerButton.accessibilityValue = expanded ? NSLocalizedString("settings.faq.expanded", comment: "") : NSLocalizedString("settings.faq.collapsed", comment: "")
        // 专家包 D 组 18-M18-02 同类横扫：value 更新读屏不自动重读，补播报。
        UIAccessibility.post(notification: .announcement, argument: [disclosure.headerButton.accessibilityLabel, disclosure.headerButton.accessibilityValue].compactMap { $0 }.joined(separator: ": "))
        let apply = {
            disclosure.bodyStack.isHidden = !expanded
            disclosure.chevron.transform = expanded ? CGAffineTransform(rotationAngle: CGFloat.pi) : CGAffineTransform.identity
        }
        guard animated, BearyMotion.animated(true) else {
            apply()
            view.layoutIfNeeded()
            return
        }
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
            apply()
            self.view.layoutIfNeeded()
        })
    }

    @objc func helpMoreDisclosureTapped() {
        guard let disclosure = helpMoreDisclosure else { return }
        setDisclosureExpanded(disclosure, !disclosure.isExpanded, animated: true)
    }


    func buildLayout() {
        let topBar = BearyTopBar(title: NSLocalizedString("drawer.settings", comment: ""), backLeadingInset: 0, adaptiveHeight: true) { [weak self] in self?.closeButtonTapped() }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollView.delaysContentTouches = false
        scrollView.showsVerticalScrollIndicator = false
        // 搜索下拉露出：代理只做松手吸附；内容不满一屏（iPad）时
        // 也能下拉，故 alwaysBounceVertical。
        scrollView.delegate = self
        scrollView.alwaysBounceVertical = true
        // 设置页底补画面（2026-11-29）：滚动容器贴边到底，不留安全区黑带——
        // contentInsetAdjustmentBehavior = .never，否则系统会自动在底部补 34pt
        // 安全区 inset，内容滚到底仍停在安全区顶、黑带还在。顶部不受影响：
        // 容器顶接在顶栏底下，本就不在顶部安全区里。
        scrollView.contentInsetAdjustmentBehavior = .never
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.xxl
        contentStack.alignment = .fill
        view.addSubview(topBar)
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        // 审计第 1 项：主页顶栏与内容列同宽居中，宽度由 updateColumnWidth
        // 经 columnWidth(forViewWidth:) 统一算出（≥821pt 时 600、其余屏宽 −32），
        // 不再用 view − 40（priority 750）+ ≤600（必需）两约束协商——后者在
        // 641…820pt 区间会把顶栏卡在 600pt、与正文列错开。左右 ≥16 不等式保留作兜底
        // （与 w−32 居中时边距 16 一致，不再冲突）。
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // 设置页底补画面（2026-11-29）：容器底接 superview 底（edge-to-edge），
            // 内容可以滑到小横条下面；任何滚动位置卡片都铺到屏底边。
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            // 2026-12-14 键盘批：内容钉 contentLayoutGuide（原钉 scrollView
            // 本体锚点），等价收口、数值不变；左右兜底走 frameLayoutGuide。
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
            // 底内边距 20→12：滚到底时脚注 wrap 底边落在 874−12＝862pt，链接行
            // 再减自身 8pt 底边距、底边在 854pt，小横条（861–866pt）上方 7pt。
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -12),
        ])
        contentColumnWidth = contentStack.widthAnchor.constraint(equalToConstant: 0)
        contentColumnWidth?.isActive = true
        topBarColumnWidth = topBar.widthAnchor.constraint(equalToConstant: 0)
        topBarColumnWidth?.isActive = true
        updateColumnWidth()

        loadingView.translatesAutoresizingMaskIntoConstraints = false
        // 栈内固有尺寸与旧 medium 圈一致（20pt 图）。
        loadingView.image = BearyIconImages.image(named: "icon_refresh", pointSize: 20)
        // P1-7：失败辅助文案走统一状态视图（回收站失败态同款组件；无图标行，
        // 标题＋紧凑描边重试钮，动作复用 retryButtonTapped = loadAll）。
        failureStateView.translatesAutoresizingMaskIntoConstraints = false
        failureStateView.configure(kind: .error, title: NSLocalizedString("common.load_failed", comment: ""), subtitle: nil, iconName: nil, actionTitle: NSLocalizedString("common.retry", comment: ""), onAction: { [weak self] in self?.retryButtonTapped() })
        failureStateView.isHidden = true



        // 2026-12-15 五组版（Li 批准预览）：Plus → 个性化 → 通用 →
        // 数据与同步 → 账号与隐私 → 帮助与反馈 → 退出登录 → 页脚。

        generalNotifyWrap.translatesAutoresizingMaskIntoConstraints = false
        generalNotifyWrap.axis = .vertical
        generalNotifyWrap.spacing = BearySpace.xxl
        generalNotifyWrap.alignment = .fill
        buildGeneralSection()

        personalizeWrap.translatesAutoresizingMaskIntoConstraints = false
        personalizeWrap.axis = .vertical
        personalizeWrap.spacing = BearySpace.xxl
        personalizeWrap.alignment = .fill
        buildPersonalizeSection()

        storageDataWrap.translatesAutoresizingMaskIntoConstraints = false
        storageDataWrap.axis = .vertical
        storageDataWrap.spacing = BearySpace.xxl
        storageDataWrap.alignment = .fill
        buildStorageDataSection()

        plusWrap.translatesAutoresizingMaskIntoConstraints = false
        plusWrap.axis = .vertical
        plusWrap.spacing = BearySpace.xxl
        plusWrap.alignment = .fill
        buildPlusSection()

        accountSecurityWrap.translatesAutoresizingMaskIntoConstraints = false
        accountSecurityWrap.axis = .vertical
        accountSecurityWrap.spacing = BearySpace.xxl
        accountSecurityWrap.alignment = .fill
        buildPrivacySecuritySection()

        dataFeedbackWrap.translatesAutoresizingMaskIntoConstraints = false
        dataFeedbackWrap.axis = .vertical
        dataFeedbackWrap.spacing = BearySpace.xxl
        dataFeedbackWrap.alignment = .fill
        buildDataFeedbackSection()

        buildAccountActionSection()
        buildVersionFooter()

        contentStack.addArrangedSubview(loadingView)
        contentStack.addArrangedSubview(makeSettingsSearchBar())
        settingsSearchRecentStack.translatesAutoresizingMaskIntoConstraints = false
        settingsSearchRecentStack.axis = .vertical
        settingsSearchRecentStack.spacing = BearySpace.sm
        settingsSearchRecentStack.alignment = .fill
        settingsSearchRecentStack.isHidden = true
        contentStack.addArrangedSubview(settingsSearchRecentStack)
        settingsSearchResultsStack.translatesAutoresizingMaskIntoConstraints = false
        settingsSearchResultsStack.axis = .vertical
        settingsSearchResultsStack.spacing = BearySpace.xxl
        settingsSearchResultsStack.alignment = .fill
        settingsSearchResultsStack.isHidden = true
        contentStack.addArrangedSubview(settingsSearchResultsStack)
        // 失败态覆盖层坐上三分之一：设置分组仍在下方可见，进内容栈
        // 会把整页分组顶下去，故只改位置不挪层。
        view.addSubview(failureStateView)
        NSLayoutConstraint.activate([
            failureStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: failureStateView, in: view),
            failureStateView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.lg),
            failureStateView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.lg),
        ])
        // Plus 入口在设置页最顶部（2026-12-11 Li 定）：一行「Plus」带皇冠。
        // 五组顺序（规范 §3，2026-12-15 Li 批准重组）：Plus 入口最顶部
        // （2026-12-11 Li 定）之下，数据与同步在最上、个性化前置、
        // 账号与隐私合并、帮助（反馈在先）、语言／通用在最下。
        contentStack.addArrangedSubview(plusWrap)
        contentStack.addArrangedSubview(storageDataWrap)
        contentStack.addArrangedSubview(personalizeWrap)
        contentStack.addArrangedSubview(accountSecurityWrap)
        contentStack.addArrangedSubview(dataFeedbackWrap)
        contentStack.addArrangedSubview(generalNotifyWrap)
        contentStack.addArrangedSubview(accountActionWrap)
        contentStack.addArrangedSubview(versionFooterWrap)
        // 2026-10-29 第 10 项：版本只留页底脚注一处（通用组版本行已删，
        // 见 buildGeneralSection；同值同格式，避免同一页出现两个版本号）。

        // toast 已委托 B 批统一 BearyToast（见 showToast），此处不再建常驻容器。
    }

    /// 2026-11-19 七组版：Plus 会员卡只留入口行一行；点入口进 Plus 页，
    /// 页内是来源明细（见 BearyPlusPageViewController）。当前状态行、
    /// 专属会员行、Plus 更多折叠全删。
    func buildPlusSection() {
        // P1-7：Plus 组行尾辅助文案走动态字体。
        plusEntryLabel.font = BearyDynamicType.buttonRegularFont()
        plusEntryLabel.adjustsFontForContentSizeCategory = true
        plusEntryLabel.textColor = BearyColors.gray
        plusEntryLabel.numberOfLines = 0
        plusEntryLabel.textAlignment = .right
        // Plus 页入口行：标题“Plus”＋行尾状态（未开通／到期日／
        // 永久有效），点按进 Plus 展示页；到期日只留 Plus 组（全修 3-2）。
        let plusEntryTitle = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        plusEntryTitle.text = "Plus"
        plusEntryTitle.numberOfLines = 0
        plusEntryTitle.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let plusCrown = UIImageView(image: UIImage(named: "crown"))
        plusCrown.translatesAutoresizingMaskIntoConstraints = false
        plusCrown.contentMode = .scaleAspectFit
        plusCrown.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            plusCrown.widthAnchor.constraint(equalToConstant: 20),
            plusCrown.heightAnchor.constraint(equalToConstant: 20),
        ])
        let plusEntryContent = UIStackView(arrangedSubviews: [plusCrown, plusEntryTitle, makeRowSpacer(), plusEntryLabel, makeRowChevron()])
        plusEntryContent.translatesAutoresizingMaskIntoConstraints = false
        plusEntryContent.axis = .horizontal
        plusEntryContent.spacing = BearySpace.md
        plusEntryContent.alignment = .center
        let plusEntryButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("plus.title", comment: ""), accessibilityValue: plusEntryLabel.text, target: self, action: #selector(openPlusPage))
        plusEntryRowButton = plusEntryButton
        let plusEntryRow = makeSettingsTappableRow(content: plusEntryContent, button: plusEntryButton)
        // F4：标题入卡内（网页 Plus 会员 group-title 口径）；Plus 组网页行本身无图标，不补。
        let plusGroup = BearySettingsUI.makeGroupCard(title: nil, rows: [plusEntryRow])
        plusWrap.addArrangedSubview(plusGroup.card)
    }

    /// 数据与同步卡：同步（点进同步子页）／存储空间（行尾用量）／
    /// 导入与导出（选择框直达，行尾显进度）；修复数据收进存储子页。
    /// 删除数据（本机／云端／都删）2026-12-23 并入同步页单入口，
    /// 本卡不再单列清除本机行。图片画质／自动播放实况在个性化卡
    /// （2026-12-23 设置整合，媒体组并入个性化）。
    func buildStorageDataSection() {
        let syncContent = makeRow(title: NSLocalizedString("settings.sync.title", comment: ""), iconName: "icon_refresh", showChevron: true)
        let syncButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.sync.title", comment: ""), target: self, action: #selector(openSyncSettingsPage))
        let storageDetail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        let storageContent = makeRow(title: NSLocalizedString("settings.storage_space.title", comment: ""), detailLabel: storageDetail, iconName: "icon_storage_capacity", showChevron: true)
        let storageButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.storage_space.title", comment: ""), accessibilityValue: storageDetail.text, target: self, action: #selector(openStorageSettingsPage))
        // 用量后台测量（与存储子页同口径，只读 appTotal），不堵首帧。
        DispatchQueue.global(qos: .userInitiated).async { [weak storageDetail, weak storageButton] in
            let measured = BearyStorageMeter.measure()
            DispatchQueue.main.async { [weak storageDetail, weak storageButton] in
                // 同一行的可见值与读屏值使用同一份格式化结果；旧行离开后不更新新行。
                guard let storageDetail = storageDetail, let storageButton = storageButton else { return }
                let value = BearyStorageMeter.formatted(bytes: measured.appTotal)
                storageDetail.text = value
                storageButton.accessibilityValue = value
            }
        }
        // 导入与导出行尾进度标签挂进行内：导出／导入进度写这里才看得见。
        importExportDetailLabel.font = BearyDynamicType.buttonRegularFont()
        importExportDetailLabel.adjustsFontForContentSizeCategory = true
        importExportDetailLabel.textColor = BearyColors.gray
        importExportDetailLabel.numberOfLines = 0
        importExportDetailLabel.textAlignment = .right
        let importExportContent = makeRow(title: NSLocalizedString("settings.import_export.title", comment: ""), detailLabel: importExportDetailLabel, iconName: "icon_import_export", showChevron: true)
        let importExportButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.import_export.title", comment: ""), target: self, action: #selector(openImportExportPage))
        importExportRowButton = importExportButton
        let group = BearySettingsUI.makeGroupCard(title: NSLocalizedString("settings.data_sync_group", comment: ""), rows: [
            makeSettingsTappableRow(content: syncContent, button: syncButton),
            makeSettingsTappableRow(content: storageContent, button: storageButton),
            makeSettingsTappableRow(content: importExportContent, button: importExportButton),
        ])
        storageDataWrap.addArrangedSubview(group.card)
    }

    func uploadQualityDetailText() -> String {
        BearyUploadQuality.current == .original
            ? NSLocalizedString("settings.upload_quality.original", comment: "") + " · " + NSLocalizedString("settings.upload_quality.original_subtitle", comment: "")
            : NSLocalizedString("settings.upload_quality.compressed", comment: "") + " · " + NSLocalizedString("settings.upload_quality.compressed_subtitle", comment: "")
    }

    @objc func autoplaySwitchChanged(_ sender: UISwitch) {
        BearyLivePhotoAutoplay.setEnabled(sender.isOn)
    }

    @objc func uploadQualityRowTapped() {
        let current = BearyUploadQuality.current
        let actions: [BearyConfirmSheet.Action] = [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.upload_quality.original", comment: ""), subtitle: NSLocalizedString("settings.upload_quality.original_subtitle", comment: ""), style: .default, handler: { [weak self] in
                BearyUploadQuality.setCurrent(.original)
                self?.uploadQualityDetailLabel?.text = self?.uploadQualityDetailText()
            }, isSelected: current == .original),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.upload_quality.compressed", comment: ""), subtitle: NSLocalizedString("settings.upload_quality.compressed_subtitle", comment: ""), style: .default, handler: { [weak self] in
                BearyUploadQuality.setCurrent(.compressed)
                self?.uploadQualityDetailLabel?.text = self?.uploadQualityDetailText()
            }, isSelected: current == .compressed),
        ]
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.upload_quality.title", comment: ""), message: NSLocalizedString("settings.upload_quality.choose_message", comment: ""), actions: actions)
    }

    /// 入口选择只负责路由，不读/导出数据。二级选择与返回沿用第一次
    /// 打开菜单的会话身份，避免切号或离开设置后，旧弹窗触发新的操作。
    private struct TransferMenuScope: Equatable {
        let accountId: Int?
        let authEpoch: Int
        let sessionGeneration: Int

        static var current: TransferMenuScope {
            let session = SessionManager.shared
            return TransferMenuScope(accountId: session.currentUser?.id,
                                     authEpoch: session.currentAuthEpoch,
                                     sessionGeneration: session.currentSessionGeneration)
        }
    }

    private func canPresentTransferMenu(_ scope: TransferMenuScope) -> Bool {
        guard scope == .current,
              UIApplication.shared.applicationState == .active,
              let menuView = viewIfLoaded, menuView.window != nil, !menuView.isHidden,
              !isExporting, !isMarkdownExporting, !isBackingUp, !isDiaryImporting else { return false }
        // 只认原设置页仍为当前可呈现的宿主；既有确认 sheet 会在真正
        // 关完后才执行按钮 handler。不要让 topPresenter 把旧选择叠到别处。
        var host: UIViewController? = self
        while let current = host {
            guard !current.isBeingDismissed, !current.isMovingFromParent,
                  current.presentedViewController == nil else { return false }
            host = current.parent
        }
        return true
    }

    private func transferMenuAction(_ scope: TransferMenuScope,
                                    _ operation: @escaping (BearySettingsViewController) -> Void) -> () -> Void {
        { [weak self] in
            guard let self else { return }
            guard self.canPresentTransferMenu(scope) else {
                #if DEBUG && targetEnvironment(simulator)
                BearyPDFStudio.nativeTrace(self, "transfer-action-rejected")
                #endif
                return
            }
            operation(self)
        }
    }

    /// 首层只分导入与导出。导入仍直接选择文件，导出先选择格式；
    /// 两层不叠弹，格式操作仍走原有验证/照片定位/分享流程。
    @objc func openImportExportPage() {
        showImportExportChoices(scope: .current)
    }

    private func showImportExportChoices(scope: TransferMenuScope) {
        guard canPresentTransferMenu(scope) else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.import_export.title", comment: ""), message: nil, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.import.confirm", comment: ""), subtitle: NSLocalizedString("settings.import.subtitle", comment: ""), style: .default, handler: transferMenuAction(scope) {
                $0.importDiaryButtonTapped()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.import_export.export", comment: ""), style: .default, handler: transferMenuAction(scope) {
                $0.showExportFormats(scope: scope)
            }),
        ])
    }

    /// 设置搜索只进入正确的选择器，不直接发起任何格式的导出。
    @objc func openExportFormats() {
        showExportFormats(scope: .current)
    }

    @objc func openImportPickerFromSearch() {
        guard canPresentTransferMenu(.current) else { return }
        importDiaryButtonTapped()
    }

    private func showExportFormats(scope: TransferMenuScope) {
        guard canPresentTransferMenu(scope) else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.import_export.export", comment: ""), message: nil, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.backup.title", comment: ""), subtitle: NSLocalizedString("settings.backup.subtitle", comment: ""), style: .default, handler: transferMenuAction(scope) {
                $0.backupButtonTapped()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.markdown_export.title", comment: ""), subtitle: NSLocalizedString("settings.markdown_export.subtitle", comment: ""), style: .default, handler: transferMenuAction(scope) {
                $0.exportMarkdownButtonTapped()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("pdf.r62.title", comment: ""), subtitle: NSLocalizedString("pdf.r62.ordinary", comment: ""), style: .default, handler: transferMenuAction(scope) { host in
                #if DEBUG && targetEnvironment(simulator)
                BearyPDFStudio.nativeTrace(host, "transfer-pdf-action")
                #endif
                BearyPDFStudio.present(from: host, account: scope.accountId ?? BearyEntrySyncStore.localBucketAccountId,
                                       isCurrent: { scope == .current })
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.json_export.title", comment: ""), subtitle: NSLocalizedString("settings.json_export.subtitle", comment: ""), style: .default, handler: transferMenuAction(scope) {
                $0.exportButtonTapped()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("topbar.back", comment: ""), style: .cancel, handler: transferMenuAction(scope) {
                $0.showImportExportChoices(scope: scope)
            }),
        ])
    }

    @objc func openStorageSettingsPage() {
        let vc = BearyStorageSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    /// 同步行点按：进同步子页（各路设置都在页内）。
    @objc func openSyncSettingsPage() {
        let vc = BearySyncSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    /// 账号与隐私（2026-12-15 五组版合并）：账号行（点进编辑资料，
    /// 游客显登录引导）／隐私／安全／MCP（本组内直达，不再埋进
    /// 安全子页第三层）。账号行内容由 refreshAccountCard 重建。
    func buildPrivacySecuritySection() {
        let accountRowsContainer = UIView()
        accountRowsContainer.translatesAutoresizingMaskIntoConstraints = false
        accountRowsStack.translatesAutoresizingMaskIntoConstraints = false
        accountRowsStack.axis = .vertical
        accountRowsStack.spacing = BearySpace.lg
        accountRowsStack.alignment = .fill
        accountRowsContainer.addSubview(accountRowsStack)
        NSLayoutConstraint.activate([
            accountRowsStack.topAnchor.constraint(equalTo: accountRowsContainer.topAnchor),
            accountRowsStack.leadingAnchor.constraint(equalTo: accountRowsContainer.leadingAnchor),
            accountRowsStack.trailingAnchor.constraint(equalTo: accountRowsContainer.trailingAnchor),
            accountRowsStack.bottomAnchor.constraint(equalTo: accountRowsContainer.bottomAnchor),
        ])
        let privacyContent = makeRow(title: NSLocalizedString("settings.privacy.title", comment: ""), iconName: "icon_shield", showChevron: true)
        let privacyButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.privacy.title", comment: ""), target: self, action: #selector(openPrivacySettingsPage))
        let securityContent = makeRow(title: NSLocalizedString("settings.security.title", comment: ""), iconName: "icon_key", showChevron: true)
        let securityButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.security.title", comment: ""), target: self, action: #selector(openSecuritySettingsPage))
        let mcpContent = makeRow(title: NSLocalizedString("settings.security.mcp_title", comment: ""), iconName: "icon_link", showChevron: true)
        let mcpButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.security.mcp_title", comment: ""), target: self, action: #selector(openMCPSettingsPage))
        let mcpRow = makeSettingsTappableRow(content: mcpContent, button: mcpButton)
        // 注销作本卡末行灰字（2026-12-23 设置整合：「备份与导出」
        // 重复行删、「账号更多」折叠取消）；行本体在
        // buildAccountActionSection 建好后塞进容器，游客整行藏。
        deleteAccountRowContainer.translatesAutoresizingMaskIntoConstraints = false
        let group = BearySettingsUI.makeGroupCard(title: NSLocalizedString(profileGroupKey, comment: ""), rows: [
            accountRowsContainer,
            makeSettingsTappableRow(content: privacyContent, button: privacyButton),
            makeSettingsTappableRow(content: securityContent, button: securityButton),
            mcpRow,
            deleteAccountRowContainer,
        ], captureTitle: { [weak self] in self?.profileGroupTitle = $0 })
        mcpRowWrapper = group.wrappers[group.wrappers.count - 2]
        mcpRowSeparator = group.separators[group.separators.count - 2]
        deleteAccountRowWrapper = group.wrappers.last
        deleteAccountRowSeparator = group.separators.last
        accountSecurityWrap.addArrangedSubview(group.card)
        refreshAccountCard()
    }

    @objc func openMCPSettingsPage() {
        guard SessionManager.shared.currentUser?.id != nil else { return }
        let vc = BearyMCPSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    @objc func acknowledgementsRowTapped() {
        let vc = BearyAcknowledgementsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    /// 隐私子页：隐私遮罩、自动获取定位、自动获取天气。
    @objc func openPrivacySettingsPage() {
        let vc = BearyPrivacySettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    /// 安全子页：邮箱验证码登录、登录设备、生物识别锁。
    /// 登录设备不在设置页打开时预拉、回包不落盘：进安全页才经共享
    /// 加载拉取（2026-12-11 死 UI 三档）；设备页内退出其他设备成功后
    /// 经 onSessionsChanged 调 loadSessions(force:) 重拉。
    @objc func openSecuritySettingsPage() {
        let vc = BearySecuritySettingsViewController()
        if let owner = reconcileAuxOwner() {
            vc.sessionsOwner = owner
            vc.sessions = accountSessions.nilIfEmpty
            vc.sessionsFailed = sessionsLoadFailed
            vc.sessionsCountText = deviceCountLabel.text
        }
        vc.sessionsLoad = accountSessionsLoad
        vc.onSessionsChanged = { [weak self] in self?.loadSessions(force: true) }
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    // MARK: - 设置搜索

    /// 顶部搜索框：surface2 圆角容器＋官方 icon_search＋共享搜索框工厂。
    func makeSettingsSearchBar() -> UIView {
        let wrap = UIView()
        wrap.backgroundColor = BearyColors.surface2
        wrap.layer.cornerRadius = BearyCorners.single
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: BearyIconImages.image(named: "icon_search", pointSize: 16))
        icon.tintColor = BearyColors.gray
        icon.contentMode = .scaleAspectFit
        icon.isAccessibilityElement = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(icon)
        BearySearchField.configure(
            settingsSearchField,
            placeholder: NSLocalizedString("settings.search.placeholder", comment: ""),
            pointSize: 15, scaling: .scaled, delegate: nil,
            changeTarget: self, changeAction: #selector(settingsSearchChanged))
        settingsSearchField.clearButtonMode = .whileEditing
        settingsSearchField.accessibilityLabel = NSLocalizedString("settings.search.placeholder", comment: "")
        wrap.addSubview(settingsSearchField)
        NSLayoutConstraint.activate([
            wrap.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            icon.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: BearySpace.md),
            icon.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            settingsSearchField.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: BearySpace.sm),
            settingsSearchField.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -BearySpace.md),
            settingsSearchField.topAnchor.constraint(equalTo: wrap.topAnchor),
            settingsSearchField.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        scrollView.keyboardDismissMode = .onDrag
        return wrap
    }

    /// 搜索默认藏起：以 Plus 卡顶边为界算隐藏偏移（搜索框高随
    /// Dynamic Type 变，不写死数值）；首次布局把偏移设到 Plus
    /// 贴顶（留 md 顶距，与无搜索时一致），搜索框整只在视口
    /// 上方。下拉 1:1 露出，无显隐跳变；之后只更新吸附界，
    /// 不再改偏移（子页返回、loading 收起走锚点保位）。
    func applySettingsSearchHiddenOffset() {
        guard scrollView.bounds.height > 0, plusWrap.superview != nil else { return }
        let target = contentStack.frame.minY + plusWrap.frame.minY - BearySpace.md
        guard target > 0 else { return }
        settingsSearchHiddenOffset = target
        guard settingsSearchInitialOffsetApplied == false else { return }
        settingsSearchInitialOffsetApplied = true
        scrollView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
    }

    /// 搜索索引一条：标题/组/别名都存 key、查询时现本地化（切语言
    /// 不过期）；action 为纯进子页动作（直达），nil 时滚动到
    /// scrollTarget 所在组（开关/危险/分享类不自动执行）。
    private struct SettingsSearchEntry {
        let titleKey: String
        let groupKey: String?
        let keywordKeys: [String]
        let action: Selector?
        let scrollTarget: UIView?
        /// 设置同步记账键（最近改动一行按它对号；无记账的项为 nil）。
        var recentKey: String? = nil
        enum Availability { case always, localProfile, account, alternateIcons, appLockEnabled }
        var availability: Availability = .always
        var revealHelpMore: Bool = false
    }

    private var settingsSearchEntries: [SettingsSearchEntry] {
        var entries: [SettingsSearchEntry] = [
            .init(titleKey: "plus.title", groupKey: nil, keywordKeys: [], action: #selector(openPlusPage), scrollTarget: nil),
            .init(titleKey: "settings.sync.title", groupKey: "settings.data_sync_group", keywordKeys: ["settings.search.keywords.sync"], action: #selector(openSyncSettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.storage_space.title", groupKey: "settings.data_sync_group", keywordKeys: ["settings.search.keywords.storage"], action: #selector(openStorageSettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.import_export.title", groupKey: "settings.data_sync_group", keywordKeys: ["settings.search.keywords.import_export"], action: #selector(openImportExportPage), scrollTarget: nil),
            .init(titleKey: "settings.delete_data.title", groupKey: "settings.data_sync_group", keywordKeys: [], action: #selector(openSyncSettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.icloud_sync.title", groupKey: "settings.data_sync_group", keywordKeys: [], action: #selector(openSyncSettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.lan_sync.title", groupKey: "settings.data_sync_group", keywordKeys: [], action: #selector(openSyncSettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.sync_prefs.wifi_only", groupKey: "settings.data_sync_group", keywordKeys: ["settings.sync_prefs.wifi_only_detail"], action: #selector(openSyncSettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.storage.clear_all_title", groupKey: "settings.data_sync_group", keywordKeys: [], action: #selector(openStorageSettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.repair.title", groupKey: "settings.data_sync_group", keywordKeys: ["settings.repair.subtitle"], action: #selector(openStorageSettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.import_export.export", groupKey: "settings.data_sync_group", keywordKeys: ["settings.backup.title", "settings.backup.subtitle", "settings.markdown_export.title", "settings.markdown_export.subtitle", "pdf.r62.title", "settings.json_export.title", "settings.json_export.subtitle"], action: #selector(openExportFormats), scrollTarget: nil),
            .init(titleKey: "settings.import.title", groupKey: "settings.data_sync_group", keywordKeys: ["settings.import.subtitle"], action: #selector(openImportPickerFromSearch), scrollTarget: nil),
            .init(titleKey: "settings.upload_quality.title", groupKey: "settings.personalize.title", keywordKeys: ["settings.upload_quality.original", "settings.upload_quality.compressed"], action: #selector(uploadQualityRowTapped), scrollTarget: nil, recentKey: "beary_upload_quality"),
            .init(titleKey: "settings.autoplay_live_photo", groupKey: "settings.personalize.title", keywordKeys: [], action: nil, scrollTarget: personalizeWrap, recentKey: "beary_live_photo_autoplay_enabled"),
            .init(titleKey: "settings.theme.title", groupKey: "settings.personalize.title", keywordKeys: ["settings.search.keywords.theme", "settings.theme.follow_system", "settings.theme.light_mode", "settings.theme.dark_mode"], action: #selector(openThemeSettingsPage), scrollTarget: nil, recentKey: BearySettingsSyncKeys.themeKey),
            .init(titleKey: "settings.app_icon.title", groupKey: "settings.personalize.title", keywordKeys: [], action: nil, scrollTarget: personalizeWrap, availability: .alternateIcons),
            .init(titleKey: "settings.image_layout.title", groupKey: "settings.personalize.title", keywordKeys: ["settings.image_layout.row", "settings.image_layout.grid", "settings.image_layout.carousel"], action: #selector(imageLayoutRowTapped), scrollTarget: nil, recentKey: "beary_image_layout"),
            .init(titleKey: "settings.festival_fall.title", groupKey: "settings.personalize.title", keywordKeys: ["settings.festival_fall.detail"], action: nil, scrollTarget: personalizeWrap),
            .init(titleKey: "settings.restore_defaults.title", groupKey: "settings.personalize.title", keywordKeys: ["settings.theme.title", "settings.image_layout.title", "settings.notifications.title", "settings.sound.title", "settings.haptics.title", "settings.language.title"] + (UIApplication.shared.supportsAlternateIcons ? ["settings.app_icon.title"] : []), action: #selector(restoreDefaultsTapped), scrollTarget: nil),
            .init(titleKey: "settings.privacy.title", groupKey: profileGroupKey, keywordKeys: ["settings.search.keywords.privacy"], action: #selector(openPrivacySettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.security.title", groupKey: profileGroupKey, keywordKeys: ["settings.search.keywords.security"], action: #selector(openSecuritySettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.security.mcp_title", groupKey: profileGroupKey, keywordKeys: [], action: #selector(openMCPSettingsPage), scrollTarget: nil, availability: .account),
            .init(titleKey: "settings.privacy.mask_title", groupKey: profileGroupKey, keywordKeys: [], action: #selector(openPrivacySettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.privacy.auto_location_title", groupKey: profileGroupKey, keywordKeys: ["settings.privacy.auto_location_detail"], action: #selector(openPrivacySettingsPage), scrollTarget: nil, recentKey: "beary_auto_fetch_location_enabled"),
            .init(titleKey: "settings.privacy.auto_weather_title", groupKey: profileGroupKey, keywordKeys: ["settings.privacy.auto_weather_detail"], action: #selector(openPrivacySettingsPage), scrollTarget: nil, recentKey: "beary_auto_fetch_weather_enabled"),
            .init(titleKey: "settings.privacy.transcript_title", groupKey: profileGroupKey, keywordKeys: ["settings.privacy.transcript_detail"], action: #selector(openPrivacySettingsPage), scrollTarget: nil, availability: .account),
            .init(titleKey: "settings.privacy.widget_excerpt_title", groupKey: profileGroupKey, keywordKeys: ["settings.privacy.widget_excerpt_detail"], action: #selector(openPrivacySettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.privacy.spotlight_title", groupKey: profileGroupKey, keywordKeys: ["settings.privacy.spotlight_detail"], action: #selector(openPrivacySettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.devices.title", groupKey: profileGroupKey, keywordKeys: [], action: #selector(openSecuritySettingsPage), scrollTarget: nil, availability: .account),
            .init(titleKey: "settings.applock.grace_title", groupKey: profileGroupKey, keywordKeys: [], action: #selector(openSecuritySettingsPage), scrollTarget: nil, availability: .appLockEnabled),
            .init(titleKey: "settings.security.passkey_title", groupKey: profileGroupKey, keywordKeys: ["settings.security.passkey_add"], action: #selector(openSecuritySettingsPage), scrollTarget: nil, availability: .account),
            .init(titleKey: "editprofile.name_label", groupKey: profileGroupKey, keywordKeys: [], action: #selector(editLocalProfile), scrollTarget: nil, availability: .localProfile),
            .init(titleKey: "editprofile.title", groupKey: profileGroupKey, keywordKeys: [], action: nil, scrollTarget: accountSecurityWrap, availability: .account),
            .init(titleKey: "settings.account.delete_account", groupKey: profileGroupKey, keywordKeys: [], action: nil, scrollTarget: accountSecurityWrap, availability: .account),
            .init(titleKey: "feedback.title", groupKey: "settings.help_feedback.title", keywordKeys: [], action: #selector(openFeedbackPage), scrollTarget: nil),
            .init(titleKey: "settings.faq.title", groupKey: "settings.help_feedback.title", keywordKeys: [], action: #selector(openFAQPage), scrollTarget: nil),
            .init(titleKey: "wishwall.title", groupKey: "settings.help_feedback.title", keywordKeys: [], action: #selector(openWishWallPage), scrollTarget: nil),
            .init(titleKey: "settings.share_beary.title", groupKey: "settings.help_feedback.title", keywordKeys: [], action: nil, scrollTarget: shareBearyRowWrapper, revealHelpMore: true),
            .init(titleKey: "settings.diagnostics.view_title", groupKey: "settings.help_feedback.title", keywordKeys: [], action: #selector(openDiagnosticsPage), scrollTarget: nil),
            .init(titleKey: "settings.diagnostics.record_title", groupKey: "settings.help_feedback.title", keywordKeys: ["settings.diagnostics.record_detail"], action: #selector(openDiagnosticsPage), scrollTarget: nil),
            .init(titleKey: "settings.help.more_title", groupKey: "settings.help_feedback.title", keywordKeys: [], action: nil, scrollTarget: dataFeedbackWrap),
            .init(titleKey: "settings.credits.website", groupKey: "settings.help_feedback.title", keywordKeys: [], action: #selector(openCreditsWebsite), scrollTarget: nil),
            .init(titleKey: "login.welcome.legal_privacy_title", groupKey: "settings.help_feedback.title", keywordKeys: [], action: #selector(openPrivacyText), scrollTarget: nil),
            .init(titleKey: "login.welcome.legal_terms_title", groupKey: "settings.help_feedback.title", keywordKeys: [], action: #selector(openTermsText), scrollTarget: nil),
            .init(titleKey: "settings.credits.third_party", groupKey: "settings.help_feedback.title", keywordKeys: [], action: #selector(acknowledgementsRowTapped), scrollTarget: nil),
            .init(titleKey: "settings.editor.title", groupKey: "settings.general_group", keywordKeys: [], action: #selector(openEditorSettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.editor.first_line_indent", groupKey: "settings.general_group", keywordKeys: ["settings.editor.first_line_indent_detail"], action: #selector(openEditorSettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.editor.smart_calc", groupKey: "settings.general_group", keywordKeys: ["settings.editor.smart_calc_detail"], action: #selector(openEditorSettingsPage), scrollTarget: nil),
            .init(titleKey: "settings.notifications.title", groupKey: "settings.general_group", keywordKeys: ["settings.search.keywords.notifications"], action: #selector(openNotificationSettingsPage), scrollTarget: nil),
            .init(titleKey: "local_notifications.daily_reminder.title", groupKey: "settings.general_group", keywordKeys: ["local_notifications.daily_reminder.detail"], action: #selector(openNotificationSettingsPage), scrollTarget: nil, recentKey: "beary.localNotifications.dailyReminder"),
            .init(titleKey: "widget.history.title", groupKey: "settings.general_group", keywordKeys: ["local_notifications.past_day.detail"], action: #selector(openNotificationSettingsPage), scrollTarget: nil, recentKey: "beary.localNotifications.pastDay"),
            .init(titleKey: "local_notifications.trash_expiry.title", groupKey: "settings.general_group", keywordKeys: [], action: #selector(openNotificationSettingsPage), scrollTarget: nil, recentKey: BearySettingsSyncKeys.trashExpiryKey),
            .init(titleKey: "settings.sound.title", groupKey: "settings.general_group", keywordKeys: [], action: nil, scrollTarget: generalNotifyWrap, recentKey: "beary_sound_enabled"),
            .init(titleKey: "settings.haptics.title", groupKey: "settings.general_group", keywordKeys: [], action: nil, scrollTarget: generalNotifyWrap),
            .init(titleKey: "settings.language.title", groupKey: "settings.general_group", keywordKeys: [], action: #selector(openLanguageSettingsPage), scrollTarget: nil, recentKey: "beary_app_language"),
        ]
        // 开发者模式行仅开启时入索引，与主页显隐同口径（D9 增量）。
        if BearyDeveloperMode.shared.isEnabled {
            entries.append(.init(titleKey: "devmode.title", groupKey: "settings.help_feedback.title", keywordKeys: [], action: #selector(openDeveloperModePage), scrollTarget: nil))
        }
        // Match the live capability rather than the previous search snapshot.
        // In particular a cached account card is not authorization to enter MCP.
        return entries.filter { entry in
            guard entry.action != nil || entry.scrollTarget != nil else { return false }
            switch entry.availability {
            case .always: return true
            case .localProfile: return SessionManager.shared.isConfirmedLocalGuest
            case .account: return SessionManager.shared.currentUser?.id != nil
            case .alternateIcons: return UIApplication.shared.supportsAlternateIcons
            case .appLockEnabled: return BearyAppLockSettings.isEnabled
            }
        }
    }

    /// Refresh only when identity or available destinations change.
    func refreshSettingsSearchAvailability() {
        guard settingsSearchAccountId != SessionManager.shared.currentUser?.id ||
              settingsSearchAuthEpoch != SessionManager.shared.currentAuthEpoch ||
              settingsSearchAvailableTitleKeys != settingsSearchEntries.map(\.titleKey) else { return }
        settingsSearchChanged()
    }

    @objc func settingsSearchChanged() {
        let query = (settingsSearchField.text ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for view in settingsSearchResultsStack.arrangedSubviews {
            settingsSearchResultsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let index = settingsSearchEntries
        settingsSearchAccountId = SessionManager.shared.currentUser?.id
        settingsSearchAuthEpoch = SessionManager.shared.currentAuthEpoch
        settingsSearchAvailableTitleKeys = index.map(\.titleKey)
        settingsSearchMatchedTitleKeys = []
        guard query.isEmpty == false else {
            settingsSearchResultsStack.isHidden = true
            refreshSettingsSearchRecent()
            return
        }
        settingsSearchRecentStack.isHidden = true
        settingsSearchRecentTitleKey = nil
        settingsSearchRecentButton = nil
        let matched = index.filter { entry in
            var haystack = [entry.titleKey, NSLocalizedString(entry.titleKey, comment: "")]
            if let groupKey = entry.groupKey {
                haystack.append(NSLocalizedString(groupKey, comment: ""))
            }
            haystack += entry.keywordKeys.map { NSLocalizedString($0, comment: "") }
            return haystack.joined(separator: " ").lowercased().contains(query)
        }
        settingsSearchResultsStack.isHidden = false
        guard matched.isEmpty == false else {
            let label = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
            label.text = NSLocalizedString("settings.search.no_results", comment: "")
            label.numberOfLines = 0
            label.textAlignment = .center
            settingsSearchResultsStack.addArrangedSubview(label)
            return
        }
        var rows: [UIView] = []
        for (index, entry) in matched.enumerated() {
            let detail = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray)
            detail.text = entry.groupKey.map { NSLocalizedString($0, comment: "") }
            let content = makeRow(
                title: NSLocalizedString(entry.titleKey, comment: ""),
                detailLabel: entry.groupKey == nil ? nil : detail,
                showChevron: entry.action != nil)
            let button = BearySettingsUI.makeCoverButton(
                accessibilityLabel: NSLocalizedString(entry.titleKey, comment: ""),
                target: self, action: #selector(settingsSearchResultTapped(_:)))
            button.tag = index
            rows.append(makeSettingsTappableRow(content: content, button: button))
            settingsSearchMatchedTitleKeys.append(entry.titleKey)
        }
        settingsSearchResultsStack.addArrangedSubview(
            BearySettingsUI.makeGroupCard(title: nil, rows: rows).card)
    }

    @objc func settingsSearchResultTapped(_ sender: UIButton) {
        guard sender.isDescendant(of: settingsSearchResultsStack),
              settingsSearchMatchedTitleKeys.indices.contains(sender.tag) else { return }
        selectSettingsSearchEntry(titleKey: settingsSearchMatchedTitleKeys[sender.tag])
    }

    /// Re-resolve the same semantic destination at tap time. The account
    /// and visible capabilities may have changed since the result was made.
    private func selectSettingsSearchEntry(titleKey: String) {
        guard settingsSearchAccountId == SessionManager.shared.currentUser?.id,
              settingsSearchAuthEpoch == SessionManager.shared.currentAuthEpoch else {
            settingsSearchChanged()
            return
        }
        guard let entry = settingsSearchEntries.first(where: { $0.titleKey == titleKey }) else {
            settingsSearchChanged()
            return
        }
        settingsSearchField.resignFirstResponder()
        if let action = entry.action {
            _ = perform(action)
            return
        }
        guard let target = entry.scrollTarget else { return }
        // Locate the real row; never perform a share, toggle or destructive
        // action on behalf of a search result.
        if entry.revealHelpMore, let disclosure = helpMoreDisclosure, !disclosure.isExpanded {
            setDisclosureExpanded(disclosure, true, animated: false)
        }
        guard target.isDescendant(of: scrollView) else { return }
        if (settingsSearchField.text ?? "").isEmpty == false {
            settingsSearchField.text = nil
            settingsSearchChanged()
        }
        scrollToSettingsGroup(target)
    }

    /// 滚到所在组并短暂高亮（搜索结果与最近改动一行共用）。
    private func scrollToSettingsGroup(_ target: UIView) {
        view.layoutIfNeeded()
        let frame = target.convert(target.bounds, to: scrollView)
        scrollView.setContentOffset(
            CGPoint(x: 0, y: max(frame.minY - BearySpace.lg, -scrollView.adjustedContentInset.top)),
            animated: BearyMotion.animated(true))
        target.layer.cornerRadius = BearyCorners.groupedCard
        target.backgroundColor = BearyColors.hov
        UIView.animate(withDuration: BearyMotion.normal, delay: BearyMotion.normal,
                       options: [.curveEaseOut], animations: {
            target.backgroundColor = .clear
        })
    }

    /// 最近改动只显一行（D9 增量）：设置同步记账里时间戳最大、且
    /// 索引里对得上号的那项；没有记账（从未改过）或正在搜索时
    /// 整行不显，不占位。点按与搜索结果同口径直达/定位。
    func refreshSettingsSearchRecent() {
        for view in settingsSearchRecentStack.arrangedSubviews {
            settingsSearchRecentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        settingsSearchRecentTitleKey = nil
        settingsSearchRecentButton = nil
        let query = (settingsSearchField.text ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.isEmpty,
              let recent = BearySettingsSync.mostRecentLocalChange(),
              let entry = settingsSearchEntries.first(where: { $0.recentKey == recent.key }) else {
            settingsSearchRecentStack.isHidden = true
            return
        }
        settingsSearchRecentTitleKey = entry.titleKey
        let title = BearySettingsUI.makeSectionTitle(
            NSLocalizedString("settings.search.recent_title", comment: ""))
        settingsSearchRecentStack.addArrangedSubview(title)
        let detail = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray)
        detail.text = entry.groupKey.map { NSLocalizedString($0, comment: "") }
        let content = makeRow(
            title: NSLocalizedString(entry.titleKey, comment: ""),
            detailLabel: entry.groupKey == nil ? nil : detail,
            showChevron: entry.action != nil)
        let button = BearySettingsUI.makeCoverButton(
            accessibilityLabel: NSLocalizedString(entry.titleKey, comment: ""),
            target: self, action: #selector(settingsSearchRecentTapped(_:)))
        settingsSearchRecentButton = button
        settingsSearchRecentStack.addArrangedSubview(
            BearySettingsUI.makeGroupCard(
                title: nil,
                rows: [makeSettingsTappableRow(content: content, button: button)]).card)
        settingsSearchRecentStack.isHidden = false
    }

    @objc func settingsSearchRecentTapped(_ sender: UIButton) {
        guard !settingsSearchRecentStack.isHidden,
              sender === settingsSearchRecentButton,
              sender.isDescendant(of: settingsSearchRecentStack),
              let titleKey = settingsSearchRecentTitleKey else { return }
        selectSettingsSearchEntry(titleKey: titleKey)
    }
}

// MARK: - 搜索下拉吸附

extension BearySettingsViewController: UIScrollViewDelegate {
    /// 松手时搜索框只露一半最难看：目标偏移落在藏起与全露之间
    /// 时吸附到近的一端。正在输入/已有查询时不吸附（结果栈在
    /// 搜索框下，吸附会把结果顶走）。
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard scrollView === self.scrollView, settingsSearchHiddenOffset > 0 else { return }
        guard settingsSearchField.isFirstResponder == false,
              (settingsSearchField.text ?? "").isEmpty else { return }
        let target = targetContentOffset.pointee.y
        guard target > 0, target < settingsSearchHiddenOffset else { return }
        targetContentOffset.pointee.y = target < settingsSearchHiddenOffset / 2 ? 0 : settingsSearchHiddenOffset
    }
}
