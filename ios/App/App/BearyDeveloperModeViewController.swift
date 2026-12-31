// 开发者模式页（2026-11-08 新增）：
// 入口只有设置页底部版本号连点 5 次（见 BearySettingsViewController.versionFooterTapped），
// 平时完全看不见。页内全部控制只改内存预览态（BearyDevPreviewState），
// 不写本地库、不上云，退出开发者模式即清掉（见 BearyDeveloperMode.exit）。
// 总开关关掉时本页自动关闭；网络模拟只拦请求不改数据，重启 App 自动关。

import UIKit
import UserNotifications

final class BearyDeveloperModeViewController: BearySettingsSubpageViewController {

    /// 本页全部分段器（segmentedRow 新建时登记）：字号档变更时逐个
    /// 重刷标题 attributes——setTitleTextAttributes 的字体只在赋值时
    /// 解析一次，不跟随 Dynamic Type（与反馈页 typeSegmented 同口径）。
    private var segmentedControls: [BearyHit44SegmentedControl] = []

    init() {
        super.init(title: NSLocalizedString("devmode.title", comment: ""))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let note = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        note.text = NSLocalizedString("devmode.note", comment: "")
        contentStack.addArrangedSubview(note)

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.master_switch.group", comment: ""), rows: [
            switchRow(title: NSLocalizedString("devmode.master_switch.row", comment: ""), isOn: BearyDeveloperMode.shared.isEnabled) { [weak self] isOn in
                guard let self = self else { return }
                if isOn {
                    BearyDeveloperMode.shared.setEnabled(true, window: self.view.window)
                } else {
                    BearyDeveloperMode.shared.exit(window: self.view.window)
                    self.dismiss(animated: BearyMotion.animated(true))
                }
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.plus_section", comment: ""), rows: [
            segmentedRow(title: NSLocalizedString("devmode.plus_override", comment: ""), options: [NSLocalizedString("devmode.plus_mode_follow", comment: ""), NSLocalizedString("devmode.plus_mode_force_on", comment: ""), NSLocalizedString("devmode.plus_mode_force_off", comment: "")], selected: Self.plusModeIndex(BearyDeveloperMode.shared.plusOverrideMode)) { index in
                BearyDeveloperMode.shared.setPlusOverrideMode(Self.plusMode(index))
            },
        ]))

        var notificationRows: [UIView] = []
        for kind in BearyLocalNotifications.Kind.allCases {
            notificationRows.append(buttonRow(title: kind.title) { [weak self] in
                self?.fireNotificationTest(kind: kind)
            })
        }
        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.notifications_section", comment: ""), rows: notificationRows))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("widget.history.title", comment: ""), rows: [
            switchRow(title: NSLocalizedString("devmode.fake_data_preview", comment: ""), detail: NSLocalizedString("devmode.fake_data_preview_detail", comment: ""), isOn: BearyDevPreviewState.pastDayPreview) { isOn in
                BearyDevPreviewState.pastDayPreview = isOn
                BearyDeveloperMode.shared.postChange(kind: "preview")
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.time_travel_section", comment: ""), rows: [
            datePickerRow(),
            actionRow(title: NSLocalizedString("timeline.today_button", comment: "")) { [weak self] in
                BearyDevPreviewState.fakeDay = nil
                BearyDeveloperMode.shared.postChange(kind: "date")
                self?.resetDatePicker()
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.network_section", comment: ""), rows: [
            segmentedRow(
                title: NSLocalizedString("devmode.request_simulation", comment: ""),
                options: [NSLocalizedString("devmode.network_normal", comment: ""), NSLocalizedString("devmode.network_offline", comment: ""), NSLocalizedString("devmode.network_slow", comment: ""), NSLocalizedString("devmode.network_500", comment: "")],
                selected: networkSimulationIndex()
            ) { index in
                switch index {
                case 1: BearyDevPreviewState.networkSimulation = .offline
                case 2: BearyDevPreviewState.networkSimulation = .slow
                case 3: BearyDevPreviewState.networkSimulation = .serverError
                default: BearyDevPreviewState.networkSimulation = .normal
                }
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.state_preview_section", comment: ""), rows: [
            segmentedRow(title: NSLocalizedString("memory.tab.timeline", comment: ""), options: [NSLocalizedString("devmode.preview_option_none", comment: ""), NSLocalizedString("devmode.preview_option_empty", comment: ""), NSLocalizedString("devmode.preview_option_error", comment: ""), NSLocalizedString("devmode.preview_option_loading", comment: "")], selected: forcedIndex(BearyDevPreviewState.forcedTimeline)) { index in
                BearyDevPreviewState.forcedTimeline = Self.forcedState(index)
                BearyDeveloperMode.shared.postChange(kind: "forcedTimeline")
            },
            segmentedRow(title: NSLocalizedString("timeline.drawer.trash", comment: ""), options: [NSLocalizedString("devmode.preview_option_none", comment: ""), NSLocalizedString("devmode.preview_option_empty", comment: ""), NSLocalizedString("devmode.preview_option_error", comment: ""), NSLocalizedString("devmode.preview_option_loading", comment: "")], selected: forcedIndex(BearyDevPreviewState.forcedTrash)) { index in
                BearyDevPreviewState.forcedTrash = Self.forcedState(index)
                BearyDeveloperMode.shared.postChange(kind: "forcedTrash")
            },
            segmentedRow(title: NSLocalizedString("search.placeholder.diary_or_user", comment: ""), options: [NSLocalizedString("devmode.preview_option_none", comment: ""), NSLocalizedString("devmode.preview_option_empty", comment: ""), NSLocalizedString("devmode.preview_option_error", comment: ""), NSLocalizedString("devmode.preview_option_loading", comment: "")], selected: forcedIndex(BearyDevPreviewState.forcedSearch)) { index in
                BearyDevPreviewState.forcedSearch = Self.forcedState(index)
                BearyDeveloperMode.shared.postChange(kind: "forcedSearch")
            },
            segmentedRow(title: NSLocalizedString("map.title", comment: ""), options: [NSLocalizedString("devmode.preview_option_none", comment: ""), NSLocalizedString("devmode.preview_option_empty", comment: ""), NSLocalizedString("devmode.preview_option_error", comment: ""), NSLocalizedString("devmode.preview_option_loading", comment: "")], selected: forcedIndex(BearyDevPreviewState.forcedMap)) { index in
                BearyDevPreviewState.forcedMap = Self.forcedState(index)
                BearyDeveloperMode.shared.postChange(kind: "forcedMap")
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.large_text", comment: ""), rows: [
            switchRow(title: NSLocalizedString("devmode.large_text", comment: ""), detail: NSLocalizedString("devmode.large_text_detail", comment: ""), isOn: BearyDevPreviewState.fontScale > 1.0) { isOn in
                BearyDevPreviewState.fontScale = isOn ? 1.3 : 1.0
                BearyDeveloperMode.shared.postChange(kind: "font")
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.appearance_section", comment: ""), rows: [
            segmentedRow(title: NSLocalizedString("devmode.appearance", comment: ""), options: [NSLocalizedString("settings.theme.follow_system", comment: ""), NSLocalizedString("devmode.appearance_light", comment: ""), NSLocalizedString("devmode.appearance_dark", comment: "")], selected: appearanceIndex()) { [weak self] index in
                let style: UIUserInterfaceStyle = index == 1 ? .light : (index == 2 ? .dark : .unspecified)
                BearyDeveloperMode.shared.applyAppearance(style, on: self?.view.window)
            },
        ]))

        // 定位诊断（2026-12-14 街道不准修）：最近一次定位的模式/结算路径/误差。
        let locationLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        locationLabel.text = BearyLocationDiagnostics.lastSummary
            ?? NSLocalizedString("devmode.location_none", comment: "")
        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.location_section", comment: ""), rows: [
            locationLabel,
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.list_scrolling_section", comment: ""), rows: [
            switchRow(title: NSLocalizedString("devmode.fake_entries", comment: ""), detail: NSLocalizedString("devmode.fake_entries.detail", comment: ""), isOn: BearyDevPreviewState.fakeEntriesEnabled) { isOn in
                BearyDevPreviewState.fakeEntriesEnabled = isOn
                BearyDeveloperMode.shared.postChange(kind: "fakeEntries")
            },
        ]))

        // 节日飘落（2026-12-15 Li 定）：十个节日各一个开关、互斥单选；
        // 打开哪个回时间线就飘哪个（每次进页都飘），全关恢复正常逻辑。
        // 选择本机存、不上云（BearyFestivalFallDevOverride）。
        var festivalFallRows: [UIView] = []
        let festivalFallNote = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        festivalFallNote.text = NSLocalizedString("devmode.festival_fall.detail", comment: "")
        festivalFallRows.append(festivalFallNote)
        // 节日期间（2026-12-15 Li 定）：打开即视为节日期间，回应弹窗
        // 底部出现节日栏；节日取上面选中的那个，没选时取最近的下一个。
        festivalFallRows.append(switchRow(title: NSLocalizedString("devmode.festival_period", comment: ""), detail: NSLocalizedString("devmode.festival_period.detail", comment: ""), isOn: BearyFestivalPeriodDevOverride.storedIsOn) { isOn in
            BearyFestivalPeriodDevOverride.setOn(isOn)
        })
        for festival in BearyFestival.allCases {
            let row = switchRow(title: NSLocalizedString(festival.titleKey, comment: ""), isOn: BearyFestivalFallDevOverride.storedSelection == festival) { [weak self] isOn in
                if isOn {
                    BearyFestivalFallDevOverride.setSelected(festival)
                    self?.syncFestivalFallSwitches(selected: festival)
                    // 打开当场就在本页飘（2026-12-16 Li 报没飘：原先只等
                    // 回时间线切页钩子，关设置回主页不触发，看着像没生效）。
                    self?.showFestivalFallNow()
                } else if BearyFestivalFallDevOverride.storedSelection == festival {
                    BearyFestivalFallDevOverride.setSelected(nil)
                    self?.festivalFallOverlay?.onFinished = nil
                    self?.festivalFallOverlay?.dismiss()
                    self?.festivalFallOverlay = nil
                }
                BearyDeveloperMode.shared.postChange(kind: "festivalFall")
            }
            if let toggle = Self.findSwitch(in: row) {
                festivalFallSwitches[festival.rawValue] = toggle
            }
            festivalFallRows.append(row)
        }
        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.festival_fall.section", comment: ""), rows: festivalFallRows))

        // 难触发状态（2026-12-15 Li 定）：开关点开直接触发真实状态的
        // 呈现层，假数据只放内存，退出开发者模式即清。注销成功、暗格
        // Face ID、游客合并（静默并桶无可见状态）、回收站自动清除
        // （静默清理无 UI）不做假触发。
        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.trigger.section_update", comment: ""), rows: [
            actionRow(title: NSLocalizedString("devmode.trigger.force_update", comment: "")) { [weak self] in
                self?.triggerForceUpdate()
            },
            actionRow(title: NSLocalizedString("devmode.trigger.announcement", comment: "")) { [weak self] in
                self?.triggerAnnouncement()
            },
            actionRow(title: NSLocalizedString("devmode.trigger.soft_update", comment: "")) { [weak self] in
                self?.triggerSoftUpdate()
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.trigger.section_plus", comment: ""), rows: [
            actionRow(title: NSLocalizedString("devmode.trigger.plus_gate", comment: "")) { [weak self] in
                self?.triggerPlusGate()
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.trigger.section_sync", comment: ""), rows: [
            switchRow(title: NSLocalizedString("devmode.trigger.sync_failed", comment: ""), isOn: BearyDevPreviewState.syncFailedPreview) { [weak self] isOn in
                BearyDevPreviewState.syncFailedPreview = isOn
                if isOn { self?.presentDataStatus() }
            },
            switchRow(title: NSLocalizedString("devmode.trigger.stale_sync", comment: ""), detail: NSLocalizedString("devmode.trigger.stale_sync_detail", comment: ""), isOn: BearyDevPreviewState.staleSyncPreview) { [weak self] isOn in
                BearyDevPreviewState.staleSyncPreview = isOn
            },
            switchRow(title: NSLocalizedString("devmode.trigger.conflict", comment: ""), isOn: BearyDevPreviewState.conflictPreview) { [weak self] isOn in
                BearyDevPreviewState.conflictPreview = isOn
                if isOn { self?.presentConflicts() }
            },
            actionRow(title: NSLocalizedString("devmode.trigger.snapshot", comment: "")) { [weak self] in
                self?.triggerSnapshot()
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("timeline.drawer.trash", comment: ""), rows: [
            switchRow(title: NSLocalizedString("devmode.trigger.trash_expiring", comment: ""), detail: NSLocalizedString("devmode.trigger.trash_expiring_detail", comment: ""), isOn: BearyDevPreviewState.trashExpiringPreview) { [weak self] isOn in
                BearyDevPreviewState.trashExpiringPreview = isOn
                if isOn {
                    BearyDevPreviewState.trashFakeRemovedIds = []
                    self?.presentTrash()
                }
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.trigger.section_review", comment: ""), rows: [
            actionRow(title: NSLocalizedString("devmode.trigger.year_empty", comment: "")) { [weak self] in
                self?.triggerYearReview(full: false)
            },
            actionRow(title: NSLocalizedString("devmode.trigger.year_full", comment: "")) { [weak self] in
                self?.triggerYearReview(full: true)
            },
            actionRow(title: NSLocalizedString("devmode.trigger.heatmap_streak", comment: "")) { [weak self] in
                self?.triggerHeatmapStreak()
            },
            switchRow(title: NSLocalizedString("devmode.trigger.annual_report_force", comment: ""), detail: NSLocalizedString("devmode.trigger.annual_report_force_detail", comment: ""), isOn: BearyDevPreviewState.annualReportForcePreview) { isOn in
                BearyDevPreviewState.annualReportForcePreview = isOn
                BearyDeveloperMode.shared.postChange(kind: "preview")
            },
            switchRow(title: NSLocalizedString("devmode.trigger.welcome_back", comment: ""), detail: NSLocalizedString("devmode.trigger.welcome_back_detail", comment: ""), isOn: BearyDevPreviewState.welcomeBackPreview) { [weak self] isOn in
                BearyDevPreviewState.welcomeBackPreview = isOn
                BearyDeveloperMode.shared.postChange(kind: "preview")
                if isOn { self?.triggerToast(key: "devmode.trigger.welcome_back_toast") }
            },
        ]))


        // 新增诊断（2026-12-19 Li 点头预览）：同步／旧密文迁移／积雪／重弹／
        // 示例／导入导出日志。只在开发者模式页出现；危险动作二次确认，
        // 示例清理只删 sample-1/2/3，不碰真日记。
        let syncInfo = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        syncInfo.text = devSyncSummary()
        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.diag.sync_section", comment: ""), rows: [
            syncInfo,
            actionRow(title: NSLocalizedString("devmode.diag.pending_queue", comment: "")) { [weak self] in
                self?.showPendingQueue()
            },
        ]))

        let encryptionInfo = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        encryptionInfo.text = devEncryptionSummary()
        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.diag.encryption_section", comment: ""), rows: [
            encryptionInfo,
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.diag.season_section", comment: ""), rows: [
            segmentedRow(title: NSLocalizedString("devmode.diag.snow_cap", comment: ""), options: [NSLocalizedString("devmode.diag.snow_follow", comment: ""), NSLocalizedString("devmode.diag.snow_on", comment: ""), NSLocalizedString("devmode.diag.snow_off", comment: "")], selected: snowCapIndex()) { index in
                BearyDevPreviewState.snowCapForce = index == 1 ? true : (index == 2 ? false : nil)
                BearyDeveloperMode.shared.postChange(kind: "preview")
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.diag.replay_section", comment: ""), rows: [
            actionRow(title: NSLocalizedString("devmode.diag.announcement_replay", comment: "")) { [weak self] in
                guard let self = self else { return }
                BearyAnnouncementCenter.shared.devReplay(from: self)
            },
            actionRow(title: NSLocalizedString("devmode.diag.import_guide_replay", comment: "")) { [weak self] in
                guard let self = self else { return }
                if !BearyImportOnboarding.devReplay(from: self) {
                    self.triggerToast(key: "devmode.diag.replay_blocked")
                }
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.diag.sample_section", comment: ""), rows: [
            actionRow(title: NSLocalizedString("devmode.diag.sample_seed", comment: "")) { [weak self] in
                BearySampleDiaries.devSeedSamples { [weak self] success in
                    guard success else {
                        if let self { BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry) }
                        return
                    }
                    BearyDeveloperMode.shared.postChange(kind: "preview")
                    self?.triggerToast(key: "devmode.diag.sample_seeded")
                }
            },
            actionRow(title: NSLocalizedString("devmode.diag.sample_clear", comment: "")) { [weak self] in
                self?.confirmClearSamples()
            },
        ]))

        let transferInfo = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        transferInfo.text = BearyDevLastTransfer.summary()
            ?? NSLocalizedString("devmode.diag.transfer_none", comment: "")
        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.diag.transfer_section", comment: ""), rows: [
            transferInfo,
            actionRow(title: NSLocalizedString("devmode.diag.export_log", comment: "")) { [weak self] in
                self?.exportDiagnosticsLog()
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.trigger.section_failure", comment: ""), rows: [
            actionRow(title: NSLocalizedString("devmode.trigger.location_denied", comment: "")) { [weak self] in
                self?.triggerLocationDenied()
            },
            switchRow(title: NSLocalizedString("devmode.trigger.draft_corrupt", comment: ""), isOn: BearyDevPreviewState.draftCorruptPreview) { [weak self] isOn in
                BearyDevPreviewState.draftCorruptPreview = isOn
                if isOn { self?.presentDraftBox() }
            },
        ]))
    }

    // MARK: - 行

    private var datePicker: UIDatePicker?

    /// 节日飘落十个开关的引用（互斥同步用），key 为节日 rawValue。
    private var festivalFallSwitches: [String: UISwitch] = [:]

    /// 本页当场飘的覆盖层（开关打开即挂，关即收）。
    private var festivalFallOverlay: BearyFestivalFallOverlayView?

    /// 开关打开当场在本页飘一次；换节日重开一轮，不叠层。
    private func showFestivalFallNow() {
        // 先摘旧层回调再收，免得旧层淡出完成把新层引用清掉。
        festivalFallOverlay?.onFinished = nil
        festivalFallOverlay?.dismiss()
        festivalFallOverlay = nil
        let topBarBottom = view.safeAreaInsets.top + 60
        let overlay = BearyFestivalFall.showIfNeeded(in: view, topBarBottom: topBarBottom)
        festivalFallOverlay = overlay
        overlay?.onFinished = { [weak self] in
            self?.festivalFallOverlay = nil
        }
    }

    /// 互斥同步：选中一个，其余开关当场关掉。
    private func syncFestivalFallSwitches(selected: BearyFestival) {
        for (rawValue, toggle) in festivalFallSwitches where rawValue != selected.rawValue {
            toggle.setOn(false, animated: true)
        }
    }

    private static func findSwitch(in view: UIView) -> UISwitch? {
        if let toggle = view as? UISwitch { return toggle }
        for sub in view.subviews {
            if let found = findSwitch(in: sub) { return found }
        }
        return nil
    }

    private func switchRow(title: String, detail: String? = nil, isOn: Bool, onChange: @escaping (Bool) -> Void) -> UIView {
        let row = BearySettingsSwitchRowStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.md
        let textStack = UIStackView()
        textStack.axis = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        titleLabel.text = title
        textStack.addArrangedSubview(titleLabel)
        if let detail = detail {
            let detailLabel = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
            detailLabel.text = detail
            textStack.addArrangedSubview(detailLabel)
        }
        row.addArrangedSubview(textStack)
        let spacer = UIView()
        row.addArrangedSubview(spacer)
        let toggle = UISwitch()
        BearySwitchStyle.apply(to: toggle)
        toggle.accessibilityLabel = title
        toggle.isOn = isOn
        // 闭包弱引控件：UIAction 被控件持有，强引会造成控件自循环泄漏。
        toggle.addAction(UIAction { [weak toggle] _ in
            guard let toggle = toggle else { return }
            onChange(toggle.isOn)
        }, for: .valueChanged)
        row.addArrangedSubview(toggle)
        // 整行可点（开关统一定版，与设置开关行同口径）。
        row.bearySwitchToggle = toggle
        row.bearyInstallSwitchTap(on: row)
        return row
    }

    private func buttonRow(title: String, onTap: @escaping () -> Void) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.md
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        titleLabel.text = title
        row.addArrangedSubview(titleLabel)
        let spacer = UIView()
        row.addArrangedSubview(spacer)
        let button = UIButton(type: .system)
        button.setTitle(NSLocalizedString("devmode.send_test_notification", comment: ""), for: .normal)
        button.titleLabel?.font = BearyDynamicType.smallSemiboldFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        button.addAction(UIAction { _ in onTap() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        row.addArrangedSubview(button)
        return row
    }

    /// 整行操作按钮（文案即按钮，如“回到今天”）。
    private func actionRow(title: String, onTap: @escaping () -> Void) -> UIView {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = BearyDynamicType.smallSemiboldFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        button.contentHorizontalAlignment = .left
        button.addAction(UIAction { _ in onTap() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            for segmented in segmentedControls {
                applySegmentedTitleAttributes(to: segmented)
            }
        }
    }

    /// 分段器标题字体（反馈页同款）：未选 secondary、选中 smallSemibold
    /// ＋ bg 字（选中底 ink，深浅两档成对反色）。
    private func applySegmentedTitleAttributes(to segmented: BearyHit44SegmentedControl) {
        segmented.setTitleTextAttributes([.font: BearyDynamicType.secondaryFont()], for: .normal)
        segmented.setTitleTextAttributes([.font: BearyDynamicType.smallSemiboldFont(), .foregroundColor: BearyColors.bg], for: .selected)
    }

    private func segmentedRow(title: String, options: [String], selected: Int, onChange: @escaping (Int) -> Void) -> UIView {
        let row = UIStackView()
        row.axis = .vertical
        row.alignment = .fill
        row.spacing = BearySpace.sm
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        titleLabel.text = title
        row.addArrangedSubview(titleLabel)
        // 统一分段器（Hit44 扩热区＋ink 选中色＋语义字体，与反馈页
        // typeSegmented 同口径）：视觉高下限 36，热区由 Hit44 扩到 44。
        let segmented = BearyHit44SegmentedControl(items: options)
        segmented.selectedSegmentIndex = selected
        segmented.selectedSegmentTintColor = BearyColors.ink
        applySegmentedTitleAttributes(to: segmented)
        segmented.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        segmentedControls.append(segmented)
        // 闭包弱引控件：UIAction 被控件持有，强引会造成控件自循环泄漏。
        segmented.addAction(UIAction { [weak segmented] _ in
            guard let segmented = segmented else { return }
            onChange(segmented.selectedSegmentIndex)
        }, for: .valueChanged)
        row.addArrangedSubview(segmented)
        return row
    }

    private func datePickerRow() -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.md
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        titleLabel.text = NSLocalizedString("date.relative.today", comment: "")
        row.addArrangedSubview(titleLabel)
        let spacer = UIView()
        row.addArrangedSubview(spacer)
        let picker = UIDatePicker()
        picker.datePickerMode = .date
        picker.preferredDatePickerStyle = .compact
        picker.locale = Locale(identifier: "zh_CN")
        picker.timeZone = TimeZone(identifier: "Asia/Shanghai")
        picker.date = BearyDevPreviewState.fakeTodayDate() ?? Date()
        // 闭包弱引控件：UIAction 被控件持有，强引会造成控件自循环泄漏。
        picker.addAction(UIAction { [weak self, weak picker] _ in
            guard let self = self, let picker = picker else { return }
            let components = BearyBeijingDay.calendar.dateComponents([.year, .month, .day], from: picker.date)
            guard let year = components.year, let month = components.month, let day = components.day else { return }
            BearyDevPreviewState.fakeDay = (year: year, month: month, day: day)
            BearyDeveloperMode.shared.postChange(kind: "date")
        }, for: .valueChanged)
        datePicker = picker
        row.addArrangedSubview(picker)
        return row
    }

    private func resetDatePicker() {
        datePicker?.date = Date()
    }

    // MARK: - 初始选中

    private func networkSimulationIndex() -> Int {
        switch BearyDevPreviewState.networkSimulation {
        case .offline: return 1
        case .slow: return 2
        case .serverError: return 3
        case .normal: return 0
        }
    }

    private static func plusMode(_ index: Int) -> BearyDeveloperMode.PlusOverrideMode {
        switch index {
        case 1: return .forceOn
        case 2: return .forceOff
        default: return .followReal
        }
    }

    private static func plusModeIndex(_ mode: BearyDeveloperMode.PlusOverrideMode) -> Int {
        switch mode {
        case .followReal: return 0
        case .forceOn: return 1
        case .forceOff: return 2
        }
    }

    private static func forcedState(_ index: Int) -> BearyDevPreviewState.ForcedState {
        switch index {
        case 1: return .empty
        case 2: return .error
        case 3: return .loading
        default: return .none
        }
    }

    private func forcedIndex(_ state: BearyDevPreviewState.ForcedState) -> Int {
        switch state {
        case .empty: return 1
        case .error: return 2
        case .loading: return 3
        case .none: return 0
        }
    }

    private func appearanceIndex() -> Int {
        // 深浅色不持久化：进页时按进开发者模式时记下的窗口外观取初值
        //（viewDidLoad 时 view.window 尚为 nil，读不到窗口样式）。
        switch BearyDeveloperMode.shared.appearanceStyle {
        case .light: return 1
        case .dark: return 2
        default: return 0
        }
    }

    // MARK: - 通知测试

    private func fireNotificationTest(kind: BearyLocalNotifications.Kind) {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard BearyLocalNotifications.isAuthorized(settings) else {
                    BearyToast.show(in: self.view, message: NSLocalizedString("local_notifications.permission_denied_toast", comment: ""))
                    return
                }
                BearyLocalNotifications.shared.testFire(kind: kind) { [weak self] accepted in
                    DispatchQueue.main.async {
                        guard let self, self.viewIfLoaded?.window != nil else { return }
                        let message = accepted
                            ? String(format: NSLocalizedString("devmode.test_notification_sent", comment: ""), kind.title)
                            : BearyRepeatedCopy.operationFailedRetry
                        BearyToast.show(in: self.view, message: message)
                    }
                }
            }
        }
    }
    // MARK: - 难触发状态

    private func triggerToast(key: String) {
        BearyToast.show(in: view, message: NSLocalizedString(key, comment: ""))
    }

    private func presentFullScreen(_ page: UIViewController) {
        page.modalPresentationStyle = .fullScreen
        present(page, animated: BearyMotion.animated(true))
    }

    private func fakeAnnouncement() -> BearyAnnouncement {
        BearyAnnouncement(
            id: -1,
            title: NSLocalizedString("devmode.trigger.announcement_title", comment: ""),
            content: NSLocalizedString("devmode.trigger.announcement_content", comment: ""),
            kind: "after-update",
            startsAt: nil,
            endsAt: nil,
            targetBuild: nil,
            createdAt: Date.nowMs
        )
    }

    /// 强制更新弹窗：真实 VC，开发者版可下滑关（真实版不可关，
    /// 假触发若照真实口径会把人锁在弹窗里）；不写任何更新状态。
    private func triggerForceUpdate() {
        let sheet = BearyForceUpdateViewController(
            message: NSLocalizedString("devmode.trigger.force_message", comment: ""),
            updateURL: BearyForceUpdateCenter.defaultUpdateURL,
            notes: fakeAnnouncement()
        )
        BearySystemSheet.present(sheet, from: self, dismissable: true)
    }

    private func triggerAnnouncement() {
        BearyAnnouncementSheet.show(from: self, announcement: fakeAnnouncement())
    }

    private func triggerSoftUpdate() {
        BearyForceUpdateSheet.showSoft(
            from: self,
            updateURL: BearyForceUpdateCenter.defaultUpdateURL,
            notes: fakeAnnouncement()
        )
    }

    /// 撞门落点：非 Plus 态的真实 Plus 页（与各门 fallback 同一页）。
    private func triggerPlusGate() {
        presentFullScreen(BearyPlusPageViewController(isPlus: false))
    }

    private func presentDataStatus() {
        presentFullScreen(BearySyncSettingsViewController())
    }

    private func presentConflicts() {
        presentFullScreen(BearyConflictSnapshotsViewController())
    }

    private func presentTrash() {
        presentFullScreen(BearyTrashViewController())
    }

    private func presentDraftBox() {
        let box = BearyDraftBoxViewController(onNew: {}, onOpen: { _ in })
        BearySystemSheet.present(box, from: self)
    }

    /// 快照生成恢复：假篇进真实快照列表，点行进预览看恢复入口；
    /// 恢复回调不接（假快照不进编辑器），清空只清内存。
    private func triggerSnapshot() {
        var entry = Entry()
        entry.id = "dev-fake-snapshot"
        entry.content = String(format: NSLocalizedString("devmode.trigger.snapshot_fake_content", comment: ""), 0)
        entry.createdAt = Date.nowMs
        BearySnapshotListViewController.show(from: self, entry: entry, onRestoreSnapshotToEditor: nil)
    }

    private func triggerLocationDenied() {
        BearyDevPreviewState.locationDeniedPreview = true
        BearyLocationPicker.show(from: self, currentLocation: nil, onSelect: { _ in }, onClear: {})
    }

    /// 年度回顾空年／丰满年：假日记只放内存，不写本地库与统计缓存。
    private func triggerYearReview(full: Bool) {
        let year = Calendar.current.component(.year, from: Date())
        let entries = full ? makeFakeYearEntries(year: year) : []
        let page = BearyYearReviewFancyViewController(year: year, allEntries: entries, isOwn: true)
        BearySystemSheet.presentPageSheet(page, from: self)
    }

    private func makeFakeYearEntries(year: Int) -> [Entry] {
        let calendar = Calendar.current
        var entries: [Entry] = []
        for dayOffset in stride(from: 0, to: 360, by: 2) {
            var components = DateComponents()
            components.year = year
            components.month = 1
            components.day = 1
            components.hour = 9 + dayOffset % 12
            guard let base = calendar.date(from: components),
                  let date = calendar.date(byAdding: .day, value: dayOffset, to: base),
                  calendar.component(.year, from: date) == year else { continue }
            var entry = Entry()
            entry.id = "dev-fake-year-\(dayOffset)"
            entry.content = String(
                format: NSLocalizedString("devmode.trigger.year_fake_content", comment: ""),
                dayOffset + 1
            )
            entry.createdAt = Int(date.timeIntervalSince1970 * 1000)
            entry.publishedAt = entry.createdAt
            entry.isMine = true
            entries.append(entry)
        }
        return entries
    }

    /// 热力长连写：连写 180 天的假日记喂真实热力视图。
    private func triggerHeatmapStreak() {
        let calendar = Calendar.current
        var entries: [Entry] = []
        for dayOffset in 0..<180 {
            guard let date = calendar.date(byAdding: .day, value: -dayOffset, to: Date()) else { continue }
            var entry = Entry()
            entry.id = "dev-fake-heatmap-\(dayOffset)"
            entry.content = NSLocalizedString("devmode.trigger.heatmap_fake_content", comment: "")
            entry.createdAt = Int(date.timeIntervalSince1970 * 1000)
            entries.append(entry)
        }
        let page = UIViewController()
        page.view.backgroundColor = BearyColors.bg
        let heatmap = BearyHeatmapView()
        heatmap.configure(entries: entries)
        page.view.addSubview(heatmap)
        NSLayoutConstraint.activate([
            heatmap.topAnchor.constraint(equalTo: page.view.safeAreaLayoutGuide.topAnchor, constant: BearySpace.lg),
            heatmap.leadingAnchor.constraint(equalTo: page.view.leadingAnchor, constant: BearySpace.lg),
            heatmap.trailingAnchor.constraint(equalTo: page.view.trailingAnchor, constant: -BearySpace.lg),
        ])
        page.preferredContentSize = CGSize(width: view.bounds.width, height: 340)
        BearySystemSheet.present(page, from: self)
    }

    // MARK: - 新增诊断（2026-12-19）

    private func snowCapIndex() -> Int {
        switch BearyDevPreviewState.snowCapForce {
        case .some(true): return 1
        case .some(false): return 2
        case .none: return 0
        }
    }

    private func devDateText(_ date: Date?) -> String {
        guard let date = date else {
            return NSLocalizedString("devmode.diag.never", comment: "")
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private func devSyncSummary() -> String {
        let road: String
        switch BearyEntrySync.shared.currentRoadKind {
        case .iCloud: road = NSLocalizedString("settings.sync_status.road_icloud", comment: "")
        case .lan: road = NSLocalizedString("settings.sync_status.road_lan", comment: "")
        case .webDAV: road = "WebDAV"
        case .cloud: road = NSLocalizedString("devmode.diag.road_server", comment: "")
        case .local: road = NSLocalizedString("devmode.diag.road_local", comment: "")
        }
        return String(format: NSLocalizedString("devmode.diag.sync_summary_format", comment: ""),
                      road,
                      BearyEntrySync.shared.displaySyncState.displayText,
                      devDateText(BearySyncPreferences.lastSyncAt))
    }

    /// 待同步队列清单：只列 id／操作／重试，不读日记正文。
    private func showPendingQueue() {
        let accountId = BearyEntrySync.shared.displayAccountId
            ?? SessionManager.localAccountId
        let items = BearySyncOutbox.load(accountId: accountId)
        let lines: [String]
        if items.isEmpty {
            lines = [NSLocalizedString("devmode.diag.pending_empty", comment: "")]
        } else {
            lines = items.map { item in
                var line = String(format: NSLocalizedString("devmode.diag.pending_item_format", comment: ""),
                                  item.entryId, item.op.rawValue, item.attempts)
                if let error = item.lastError, !error.isEmpty {
                    line += "\n" + error
                }
                return line
            }
        }
        presentDevText(title: NSLocalizedString("devmode.diag.pending_queue", comment: ""),
                       text: (NSString.localizedStringWithFormat(NSLocalizedString("devmode.diag.pending_count_format", comment: "") as NSString, items.count) as String)
                           + "\n\n" + lines.joined(separator: "\n\n"))
    }

    /// 旧密文迁移状态（云端加密已去掉）：本机曾开启标记还在
    /// 说明迁移未完成；主密钥在位才能把云端旧密文解回明文。
    private func devEncryptionSummary() -> String {
        let state = BearySyncEncryption.legacyWasEnabled
            ? NSLocalizedString("devmode.diag.encryption_legacy_pending", comment: "")
            : NSLocalizedString("devmode.diag.encryption_legacy_done", comment: "")
        let recovery = BearySyncEncryption.masterKey() != nil
            ? NSLocalizedString("devmode.diag.recovery_set", comment: "")
            : NSLocalizedString("devmode.diag.recovery_unset", comment: "")
        return String(format: NSLocalizedString("devmode.diag.encryption_summary_format", comment: ""),
                      state, recovery)
    }

    /// 清理示例：二次确认，只删 sample-1/2/3，真日记不动。
    private func confirmClearSamples() {
        BearyConfirmSheet.show(from: self,
            title: NSLocalizedString("devmode.diag.sample_clear", comment: ""),
            message: NSLocalizedString("devmode.diag.sample_clear_confirm", comment: ""),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("snapshot.clear", comment: ""), style: .destructive, handler: { [weak self] in
                    let removed = BearySampleDiaries.devClearSamples()
                    BearyDeveloperMode.shared.postChange(kind: "preview")
                    self?.triggerToast(key: removed > 0
                        ? "devmode.diag.sample_cleared"
                        : "devmode.diag.sample_none")
                }),
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel, handler: {}),
            ])
    }

    /// 导出诊断日志：DiagFile 全文写临时 txt 走分享面板，分享完删。
    private func exportDiagnosticsLog() {
        DiagFile.linesAsync { [weak self] lines in
            guard let self = self else { return }
            guard !lines.isEmpty else {
                self.triggerToast(key: "settings.diagnostics.empty")
                return
            }
            let url = BearyPaths.temporary
                .appendingPathComponent("beary-diagnostics.txt")
            do {
                try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            } catch {
                self.triggerToast(key: "settings.export.failed_retry")
                return
            }
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            BearyShareSheet.present(activity, from: self, sourceView: self.view,
                sourceRect: CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1)) { _, _, _, _ in
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func presentDevText(title: String, text: String) {
        let page = UIViewController()
        page.view.backgroundColor = BearyColors.bg
        let titleLabel = makeLabel(font: BearyDynamicType.pageTitleFont(), color: BearyColors.ink, lines: 1)
        titleLabel.text = title
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = BearyDynamicType.diagnosticsFont()
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = BearyColors.ink
        textView.backgroundColor = .clear
        textView.text = text
        textView.textContainer.lineFragmentPadding = 0
        textView.translatesAutoresizingMaskIntoConstraints = false
        page.view.addSubview(titleLabel)
        page.view.addSubview(textView)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: page.view.safeAreaLayoutGuide.topAnchor, constant: BearySpace.lg),
            titleLabel.leadingAnchor.constraint(equalTo: page.view.leadingAnchor, constant: BearySpace.lg),
            titleLabel.trailingAnchor.constraint(equalTo: page.view.trailingAnchor, constant: -BearySpace.lg),
            textView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: BearySpace.md),
            textView.leadingAnchor.constraint(equalTo: page.view.leadingAnchor, constant: BearySpace.lg),
            textView.trailingAnchor.constraint(equalTo: page.view.trailingAnchor, constant: -BearySpace.lg),
            textView.bottomAnchor.constraint(equalTo: page.view.safeAreaLayoutGuide.bottomAnchor),
        ])
        BearySystemSheet.present(page, from: self)
    }
}
