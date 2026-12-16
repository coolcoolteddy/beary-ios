// 开发者模式页（2026-11-08 新增）：
// 入口只有设置页底部版本号连点 5 次（见 BearySettingsViewController.versionFooterTapped），
// 平时完全看不见。页内全部控制只改内存预览态（BearyDevPreviewState），
// 不写本地库、不上云，退出开发者模式即清掉（见 BearyDeveloperMode.exit）。
// 总开关关掉时本页自动关闭；网络模拟只拦请求不改数据，重启 App 自动关。

import UIKit
import UserNotifications

final class BearyDeveloperModeViewController: BearySettingsSubpageViewController {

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
            switchRow(title: NSLocalizedString("devmode.plus_override", comment: ""), detail: NSLocalizedString("devmode.plus_override_detail", comment: ""), isOn: BearyDeveloperMode.shared.plusOverride) { isOn in
                BearyDeveloperMode.shared.setPlusOverride(isOn)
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

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.past_self_section", comment: ""), rows: [
            switchRow(title: NSLocalizedString("devmode.past_self_delivery_preview", comment: ""), detail: NSLocalizedString("devmode.past_self_delivery_preview_detail", comment: ""), isOn: BearyDevPreviewState.pastSelfDeliveryPreview) { isOn in
                BearyDevPreviewState.pastSelfDeliveryPreview = isOn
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

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.account_section", comment: ""), rows: [
            switchRow(title: NSLocalizedString("devmode.guest_preview", comment: ""), detail: NSLocalizedString("devmode.guest_preview_detail", comment: ""), isOn: BearyDevPreviewState.guestPreview) { isOn in
                BearyDevPreviewState.guestPreview = isOn
                BearyDeveloperMode.shared.postChange(kind: "account")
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
            actionRow(title: NSLocalizedString("devmode.trigger.maintenance", comment: "")) { [weak self] in
                self?.triggerToast(key: "common.feature_maintenance")
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.trigger.section_plus", comment: ""), rows: [
            switchRow(title: NSLocalizedString("devmode.trigger.plus_downgrade", comment: ""), detail: NSLocalizedString("devmode.trigger.plus_downgrade_detail", comment: ""), isOn: BearyDevPreviewState.plusDowngradePreview) { isOn in
                BearyDevPreviewState.plusDowngradePreview = isOn
                BearyDeveloperMode.shared.postChange(kind: "plus")
            },
            actionRow(title: NSLocalizedString("devmode.trigger.restore_failed", comment: "")) { [weak self] in
                self?.triggerToast(key: "plus.restore.failed")
            },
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
                if isOn { self?.triggerStaleSyncReminder() }
            },
            switchRow(title: NSLocalizedString("devmode.trigger.unsynced", comment: ""), detail: NSLocalizedString("devmode.trigger.unsynced_detail", comment: ""), isOn: BearyDevPreviewState.unsyncedPreview) { [weak self] isOn in
                BearyDevPreviewState.unsyncedPreview = isOn
                if isOn { self?.presentFullScreen(BearySyncSettingsViewController()) }
            },
            switchRow(title: NSLocalizedString("devmode.trigger.conflict", comment: ""), isOn: BearyDevPreviewState.conflictPreview) { [weak self] isOn in
                BearyDevPreviewState.conflictPreview = isOn
                if isOn { self?.presentConflicts() }
            },
            actionRow(title: NSLocalizedString("devmode.trigger.device_only_delete_failed", comment: "")) { [weak self] in
                self?.triggerToast(key: "vault.device_only.remote_purge_failed")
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
            switchRow(title: NSLocalizedString("devmode.trigger.welcome_back", comment: ""), detail: NSLocalizedString("devmode.trigger.welcome_back_detail", comment: ""), isOn: BearyDevPreviewState.welcomeBackPreview) { [weak self] isOn in
                BearyDevPreviewState.welcomeBackPreview = isOn
                BearyDeveloperMode.shared.postChange(kind: "preview")
                if isOn { self?.triggerToast(key: "devmode.trigger.welcome_back_toast") }
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.trigger.section_account", comment: ""), rows: [
            actionRow(title: NSLocalizedString("devmode.trigger.notification_denied", comment: "")) { [weak self] in
                self?.triggerToast(key: "local_notifications.permission_denied_toast")
            },
            actionRow(title: NSLocalizedString("devmode.trigger.onboarding", comment: "")) { [weak self] in
                self?.triggerOnboarding()
            },
            actionRow(title: NSLocalizedString("devmode.trigger.banned", comment: "")) { [weak self] in
                self?.triggerToast(key: "account.switch.banned")
            },
        ]))

        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("devmode.trigger.section_failure", comment: ""), rows: [
            actionRow(title: NSLocalizedString("devmode.trigger.import_failed", comment: "")) { [weak self] in
                self?.triggerToast(key: "settings.import.empty")
            },
            actionRow(title: NSLocalizedString("devmode.trigger.export_failed", comment: "")) { [weak self] in
                self?.triggerToast(key: "settings.export.failed_retry")
            },
            actionRow(title: NSLocalizedString("devmode.trigger.transcript_failed", comment: "")) { [weak self] in
                self?.triggerToast(key: "transcript.failed_toast")
            },
            actionRow(title: NSLocalizedString("devmode.trigger.location_denied", comment: "")) { [weak self] in
                self?.triggerLocationDenied()
            },
            actionRow(title: NSLocalizedString("devmode.trigger.mic_denied", comment: "")) { [weak self] in
                self?.triggerToast(key: "composer.voice.mic_denied")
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
        return button
    }

    private func segmentedRow(title: String, options: [String], selected: Int, onChange: @escaping (Int) -> Void) -> UIView {
        let row = UIStackView()
        row.axis = .vertical
        row.alignment = .fill
        row.spacing = BearySpace.sm
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        titleLabel.text = title
        row.addArrangedSubview(titleLabel)
        let segmented = UISegmentedControl(items: options)
        segmented.selectedSegmentIndex = selected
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
                BearyLocalNotifications.shared.testFire(kind: kind)
                BearyToast.show(in: self.view, message: String(format: NSLocalizedString("devmode.test_notification_sent", comment: ""), kind.title))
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

    /// 久未同步提醒：真实标题／正文的本地通知 2 秒后发，
    /// 不改提醒开关与既有排程（预览通知用独立标识）。
    private func triggerStaleSyncReminder() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard BearyLocalNotifications.isAuthorized(settings) else {
                    self.triggerToast(key: "local_notifications.permission_denied_toast")
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = NSLocalizedString("settings.sync_prefs.stale_reminder_notification_title", comment: "")
                content.body = NSLocalizedString("settings.sync_prefs.stale_reminder_notification_body", comment: "")
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)
                UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: "beary.sync.staleReminder.devpreview",
                                          content: content, trigger: trigger)
                )
                self.triggerToast(key: "devmode.trigger.stale_sync_toast")
            }
        }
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

    /// 首启引导：replay 模式呈现，三路回调只关页，
    /// 不写已看标记、不进登录／编辑器。
    private func triggerOnboarding() {
        let page = BearyOnboardingViewController(mode: .replay)
        page.onRequestLogin = { [weak page] in page?.dismiss(animated: BearyMotion.animated(true)) }
        page.onRequestCompose = { [weak page] in page?.dismiss(animated: BearyMotion.animated(true)) }
        page.onRequestBrowse = { [weak page] in page?.dismiss(animated: BearyMotion.animated(true)) }
        presentFullScreen(page)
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
}
