import UIKit

// ===== 标签选择器底 sheet（2026-11-18 标签完整版）=====
// 写日记页功能栏 # 钮弹出：挑旧标签（我用过的，按篇数倒序）或输入新建；
// 多选，点确定回传选中列。走系统底部 sheet（UISheetPresentationController，
// 见 BearySystemSheet）。无叉叉关闭（弹窗规矩 2026-11-17：
// 关闭走抓手下滑／点外收起，不设取消钮）；点确定先关 sheet、关完再跑回调。
// 部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

enum BearyTagPicker {

    /// 标签归一化（与后端 normalizeEntryTags 同口径）：去空白、去开头的 #、
    /// 1–20 字；不合格回 nil（调用方 toast，不静默截断）。
    static func normalizeTag(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^#+", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 20 else { return nil }
        return t
    }

    /// 从 presenter 弹出标签选择器（presenter 已 present 另一弹窗时跳过，不叠弹）。
    /// - Parameters:
    ///   - selected: 已选中的标签列（原序保留，新选的追加在后）。
    ///   - onConfirm: 点确定时调一次，收到选中列（可能为空，即清掉全部标签）。
    static func show(from presenter: UIViewController, selected: [String], onConfirm: @escaping ([String]) -> Void) {
        guard presenter.presentedViewController == nil else { return }
        let sheet = BearyTagPickerViewController(selected: selected, onConfirm: onConfirm)
        BearySystemSheet.present(sheet, from: presenter)
    }
}

final class BearyTagPickerViewController: UIViewController, BearySystemSheetSizing {

    private let onConfirm: ([String]) -> Void

    /// 只解析一次：点确定即定局，防确定重复点按。
    private var resolved = false

    /// 按钮组底边约束：停靠键盘时由 BearySheetKeyboardAvoidance 按键盘顶升改常量。
    private var buttonStackBottomConstraint: NSLayoutConstraint?
    /// 停靠键盘顶升（只跟停靠键盘，浮动/分屏不动，见 BearySystemSheet）。
    private var keyboardAvoidance: BearySheetKeyboardAvoidance?

    /// 服务端回的历史标签（GET /beary/api/tags，按篇数倒序）。
    private var serverTags: [BearyTag] = []
    /// 本次新建、服务端历史里还没有的标签（最新在首位），以及进来时已选、
    /// 但服务端历史里没有的标签；回包／失败都不清掉，点行可取消选中。
    private var localTags: [BearyTag] = []
    /// 面板显示列：本地标签在前、服务端历史在后，按小写 key 去重合并；
    /// 拉取失败时保持原样，选择器仍可用（可新建），不弹失败态。
    private var myTags: [BearyTag] = []
    /// 已选标签（原序保留）；去重键为小写，用于新标签与旧标签比对。
    private var selectedTags: [String]
    private var selectedKeys: Set<String>

    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()
    private let titleLabel = UILabel()
    /// 已选计数：标题行右侧安静 mono 数字（如「已选 3」），0 个时隐藏；
    /// 计数不再嵌进「确定」按钮文案。
    private let selectedCountLabel = UILabel()
    private let newTagField = UITextField()
    private let addButton = BearyHit44Button(type: .system)
    /// 标签列表区容器：表与空态共用同一块高（表高 = 行数×44，至多 6 行；
    /// 空态 44），避免表与空态各绑内容底边互相顶死。
    private let tagsAreaView = UIView()
    private let tagsTableView = UITableView(frame: .zero, style: .plain)
    private let emptyStateView = BearyStateView()
    /// 历史标签拉取失败态：与「从没用过标签」空态分开，失败行可点重试，
    /// 不许静默装空。本地行还在时失败行排在列表下方（见 refreshTagList）。
    private var loadFailed = false
    private let loadRetryButton = BearyHit44Button(type: .system)
    private let buttonStack = UIStackView()
    private let confirmButton = BearyButton(style: .primaryPill(.ink))
    private var tagsAreaHeightConstraint: NSLayoutConstraint?

