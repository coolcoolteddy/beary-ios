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
        let locationLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0)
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
    }

    // MARK: - 行

    private var datePicker: UIDatePicker?

    private func switchRow(title: String, detail: String? = nil, isOn: Bool, onChange: @escaping (Bool) -> Void) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        let textStack = UIStackView()
        textStack.axis = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        let titleLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0)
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
        toggle.isOn = isOn
        // 闭包弱引控件：UIAction 被控件持有，强引会造成控件自循环泄漏。
        toggle.addAction(UIAction { [weak toggle] _ in
            guard let toggle = toggle else { return }
            onChange(toggle.isOn)
        }, for: .valueChanged)
        row.addArrangedSubview(toggle)
        return row
    }

    private func buttonRow(title: String, onTap: @escaping () -> Void) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        let titleLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0)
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
        row.spacing = 8
        let titleLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0)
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
        row.spacing = 12
        let titleLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0)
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
}
