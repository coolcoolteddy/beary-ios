import UIKit

// O-2 拆分：行/卡片搭建＋buildLayout＋各分区搭建＋同步状态行（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    // MARK: - 布局

    /// F3：行图标容器（网页 row-icon 口径：36 圆角 12、底色取页面 bg、内 18 灰 svg）。
    /// 图标一律走 BearyIconImages（官方 sprite 渲染的黑色描边 PNG + alwaysTemplate），
    /// 不用 SF Symbol；iconName 为 nil 的行（网页本身无图标的 Plus/ID 卡行）不补图标。
    func makeRowIcon(_ iconName: String) -> UIView {
        BearySettingsUI.makeRowIcon(iconName, paperStyle: true)
    }

    // 第十轮审计文案 a：可点行删「查看」二字——行标题＋行尾箭头已表达可进入。
    // detailLabel 传 nil 时不占位；showChevron 时行尾补官方右箭头（与 Plus
    // 入口行同款：spacer 吸剩余宽度、箭头顶到行尾）。
    func makeRow(title: String, detailLabel: UILabel? = nil, iconName: String? = nil, showChevron: Bool = false, onIconImageView: ((UIImageView) -> Void)? = nil) -> UIStackView {
        BearySettingsUI.makeNavContent(title: title, detailLabel: detailLabel, iconName: iconName, showChevron: showChevron, spacerBeforeDetail: showChevron, paperStyle: true, onIconImageView: onIconImageView)
    }

    func makeCardView() -> UIView {
        let card = BearySettingsUI.makeCardView()
        card.backgroundColor = BearyColors.diaryPaper
        return card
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
        let card = BearySettingsUI.makeGroupedCardView(paperStyle: true)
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
        let titleLabelValue = BearySettingsUI.makeSectionTitle(title, kern: nil)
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
            headerContent.topAnchor.constraint(equalTo: headerWrap.topAnchor, constant: 8),
            headerContent.leadingAnchor.constraint(equalTo: headerWrap.leadingAnchor, constant: 16),
            headerContent.trailingAnchor.constraint(equalTo: headerWrap.trailingAnchor, constant: -16),
            headerContent.bottomAnchor.constraint(equalTo: headerWrap.bottomAnchor, constant: -8),
            headerWrap.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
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
        let grouped = BearySettingsUI.appendGroupRows(to: bodyStack, rows: rows, repinCoverButtons: true, paperStyle: true)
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
        let topBar = identityHeader
        identityHeader.install(in: self)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollView.delaysContentTouches = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceVertical = true
        // 设置页底补画面（2026-11-29）：滚动容器贴边到底，不留安全区黑带——
        // contentInsetAdjustmentBehavior = .never，否则系统会自动在底部补 34pt
        // 安全区 inset，内容滚到底仍停在安全区顶、黑带还在。顶部不受影响：
        // 容器顶接在顶栏底下，本就不在顶部安全区里。
        scrollView.contentInsetAdjustmentBehavior = .never
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.lg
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
        let plusGroup = BearySettingsUI.makeGroupCard(title: nil, rows: [plusEntryRow], paperStyle: true)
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
        ], paperStyle: true)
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
        let logout = NSLocalizedString("settings.logout_confirm_title", comment: "")
        let logoutContent = makeRow(title: logout, iconName: "icon_logout")
        let logoutButton = BearySettingsUI.makeCoverButton(accessibilityLabel: logout, target: self, action: #selector(logoutButtonTapped))
        logoutButton.accessibilityIdentifier = "settings.account.logout"
        deleteAccountRowContainer.translatesAutoresizingMaskIntoConstraints = false
        let group = BearySettingsUI.makeGroupCard(title: NSLocalizedString(profileGroupKey, comment: ""), rows: [
            accountRowsContainer,
            makeSettingsTappableRow(content: privacyContent, button: privacyButton),
            makeSettingsTappableRow(content: securityContent, button: securityButton),
            mcpRow,
            makeSettingsTappableRow(content: logoutContent, button: logoutButton),
            deleteAccountRowContainer,
        ], paperStyle: true, captureTitle: { [weak self] in self?.profileGroupTitle = $0 })
        mcpRowWrapper = group.wrappers[group.wrappers.count - 3]
        mcpRowSeparator = group.separators[group.separators.count - 3]
        logoutWrapper = group.wrappers[group.wrappers.count - 2]
        logoutSeparator = group.separators[group.separators.count - 2]
        deleteAccountRowWrapper = group.wrappers.last
        deleteAccountRowSeparator = group.separators.last
        accountSecurityWrap.addArrangedSubview(group.card)
        refreshAccountCard()
    }

    @objc func openMCPSettingsPage() {
        guard SessionManager.shared.currentUser?.id != nil,
              viewIfLoaded?.window != nil, !isPresentingSettingsPage,
              presentedViewController == nil, !BearyMotion.isPageTransitionActive(self) else { return }
        isPresentingSettingsPage = true
        defer { isPresentingSettingsPage = false }
        BearySystemSheet.present(BearyMCPSettingsViewController(), from: self)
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
}