    /// 单行档最小高 44；大字号下按正文字高＋上下内边距长高不裁字。
    private static var rowHeight: CGFloat {
        max(BearySheetChrome.listRowMinHeight,
            ceil(BearyDynamicType.diaryBodyFont().lineHeight) + BearySheetChrome.listRowVerticalPadding * 2)
    }
    private static let maxVisibleRows = 6

    init(selected: [String], onConfirm: @escaping ([String]) -> Void) {
        self.selectedTags = selected
        self.selectedKeys = Set(selected.map { $0.lowercased() })
        self.onConfirm = onConfirm
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearySheetChrome.applyTopCorners(to: view)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = NSLocalizedString("collections.tags", comment: "")
        BearySheetChrome.configureTitle(titleLabel)
        titleLabel.numberOfLines = 0
        scrollContentView.addSubview(titleLabel)

        selectedCountLabel.translatesAutoresizingMaskIntoConstraints = false
        selectedCountLabel.font = BearyDynamicType.numberFont()
        selectedCountLabel.textColor = BearyColors.gray
        selectedCountLabel.textAlignment = .right
        selectedCountLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        selectedCountLabel.isHidden = true
        scrollContentView.addSubview(selectedCountLabel)

        // 审查批3-32：走字段工厂（16 scaled 与原 fieldFont 同值，占位灰同口径）。
        BearyFormField.configure(
            newTagField,
            placeholder: NSLocalizedString("tag.input_placeholder", comment: ""),
            autocapitalizationType: .none,
            returnKeyType: .done,
            delegate: self)
        let fieldContainer = BearyInputContainer(content: newTagField)
        fieldContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        scrollContentView.addSubview(fieldContainer)

        addButton.translatesAutoresizingMaskIntoConstraints = false
        addButton.setTitle(NSLocalizedString("tag_picker.add", comment: ""), for: .normal)
        addButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15, weight: .semibold)) // beary-lint: allow（标签添加钮 15 semibold 定档走 scaledFont 缩放）
        addButton.titleLabel?.adjustsFontForContentSizeCategory = true
        addButton.setTitleColor(BearyColors.ink, for: .normal)
        addButton.addTarget(self, action: #selector(addTapped), for: .touchUpInside)
        addButton.bearyAddPressFeedback()
        scrollContentView.addSubview(addButton)

        tagsAreaView.translatesAutoresizingMaskIntoConstraints = false
        scrollContentView.addSubview(tagsAreaView)

        tagsTableView.translatesAutoresizingMaskIntoConstraints = false
        tagsTableView.dataSource = self
        tagsTableView.delegate = self
        tagsTableView.rowHeight = Self.rowHeight
        tagsTableView.separatorStyle = .none
        tagsTableView.backgroundColor = .clear
        tagsTableView.isScrollEnabled = false
        // 篇数写在 detailTextLabel：必须用 subtitle 样式 cell，
        // default 样式 detailTextLabel 恒 nil、篇数永不显示。
        tagsTableView.register(BearyTagPickerCell.self, forCellReuseIdentifier: "BearyTagPickerCell")
        tagsAreaView.addSubview(tagsTableView)

        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.configure(
            kind: .empty,
            title: NSLocalizedString("tag_picker.empty.no_used_tags", comment: ""),
            subtitle: nil,
            iconName: "icon_tag",
            actionTitle: nil
        )
        tagsAreaView.addSubview(emptyStateView)

        BearyButton.configureRetryInline(loadRetryButton,
                                         title: NSLocalizedString("profile.modules.load_failed_retry", comment: ""),
                                         font: BearyDynamicType.secondaryFont(),
                                         color: BearyColors.gray,
                                         alignment: .leading)
        loadRetryButton.isHidden = true
        loadRetryButton.addTarget(self, action: #selector(loadRetryTapped), for: .touchUpInside)
        loadRetryButton.bearyAddPressFeedback()
        tagsAreaView.addSubview(loadRetryButton)

        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .vertical
        buttonStack.spacing = BearySpace.sm
        confirmButton.translatesAutoresizingMaskIntoConstraints = false
        confirmButton.setTitle(NSLocalizedString("tag_picker.confirm", comment: ""), for: .normal)
        confirmButton.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)
        confirmButton.bearyAddPressFeedback()
        buttonStack.addArrangedSubview(confirmButton)
        // Li 2026-11-23 定（第三批第 49 题）：底部弹窗不留最底部「取消」钮，
        // 只留确定钮；关闭走抓手／点外。
        view.addSubview(buttonStack)

        let tagsAreaHeight = tagsAreaView.heightAnchor.constraint(equalToConstant: Self.rowHeight)
        tagsAreaHeightConstraint = tagsAreaHeight
        let scrollBottom = scrollView.bottomAnchor.constraint(equalTo: buttonStack.topAnchor)
        scrollBottom.priority = UILayoutPriority(rawValue: 999)
        SheetScrollPin.pin(scrollView: scrollView, contentView: scrollContentView, in: view, bottom: scrollBottom)
        // 按钮组底边：贴安全区底边 -10（列表 sheet 底留白）；停靠键盘时由 keyboardAvoidance 按键盘顶升改常量。
        let buttonBottom = buttonStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySheetChrome.listBottomPadding)
        buttonStackBottomConstraint = buttonBottom
        NSLayoutConstraint.activate([
            // 顶部留白与旧抓手区等高（列表顶留白 6＋抓手高 4＋标题间距 16）：系统抓手占顶区，标题位置不动。
            titleLabel.topAnchor.constraint(equalTo: scrollContentView.topAnchor, constant: BearySheetChrome.titleTopInset),
            titleLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
            // 标题不压已选数：右界让到已选数左侧 8pt。
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: selectedCountLabel.leadingAnchor, constant: -8),
            selectedCountLabel.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            selectedCountLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            // 展示审计 G5-13：标题下教学行已删，输入框直接锚标题下方；
            // 限额（每个最多 20 字）只在超限时 toast（见 addTapped）；每篇标签数不限
            //（2026-12-08 Li 定去掉每篇最多 10 个的上限）。
            // 空态行「还没有用过的标签，在上方输入新建」保留。
            fieldContainer.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 16),
            fieldContainer.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
            fieldContainer.trailingAnchor.constraint(equalTo: addButton.leadingAnchor, constant: -8),
            fieldContainer.bottomAnchor.constraint(equalTo: tagsAreaView.topAnchor, constant: -16),

            addButton.centerYAnchor.constraint(equalTo: fieldContainer.centerYAnchor),
            addButton.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            addButton.widthAnchor.constraint(equalToConstant: 44),

            tagsAreaView.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
            tagsAreaView.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            tagsAreaView.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor, constant: -16),
            tagsAreaHeight,

            tagsTableView.topAnchor.constraint(equalTo: tagsAreaView.topAnchor),
            tagsTableView.bottomAnchor.constraint(equalTo: tagsAreaView.bottomAnchor),
            tagsTableView.leadingAnchor.constraint(equalTo: tagsAreaView.leadingAnchor),
            tagsTableView.trailingAnchor.constraint(equalTo: tagsAreaView.trailingAnchor),

            emptyStateView.centerXAnchor.constraint(equalTo: tagsAreaView.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: tagsAreaView.centerYAnchor),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: tagsAreaView.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: tagsAreaView.trailingAnchor),

            loadRetryButton.leadingAnchor.constraint(equalTo: tagsAreaView.leadingAnchor),
            loadRetryButton.trailingAnchor.constraint(equalTo: tagsAreaView.trailingAnchor),
            loadRetryButton.bottomAnchor.constraint(equalTo: tagsAreaView.bottomAnchor),
            loadRetryButton.heightAnchor.constraint(equalToConstant: Self.rowHeight),

            buttonStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            buttonStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            buttonBottom,
        ])

        refreshSelectedCount()
        // 空态初始可见，区高须一开始就按空态排：此前只在回包后
        // refreshTagList，加载期间区高停在初始一行 44，空态（图标
        // 56＋间距＋标题）居中溢出、上沿压住输入框底边黏在一起
        // （2026-12-14 Li 真机）。先按当前空列排一次，回包再刷新。
        refreshTagList()
        loadMyTags()

        // 停靠键盘顶升按钮组（只跟停靠键盘，浮动/分屏不动；顶升量＝键盘盖住安全区底边的部分）。
        keyboardAvoidance = BearySheetKeyboardAvoidance(view: view) { [weak self] keyboardTop in
            guard let self = self else { return }
            let lift: CGFloat
            if let top = keyboardTop {
                lift = max(0, self.view.bounds.maxY - self.view.safeAreaInsets.bottom - top)
            } else {
                lift = 0
            }
            self.buttonStackBottomConstraint?.constant = -BearySheetChrome.listBottomPadding - lift
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高（与 BearyInputSheet 同款公式：
    /// 滚动内容高＋按钮组高＋底边 10＋安全区底边；系统 sheet 封顶 88%）。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = view.bounds.width > 0 ? view.bounds.width : bearyFallbackWidth(for: view)
        let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        let contentHeight = scrollContentView.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        let buttonsHeight = buttonStack.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        let height = ceil(contentHeight) + ceil(buttonsHeight) + BearySheetChrome.listBottomPadding
            + BearySystemSheet.bottomSafeAreaInset(safeBottom: view.safeAreaInsets.bottom, extraBottomInset: extraBottomInset)
        BearySystemSheet.applyPreferredContentSize(CGSize(width: width, height: height), for: self)
    }

    private func loadMyTags() {
        // 本地先行（批2 C）：本地可见篇（滤暗格/上锁，标签名不
        // 泄露）聚合标签+计数先出；本地存档完整时不打服务器
        // （本地化第四批），不完整才后台合并补齐旧篇标签；
        // 断网保留本地列不亮失败。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // 单次全量读：原先 loadAllEntries 判完整 + visibleLocalEntries
            // 聚合各全量解码一遍全部日文件，打开标签页白等一倍。
            let localSnapshot = BearyDiaryBookStore.visibleLocalEntriesWithCompleteness(
                accountId: SessionManager.localAccountId)
            let localComplete = localSnapshot.complete
            var counts: [String: (tag: String, count: Int)] = [:]
            for entry in localSnapshot.entries {
                for tag in entry.tags ?? [] where !tag.isEmpty {
                    let key = tag.lowercased()
                    counts[key] = (counts[key]?.tag ?? tag, (counts[key]?.count ?? 0) + 1)
                }
            }
            let local = counts.values
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag < $1.tag }
                .map { BearyTag(tag: $0.tag, count: $0.count) }
            DispatchQueue.main.async {
                guard let self = self else { return }
                for item in local where !self.serverTags.contains(where: { $0.tag.lowercased() == item.tag.lowercased() })
                    && !self.localTags.contains(where: { $0.tag.lowercased() == item.tag.lowercased() }) {
                    self.localTags.append(item)
                }
                self.rebuildMyTags()
                self.refreshTagList()
                // 本地完整：标签以本地聚合为准，不发服务器请求。
                // 路线门（16 主要1）：游客无完整性标记此前必打
                // 服务器；现行非云路恒拦，本地聚合即终态。
                guard !localComplete,
                      let uid = SessionManager.shared.currentUser?.id,
                      BearySyncRouter.allowsBearyServerSync(accountId: uid)
                else { return }
                self.fetchServerTags()
            }
        }
    }

    private func fetchServerTags() {
        BearyAPI.shared.fetchMyTags { [weak self] result in
            guard let self = self else { return }
            // 回包跑在 NSURLSession delegate 队列（后台线程）：直接碰 UI
            // 会在 systemLayoutSizeFitting 里触发 _AssertAutoLayoutOnAllowedThreadsOnly
            // 抛异常闪退（134 真机实证），先切回主线程再做事。
            DispatchQueue.main.async {
                switch result {
                case .success(let tags):
                    self.loadFailed = false
                    self.serverTags = tags
                    // 服务端已有的本地行不再单存（服务端行带篇数）；服务端没有的
                    // 已选标签补进本地行，面板里有行可点才能取消选中。
                    self.localTags.removeAll { local in
                        tags.contains { $0.tag.lowercased() == local.tag.lowercased() }
                    }
                    for tag in self.selectedTags {
                        let key = tag.lowercased()
                        guard !tags.contains(where: { $0.tag.lowercased() == key }),
                              !self.localTags.contains(where: { $0.tag.lowercased() == key }) else { continue }
                        self.localTags.append(BearyTag(tag: tag, count: nil))
                    }
                    self.rebuildMyTags()
                case .failure:
                    // 失败保留本地行；本地聚合已有行时不亮失败重试行
                    // （批2 C），全空才亮、与「从没用过标签」空态分开。
                    self.loadFailed = self.myTags.isEmpty && self.localTags.isEmpty
                }
                self.refreshTagList()
            }
        }
    }

    /// 本地标签在前、服务端历史在后，按小写 key 去重合并成显示列。
    private func rebuildMyTags() {
        var merged = localTags
        for tag in serverTags where !merged.contains(where: { $0.tag.lowercased() == tag.tag.lowercased() }) {
            merged.append(tag)
        }
        myTags = merged
    }

    private func refreshTagList() {
        tagsTableView.reloadData()
        let count = myTags.count
        // 失败时空态文案让位给重试行；有本地行时重试行排在列表下方多占一行。
        emptyStateView.isHidden = count != 0 || loadFailed
        BearyMotion.setHidden(!loadFailed, on: loadRetryButton)
        BearyMotion.setHidden(count == 0, on: tagsTableView)
        tagsTableView.isScrollEnabled = count > Self.maxVisibleRows
        if count == 0 && !loadFailed {
            // 空态 StateView（图标＋标题）比一行高，区高单独放；
            // 大字号标题变高/换行时按空态实际 fitting 高放，免居中
            // 溢出再压输入框。116 为默认字号下空态高＋上下留白。
            let areaWidth = tagsAreaView.bounds.width > 0
                ? tagsAreaView.bounds.width
                : max(bearyFallbackWidth(for: view) - BearySpace.xxxl, 0)
            let emptyHeight = emptyStateView.systemLayoutSizeFitting(
                CGSize(width: areaWidth, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
            tagsAreaHeightConstraint?.constant = max(116, ceil(emptyHeight) + BearySpace.lg)
        } else {
            let listRows = count == 0 ? 1 : min(count, Self.maxVisibleRows)
            tagsAreaHeightConstraint?.constant = CGFloat(listRows + (loadFailed && count != 0 ? 1 : 0)) * Self.rowHeight
        }
        updatePreferredContentSize()
    }

    @objc private func loadRetryTapped() {
        loadFailed = false
        refreshTagList()
        loadMyTags()
    }

    /// 已选计数刷新：按钮文案恒为「确定」（viewDidLoad 已设），计数只显在标题行。
    private func refreshSelectedCount() {
        let count = selectedTags.count
        BearyMotion.setHidden(count == 0, on: selectedCountLabel)
        if count > 0 {
            BearyLabelFade.setText(String(format: NSLocalizedString("tag_picker.selected_count", comment: ""), count), on: selectedCountLabel, duration: BearyMotion.micro)
        }
    }

    private func toggleTag(_ tag: String) {
        let key = tag.lowercased()
        if selectedKeys.contains(key) {
            selectedKeys.remove(key)
            selectedTags.removeAll { $0.lowercased() == key }
        } else {
            selectedKeys.insert(key)
            selectedTags.append(tag)
        }
        refreshSelectedCount()
        BearyMotion.crossfade(tagsTableView) { self.tagsTableView.reloadData() }
    }

    @objc private func addTapped() {
        // 空输入点添加静默无事（polish-p4-22）：没写字不是超长，不误报。
        let trimmed = (newTagField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let tag = BearyTagPicker.normalizeTag(trimmed) else {
            BearyToast.show(in: view, message: NSLocalizedString("tag_picker.max_length", comment: ""))
            return
        }
        let key = tag.lowercased()
        // 标签免费最多 10 个（2026-12-11 Li 定）：只拦新建第 11 个，
        // 已有标签照常选/取消，存量超额不删。计数口径（阶段3对表第6项）：
        // 本地全量日记标签并集 ∪ 服务端历史 ∪ 本次会话新建/已选——
        // 游客无服务端历史、本地未同步/只留本机篇的标签、服务端回包前
        // 新建的标签都计入，不给绕过；本地计数先行判定，不等回包、不转圈。
        // 本地全量走 BearyDiaryBookStore.localEntries（现成数据源，含暗格/
        // 上锁篇——只数个数、不露标签名）；不用 tagStats 的可见口径，
        // 那会把暗格/上锁篇的标签漏出计数。
        if !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
            var knownKeys = Set<String>()
            for entry in BearyDiaryBookStore.localEntries(accountId: accountId) {
                for entryTag in entry.tags ?? [] {
                    let entryKey = entryTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !entryKey.isEmpty { knownKeys.insert(entryKey) }
                }
            }
            for known in myTags { knownKeys.insert(known.tag.lowercased()) }
            knownKeys.formUnion(selectedKeys)
            if !knownKeys.contains(key), knownKeys.count >= BearyPlusGate.freeTagLimit {
                BearyPlusGate.presentPlusPage(from: self)
                return
            }
        }
        if !selectedKeys.contains(key) {
            selectedKeys.insert(key)
            selectedTags.append(tag)
        }
        // 新标签进本地列首位（即使服务端还没它，也能立即看到选中态）；
        // 服务端已有、本地没有的不重复插行。回包只刷新服务端列，不动本地列。
        if !serverTags.contains(where: { $0.tag.lowercased() == key })
            && !localTags.contains(where: { $0.tag.lowercased() == key }) {
            localTags.insert(BearyTag(tag: tag, count: nil), at: 0)
        }
        rebuildMyTags()
        newTagField.text = nil
        // 连续加标签不收键盘（加完直接打下一个；点确定才收）。
        refreshSelectedCount()
        refreshTagList()
    }

    @objc private func confirmTapped() {
        guard !resolved else { return }
        resolved = true
        let tags = selectedTags
        let handler = onConfirm
        dismiss(animated: BearyMotion.animated(true)) {
            handler(tags)
        }
    }
}

extension BearyTagPickerViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        myTags.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "BearyTagPickerCell", for: indexPath)
        let item = myTags[indexPath.row]
        cell.textLabel?.text = "#" + item.tag
        cell.textLabel?.font = BearyDynamicType.diaryBodyFont()
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.textLabel?.textColor = BearyColors.ink
        if let count = item.count {
            cell.detailTextLabel?.text = NSString.localizedStringWithFormat(NSLocalizedString("tag_picker.count", comment: "") as NSString, count) as String
            cell.detailTextLabel?.font = BearyDynamicType.secondaryFont()
            cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
            cell.detailTextLabel?.textColor = BearyColors.gray
        } else {
            cell.detailTextLabel?.text = nil
        }
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        let isSelected = selectedKeys.contains(item.tag.lowercased())
        if isSelected {
            let check = UIImageView(image: BearyIconImages.image(named: "icon_check", pointSize: 16))
            check.tintColor = BearyColors.ink
            cell.accessoryView = check
        } else {
            cell.accessoryView = nil
        }
        // 选中态除对勾外补 .selected trait（polish-p4-22），读屏不只靠文案。
        cell.accessibilityTraits = isSelected ? [.button, .selected] : .button
        let baseLabel = item.count.map {
            String(format: NSLocalizedString("state.combined.accessibility_label_format", comment: ""), "#" + item.tag, NSString.localizedStringWithFormat(NSLocalizedString("books.count", comment: "") as NSString, $0) as String)
        } ?? "#" + item.tag
        cell.accessibilityLabel = String(format: NSLocalizedString("state.combined.accessibility_label_format", comment: ""), baseLabel, NSLocalizedString(isSelected ? "tag_picker.selected" : "tag_picker.unselected", comment: ""))
        return cell
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        guard indexPath.row < myTags.count else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        toggleTag(myTags[indexPath.row].tag)
    }
}

extension BearyTagPickerViewController: UITextFieldDelegate {

    /// 键盘 Return（.done）走添加同款路径。
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        addTapped()
        return false
    }
}

/// 标签选择器行：subtitle 样式才有 detailTextLabel 显篇数。
private final class BearyTagPickerCell: UITableViewCell {
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: .subtitle, reuseIdentifier: reuseIdentifier)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
