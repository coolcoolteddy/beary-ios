import UIKit

// ===== 今天页（Li 2026-12-22 定）：底栏三段 今天/时间线/回顾，打开默认进今天页。
// 主体直接内嵌编辑器（BearyComposerViewController todayMode）：日期天气地点
// meta、标题正文、照片/语音/模板工具、草稿自动保存全走编辑器既有口径，
// 不另造第二套编辑器。今天已有篇（非暗格非上锁最早一篇为今日主篇）→ 编辑态内嵌；
// 没有 → 新建态内嵌，自动保存成篇后换编辑态绑同一篇，之后只更新同一篇，
// 与编辑器同一篇不双份。今日重点≤3 与往年今天卡挂在编辑器内容栈末尾
// （todayExtrasView），随正文一起滚。Plus 不卡，游客可用（本地桶）。

// MARK: - 今日重点存储

/// 今日重点：≤3 条可勾选，不迁移、不提醒、不统计完成率。
/// 存 UserDefaults JSON {dayKey, items}，经设置同步 key beary_today_focus
/// 走既有 per-key LWW（iCloud Setting 记录 / LAN 设置交换，账号分桶与
/// E2E 加密同设置口径）。dayKey 不是今天读为空——昨日重点不迁移到今天。
enum BearyTodayFocusStore {
    static let defaultsKey = "beary_today_focus"
    static let maxItems = 3
    static let maxTextLength = 100

    struct Item: Codable, Equatable {
        var id: String
        var text: String
        var done: Bool
    }

    struct Payload: Codable, Equatable {
        var dayKey: String
        var items: [Item]
    }

    /// 设备本地日键（与那年今日「今天」同口径：查看设备时区）。
    static func dayKey(for date: Date = Date(), calendar: Calendar = BearyBeijingDay.deviceCalendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// 同步/落盘数据一律过校验：条数 clamp≤3、文本 trim 限长去换行、
    /// 重复 id 丢弃后者。畸形数据回 nil，调用方保留本地有效值不写回污染。
    static func sanitized(_ payload: Payload) -> Payload? {
        guard payload.dayKey.count == 10 else { return nil }
        var seen = Set<String>()
        var items: [Item] = []
        for item in payload.items {
            let text = item.text
                .components(separatedBy: .newlines).joined(separator: " ")
                .trimmed
            guard !item.id.isEmpty, !seen.contains(item.id), !text.isEmpty else { continue }
            seen.insert(item.id)
            items.append(Item(id: item.id,
                              text: String(text.prefix(maxTextLength)),
                              done: item.done))
            if items.count >= maxItems { break }
        }
        return Payload(dayKey: payload.dayKey, items: items)
    }

    static func decode(_ value: String) -> Payload? {
        guard let data = value.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        return sanitized(payload)
    }

    static func encode(_ payload: Payload) -> String {
        guard let data = try? JSONEncoder().encode(payload),
              let value = String(data: data, encoding: .utf8) else { return "" }
        return value
    }

    /// 当前落盘值（设置同步快照用；无值回空串，首同步不拿空盖对端）。
    static var storedValue: String {
        UserDefaults.standard.string(forKey: defaultsKey) ?? ""
    }

    /// 今天的重点；落盘是往日或畸形一律空（不迁移）。
    static func loadToday(now: Date = Date()) -> [Item] {
        guard let payload = decode(storedValue), payload.dayKey == dayKey(for: now) else { return [] }
        return payload.items
    }

    static func saveToday(_ items: [Item], now: Date = Date()) {
        let payload = sanitized(Payload(dayKey: dayKey(for: now), items: items))
            ?? Payload(dayKey: dayKey(for: now), items: [])
        UserDefaults.standard.set(encode(payload), forKey: defaultsKey)
        BearySettingsSync.shared.noteLocalChange(key: defaultsKey)
    }

    /// 设置同步远端应用：旧日 payload 不覆盖今日（离线设备跨午夜写旧日，
    /// 时间戳再新也不盖今天）；畸形不应用、保留本地。
    @discardableResult
    static func applyRemoteValue(_ value: String, now: Date = Date()) -> Bool {
        guard let payload = decode(value) else { return false }
        if let local = decode(storedValue), payload.dayKey < local.dayKey { return true }
        UserDefaults.standard.set(encode(payload), forKey: defaultsKey)
        BearyBroadcast.post(name: .bearyTodayFocusDidChange, object: nil)
        return true
    }
}

extension Notification.Name {
    static let bearyTodayFocusDidChange = Notification.Name("bearyTodayFocusDidChange")
}

// MARK: - 今天页

final class BearyTodayViewController: UIViewController {

    var onOpenEntry: ((Entry) -> Void)?
    var onRequireLogin: (() -> Void)?
    /// 今天篇自动保存落盘后通知容器刷新时间线/回顾（同 presentComposer onPublished 口径）。
    var onTodayEntrySaved: ((String) -> Void)?

    private var composer: BearyComposerViewController?
    private var boundEntryId: String?
    private var boundDayKey = BearyTodayFocusStore.dayKey()
    private var composerCleanVersion = 0
    private var loadGeneration = 0

    // 重点 + 往年卡（挂编辑器内容栈末尾）
    private let extrasStack = UIStackView()
    private let focusStack = UIStackView()
    private let focusAddButton = BearyHit44Button(type: .system)
    private let pastCard = UIControl()
    private let pastMetaLabel = UILabel()
    private let pastTitleLabel = UILabel()
    private let pastBodyLabel = UILabel()
    private let pastThumbView = UIImageView()
    private let pastErrorButton = BearyHit44Button(type: .system)
    private var pastEntry: Entry?
    private var focusItems: [BearyTodayFocusStore.Item] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildExtras()
        focusItems = BearyTodayFocusStore.loadToday()
        renderFocus()
        installComposer(entry: nil)
        reloadTodayEntry()
        NotificationCenter.default.addObserver(self, selector: #selector(focusDidChange),
                                               name: .bearyTodayFocusDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(dayDidChange),
                                               name: .NSCalendarDayChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(syncDidComplete),
                                               name: .bearySyncDidComplete, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// 容器切页显式转发（hide/show 不触发 appearance，同时间线 pageDidEnter 口径）。
    func pageDidEnter() {
        if boundDayKey != BearyTodayFocusStore.dayKey() {
            boundDayKey = BearyTodayFocusStore.dayKey()
            boundEntryId = nil
            focusItems = BearyTodayFocusStore.loadToday()
            renderFocus()
            installComposer(entry: nil)
        }
        reloadTodayEntry()
    }

    func pageDidLeave() {
        composer?.flushTodayAutoSave()
    }

    var isAtTop: Bool { true }
    var isRefreshingForRetap: Bool { false }
    func scrollToTop() { composer?.scrollToTopForToday() }
    func reloadToday() { reloadTodayEntry() }

    @objc private func focusDidChange() {
        focusItems = BearyTodayFocusStore.loadToday()
        renderFocus()
    }

    @objc private func dayDidChange() {
        DispatchQueue.main.async { [weak self] in self?.pageDidEnter() }
    }

    @objc private func syncDidComplete() {
        reloadTodayEntry()
    }

    // MARK: 编辑器内嵌

    private func installComposer(entry: Entry?) {
        if let old = composer {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        // extras 先摘下再挂新编辑器（内容栈随旧编辑器一起走）。
        extrasStack.removeFromSuperview()
        let vc = entry.map { BearyComposerViewController(entry: $0) } ?? BearyComposerViewController()
        vc.todayMode = true
        vc.todayExtrasView = extrasStack
        vc.publishToken = UUID()
        vc.onPublished = { [weak self] entryId, _ in
            guard let self = self else { return }
            self.boundEntryId = entryId
            self.onTodayEntrySaved?(entryId)
            self.reloadTodayEntry(forceBind: true)
        }
        vc.onUpdated = { [weak self] updated in
            guard let self = self, let entryId = updated.id else { return }
            self.boundEntryId = entryId
            self.onTodayEntrySaved?(entryId)
        }
        vc.onCancelled = { }
        vc.onRequireLogin = { [weak self] in self?.onRequireLogin?() }
        addChild(vc)
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(vc.view)
        NSLayoutConstraint.activate([
            vc.view.topAnchor.constraint(equalTo: view.topAnchor),
            vc.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            vc.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            vc.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        vc.didMove(toParent: self)
        composer = vc
        composerCleanVersion = vc.editorEditVersion
    }

    /// 读本地库定今天篇与往年卡。暗格/上锁/示例经 visibleEntries 排除，
    /// 不进今天页主体也不进往年卡。读失败（nil）与真空分开：往年区显重试，
    /// 不伪装成无往年；主体保持新建态可写。
    private func reloadTodayEntry(forceBind: Bool = false) {
        loadGeneration += 1
        let generation = loadGeneration
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let all = BearyEntrySyncStore.loadReadableEntries(accountId: accountId)
            DispatchQueue.main.async {
                guard let self = self, generation == self.loadGeneration else { return }
                guard let all = all else {
                    self.renderPast(entry: nil, failed: true)
                    return
                }
                let visible = BearyProfilePersonalLogic.visibleEntries(all, isOwn: true)
                let calendar = BearyBeijingDay.deviceCalendar
                let todayParts = calendar.dateComponents([.year, .month, .day], from: Date())
                let todayEntry = visible
                    .filter { entry in
                        guard let createdAt = entry.createdAt else { return false }
                        let parts = entry.diaryCalendar.dateComponents(
                            [.year, .month, .day],
                            from: Date(millisecondsSince1970: createdAt))
                        return parts.year == todayParts.year
                            && parts.month == todayParts.month
                            && parts.day == todayParts.day
                    }
                    .min { ($0.createdAt ?? 0) < ($1.createdAt ?? 0) }
                let past = BearyProfilePersonalLogic.thisDayHistoryByYear(
                    entries: visible, today: Date(), calendar: calendar).first
                self.renderPast(entry: past?.entries.first, year: past?.year, failed: false)
                // 绑定：已有绑定只认同一篇（不因更新的另一篇跳绑）；
                // 未绑定且编辑器干净（没在写）才绑今天最新篇，
                // 正在写时不换编辑器吞字，自动保存成篇后走 forceBind。
                let dirty = (self.composer?.editorEditVersion ?? 0) != self.composerCleanVersion
                // 绑定篇已被删/进暗格/上锁：干净时失效绑定回新建态，
                // 防自动保存把已删篇 upsert 复活（Ember 审查）。
                if let bound = self.boundEntryId, !dirty,
                   !visible.contains(where: { $0.id == bound }) {
                    self.boundEntryId = nil
                    self.installComposer(entry: nil)
                    return
                }
                if let todayEntry = todayEntry, let entryId = todayEntry.id,
                   entryId != self.boundEntryId, forceBind || !dirty {
                    self.boundEntryId = entryId
                    self.installComposer(entry: todayEntry)
                }
            }
        }
    }

    // MARK: 重点 + 往年卡视图

    private func buildExtras() {
        extrasStack.axis = .vertical
        extrasStack.spacing = BearySpace.md
        extrasStack.translatesAutoresizingMaskIntoConstraints = false

        let focusTitle = UILabel()
        focusTitle.text = NSLocalizedString("today.focus.title", comment: "")
        focusTitle.font = BearyDynamicType.sectionTitleFont()
        focusTitle.adjustsFontForContentSizeCategory = true
        focusTitle.textColor = BearyColors.ink
        focusTitle.accessibilityTraits = .header
        extrasStack.addArrangedSubview(focusTitle)

        focusStack.axis = .vertical
        focusStack.spacing = BearySpace.sm
        extrasStack.addArrangedSubview(focusStack)

        focusAddButton.setTitle(NSLocalizedString("today.focus.add", comment: ""), for: .normal)
        focusAddButton.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        focusAddButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        focusAddButton.titleLabel?.adjustsFontForContentSizeCategory = true
        focusAddButton.contentHorizontalAlignment = .leading
        focusAddButton.addTarget(self, action: #selector(addFocusTapped), for: .touchUpInside)
        focusAddButton.bearyAddPressFeedback()
        extrasStack.addArrangedSubview(focusAddButton)

        // 往年今天卡：整卡点开旧篇，首图缩略，无往年整卡隐藏（Li 2026-12-17 定版）。
        pastCard.backgroundColor = BearyColors.surface1
        pastCard.layer.cornerRadius = BearyCorners.groupedCard
        pastCard.clipsToBounds = true
        pastCard.isHidden = true
        pastCard.addTarget(self, action: #selector(pastCardTapped), for: .touchUpInside)
        let pastStack = UIStackView()
        pastStack.axis = .vertical
        pastStack.spacing = BearySpace.xs
        pastStack.translatesAutoresizingMaskIntoConstraints = false
        pastStack.isUserInteractionEnabled = false
        let pastHeading = UILabel()
        pastHeading.text = NSLocalizedString("today.past.title", comment: "")
        pastHeading.font = BearyDynamicType.secondarySemiboldFont()
        pastHeading.adjustsFontForContentSizeCategory = true
        pastHeading.textColor = BearyColors.deepOrangeText
        pastMetaLabel.font = BearyDynamicType.captionFont()
        pastMetaLabel.adjustsFontForContentSizeCategory = true
        pastMetaLabel.textColor = BearyColors.gray
        pastTitleLabel.font = BearyDynamicType.cardTitleFont()
        pastTitleLabel.adjustsFontForContentSizeCategory = true
        pastTitleLabel.textColor = BearyColors.ink
        pastTitleLabel.numberOfLines = 1
        pastBodyLabel.font = BearyDynamicType.secondaryFont()
        pastBodyLabel.adjustsFontForContentSizeCategory = true
        pastBodyLabel.textColor = BearyColors.gray
        pastBodyLabel.numberOfLines = 2
        for label in [pastHeading, pastMetaLabel, pastTitleLabel, pastBodyLabel] {
            pastStack.addArrangedSubview(label)
        }
        pastThumbView.contentMode = .scaleAspectFill
        pastThumbView.clipsToBounds = true
        pastThumbView.layer.cornerRadius = BearyCorners.single
        pastThumbView.translatesAutoresizingMaskIntoConstraints = false
        pastThumbView.isUserInteractionEnabled = false
        pastCard.addSubview(pastStack)
        pastCard.addSubview(pastThumbView)
        NSLayoutConstraint.activate([
            pastStack.topAnchor.constraint(equalTo: pastCard.topAnchor, constant: BearySpace.lg),
            pastStack.leadingAnchor.constraint(equalTo: pastCard.leadingAnchor, constant: BearySpace.lg),
            pastStack.bottomAnchor.constraint(equalTo: pastCard.bottomAnchor, constant: -BearySpace.lg),
            pastStack.trailingAnchor.constraint(lessThanOrEqualTo: pastThumbView.leadingAnchor, constant: -BearySpace.md),
            pastThumbView.trailingAnchor.constraint(equalTo: pastCard.trailingAnchor, constant: -BearySpace.lg),
            pastThumbView.centerYAnchor.constraint(equalTo: pastCard.centerYAnchor),
            pastThumbView.widthAnchor.constraint(equalToConstant: 72),
            pastThumbView.heightAnchor.constraint(equalToConstant: 72),
        ])
        extrasStack.addArrangedSubview(pastCard)

        pastErrorButton.setTitle(NSLocalizedString("today.past.load_failed_retry", comment: ""), for: .normal)
        pastErrorButton.setTitleColor(BearyColors.gray, for: .normal)
        pastErrorButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        pastErrorButton.titleLabel?.adjustsFontForContentSizeCategory = true
        pastErrorButton.contentHorizontalAlignment = .leading
        pastErrorButton.isHidden = true
        pastErrorButton.addTarget(self, action: #selector(pastRetryTapped), for: .touchUpInside)
        extrasStack.addArrangedSubview(pastErrorButton)
    }

    private func renderFocus() {
        for arranged in focusStack.arrangedSubviews {
            focusStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        for item in focusItems {
            let row = UIControl()
            row.backgroundColor = BearyColors.surface1
            row.layer.cornerRadius = BearyCorners.single
            row.accessibilityIdentifier = item.id
            row.addTarget(self, action: #selector(focusRowTapped(_:)), for: .touchUpInside)
            let check = UIImageView(image: item.done
                ? BearyIconImages.image(named: "icon_check_circle", pointSize: 22) : nil)
            check.tintColor = BearyColors.orange
            check.layer.borderWidth = item.done ? 0 : 1.5
            check.layer.borderColor = BearyColors.gray.cgColor
            check.layer.cornerRadius = BearyCorners.single
            check.translatesAutoresizingMaskIntoConstraints = false
            let label = UILabel()
            label.text = item.text
            label.font = BearyDynamicType.diaryBodyFont()
            label.adjustsFontForContentSizeCategory = true
            label.textColor = item.done ? BearyColors.gray : BearyColors.ink
            label.numberOfLines = 0
            label.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(check)
            row.addSubview(label)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
                check.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: BearySpace.md),
                check.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                check.widthAnchor.constraint(equalToConstant: 22),
                check.heightAnchor.constraint(equalToConstant: 22),
                label.leadingAnchor.constraint(equalTo: check.trailingAnchor, constant: BearySpace.sm),
                label.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -BearySpace.md),
                label.topAnchor.constraint(equalTo: row.topAnchor, constant: BearySpace.md),
                label.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -BearySpace.md),
            ])
            row.isAccessibilityElement = true
            row.accessibilityTraits = .button
            row.accessibilityLabel = item.text
            row.accessibilityValue = NSLocalizedString(
                item.done ? "today.focus.done" : "today.focus.not_done", comment: "")
            let itemId = item.id
            row.accessibilityCustomActions = [
                UIAccessibilityCustomAction(
                    name: NSLocalizedString("diary.delete", comment: "")) { [weak self] _ in
                    self?.deleteFocus(id: itemId)
                    return true
                },
            ]
            // 长按删除（读屏走自定义动作同去向）。
            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(focusRowLongPressed(_:)))
            row.addGestureRecognizer(longPress)
            focusStack.addArrangedSubview(row)
        }
        focusAddButton.isHidden = focusItems.count >= BearyTodayFocusStore.maxItems
    }

    private func renderPast(entry: Entry?, year: Int? = nil, failed: Bool) {
        pastEntry = entry
        pastErrorButton.isHidden = !failed
        guard let entry = entry, !failed else {
            pastCard.isHidden = true
            return
        }
        pastCard.isHidden = false
        if let createdAt = entry.createdAt {
            pastMetaLabel.text = BearyLocalizedDate.yearMonthDayString(
                from: Date(millisecondsSince1970: createdAt), timeZone: BearyLocalizedDate.gmt8)
        } else if let year = year {
            pastMetaLabel.text = String(format: NSLocalizedString("profile.year_label", comment: ""), year)
        }
        let title = (entry.title ?? "").trimmed
        pastTitleLabel.text = title
        pastTitleLabel.isHidden = title.isEmpty
        pastBodyLabel.text = (entry.content ?? "").trimmed
        pastBodyLabel.isHidden = pastBodyLabel.text?.isEmpty ?? true
        if let firstKey = entry.images?.first, !firstKey.isEmpty {
            pastThumbView.isHidden = false
            pastThumbView.bearySetImage(
                url: BearyImageURLs.imageURL(key: firstKey, thumb: true),
                placeholder: nil, downsampleToWidth: 72 * UIScreen.main.scale)
        } else {
            pastThumbView.isHidden = true
            pastThumbView.bearySetImage(url: nil)
        }
        pastCard.isAccessibilityElement = true
        pastCard.accessibilityTraits = .button
        pastCard.accessibilityLabel = String(
            format: NSLocalizedString("profile.this_day.accessibility_label", comment: ""),
            [pastMetaLabel.text ?? "", title, pastBodyLabel.text ?? ""]
                .filter { !$0.isEmpty }.joined(separator: "，"))
    }

    @objc private func pastCardTapped() {
        guard let entry = pastEntry else { return }
        onOpenEntry?(entry)
    }

    @objc private func pastRetryTapped() { reloadTodayEntry() }

    @objc private func focusRowTapped(_ sender: UIControl) {
        guard let id = sender.accessibilityIdentifier,
              let index = focusItems.firstIndex(where: { $0.id == id }) else { return }
        focusItems[index].done.toggle()
        BearyTodayFocusStore.saveToday(focusItems)
        renderFocus()
    }

    @objc private func focusRowLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
              let id = gesture.view?.accessibilityIdentifier else { return }
        deleteFocus(id: id)
    }

    private func deleteFocus(id: String) {
        focusItems.removeAll { $0.id == id }
        BearyTodayFocusStore.saveToday(focusItems)
        renderFocus()
    }

    @objc private func addFocusTapped() {
        guard focusItems.count < BearyTodayFocusStore.maxItems else { return }
        BearyInputSheet.show(
            from: self,
            title: NSLocalizedString("today.focus.add", comment: ""),
            message: "",
            placeholder: NSLocalizedString("today.focus.placeholder", comment: ""),
            initialText: nil,
            keyboardType: .default,
            autocapitalizationType: .sentences,
            emptyTextMessage: nil,
            onConfirm: { [weak self] raw in
                guard let self = self else { return }
                let text = raw.trimmed
                guard !text.isEmpty,
                      self.focusItems.count < BearyTodayFocusStore.maxItems else { return }
                self.focusItems.append(BearyTodayFocusStore.Item(
                    id: UUID().uuidString,
                    text: String(text.prefix(BearyTodayFocusStore.maxTextLength)),
                    done: false))
                BearyTodayFocusStore.saveToday(self.focusItems)
                self.renderFocus()
            })
    }
}
