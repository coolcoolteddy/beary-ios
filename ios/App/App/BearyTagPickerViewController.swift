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
        raw.normalizedTag
    }

    /// 从 presenter 弹出标签选择器（presenter 已 present 另一弹窗时跳过，不叠弹）。
    /// - Parameters:
    ///   - selected: 已选中的标签列（原序保留，新选的追加在后）。
    ///   - onConfirm: 点确定时调一次，收到选中列（可能为空，即清掉全部标签）。
    static func show(from presenter: UIViewController, selected: [String], suggestion: String? = nil,
                     admission: @escaping () -> Bool = { true }, onConfirm: @escaping ([String]) -> Void) {
        guard presenter.presentedViewController == nil else { return }
        let sheet = BearyTagPickerViewController(selected: selected, suggestion: suggestion, onConfirm: onConfirm)
        sheet.admission = admission
        BearySystemSheet.present(sheet, from: presenter)
    }
}

final class BearyTagPickerViewController: UIViewController, BearySystemSheetSizing {

    fileprivate var admission: () -> Bool = { true }
    fileprivate let suggestion: String?
    private let initialKeys: Set<String>
    private var stagedKeys = Set<String>()
    private var childParent: String?
    private var formGeneration = 0
    private let childForm = UIStackView()
    private let parentLabel = UILabel()
    private let childField = UITextField()
    private let pathPreview = UILabel()
    private let lengthLabel = UILabel()
    private var listBottom: NSLayoutConstraint?
    private var formBottom: NSLayoutConstraint?
    private let onConfirm: ([String]) -> Void
    private let originOwner = BearyBookmarkStore.currentOwner()
    private let originClear = BearyLocalClearDurableState.captureLocalMutation()
    private var originCurrent: Bool {
        admission() && originOwner == BearyBookmarkStore.currentOwner()
            && BearyLocalClearDurableState.acceptsLocalMutation(originClear)
    }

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
    private struct DisplayRow {
        let item: BearyTag
        let title: String
        let isChild: Bool
        let hasChildren: Bool
        var childCount = 0
        var isAdd = false
    }
    private var verifiedLocalKeys = Set<String>()
    private var localTagProof: BearyEntrySyncStore.RowSnapshot?
    private var localTagGeneration = 0
    private var localTagLoading = false
    private var creationQuota: BearyTagPath.CreationQuota?
    private var quotaSourceReady = false

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func retireLocalTagNames() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.retireLocalTagNames() }
            return
        }
        let invalidateSelection = childParent != nil || suggestion != nil || !selectedKeys.isSubset(of: initialKeys)
        if childParent != nil, suggestion == nil { closeChildForm() }
        stagedKeys.formIntersection(selectedKeys)
        localTagGeneration += 1
        localTagLoading = false
        localTagProof = nil
        creationQuota = nil
        quotaSourceReady = false
        verifiedLocalKeys.removeAll()
        serverTags.removeAll()
        // Keep this sheet's explicit choices and input, not retired history.
        localTags = selectedTags.map { BearyTag(tag: $0, count: nil) }
        rebuildMyTags()
        if invalidateSelection || !originCurrent {
            resolved = true
            // This sheet no longer belongs to the active editor/account.
            displayRows.removeAll()
            tagsTableView.reloadData()
            newTagField.text = nil
            childField.text = nil
            parentLabel.text = nil
            pathPreview.text = nil
            dismiss(animated: false)
            return
        }
        expandedParents.removeAll()
        loadFailed = false
        refreshTagList()
        if viewIfLoaded?.window != nil { loadMyTags() }
    }

    private var expandedParents = Set<String>()
    private var displayRows: [DisplayRow] = []

    private func rebuildDisplayRows() {
        let items = myTags
        let allowed = verifiedLocalKeys.union(selectedKeys).union(stagedKeys)
        var children: [String: [BearyTag]] = [:]
        var parents: [String: String] = [:]
        var byKey: [String: BearyTag] = [:]
        for item in items {
            let key = BearyTagPath.key(item.tag)
            byKey[key] = byKey[key] ?? item
            if allowed.contains(key), let path = BearyTagPath.components(item.tag) {
                let parent = BearyTagPath.key(path.parent)
                parents[parent] = parents[parent] ?? path.parent
                children[parent, default: []].append(item)
            }
        }
        var rows: [DisplayRow] = []
        var inserted = Set<String>()
        for item in items {
            let key = BearyTagPath.key(item.tag)
            let parent = allowed.contains(key) ? BearyTagPath.components(item.tag).map { BearyTagPath.key($0.parent) } : nil
            let root = parent ?? key
            guard inserted.insert(root).inserted else { continue }
            let rootItem = byKey[root] ?? BearyTag(tag: parents[root] ?? item.tag, count: nil)
            let nested = children[root] ?? []
            let canAdd = suggestion == nil && BearyTagPath.acceptsParent(rootItem.tag)
                && (allowed.contains(root) || !nested.isEmpty)
            rows.append(DisplayRow(item: rootItem, title: rootItem.tag, isChild: false,
                                   hasChildren: canAdd || !nested.isEmpty, childCount: nested.count))
            if expandedParents.contains(root) {
                for child in nested {
                    rows.append(DisplayRow(item: child, title: BearyTagPath.components(child.tag)?.child ?? child.tag,
                                           isChild: true, hasChildren: false))
                }
                if canAdd {
                    rows.append(DisplayRow(item: rootItem, title: NSLocalizedString("tag.add_child", comment: ""),
                                           isChild: false, hasChildren: false, isAdd: true))
                }
            }
        }
        displayRows = rows
    }

    private func toggleChildren(_ tag: String) {
        guard originCurrent, !resolved, childParent == nil else { return }
        if localTagProof != nil, localTagProof?.current() != true {
            retireLocalTagNames()
            return
        }
        let key = BearyTagPath.key(tag)
        if !expandedParents.insert(key).inserted { expandedParents.remove(key) }
        refreshTagList()
    }

    /// 已选标签（原序保留）；去重键为小写，用于新标签与旧标签比对。
    private var selectedTags: [String]
    private var selectedKeys: Set<String>

    private let heightCache = BearySystemSheet.HeightCache()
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

    init(selected: [String], suggestion: String? = nil, onConfirm: @escaping ([String]) -> Void) {
        self.suggestion = suggestion
        initialKeys = Set(selected.map(BearyTagPath.key))
        self.selectedTags = selected
        self.selectedKeys = Set(selected.map { $0.lowercased() })
        self.localTags = selected.map { BearyTag(tag: $0, count: nil) }
        self.expandedParents = Set(selected.compactMap { BearyTagPath.components($0).map { BearyTagPath.key($0.parent) } })
        self.onConfirm = onConfirm
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        rebuildMyTags()
        for name in [Notification.Name.bearyUserDidChange, BearyAPI.authEpochDidChange, // local-first: allow local scope invalidation
                     BearyLocalClearDurableState.didBeginNotification, .bearyPeoplePrivacySourcesDidChange,
                     .bearyLocalEntriesDidChange, .bearyLocalDataDidClear] {
            NotificationCenter.default.addObserver(self, selector: #selector(retireLocalTagNames), name: name, object: nil)
        }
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
            accessibilityLabel: NSLocalizedString("tag.new", comment: ""),
            autocapitalizationType: .none,
            returnKeyType: .done,
            clearButtonMode: .whileEditing,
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
        let usedLabel = UILabel()
        usedLabel.translatesAutoresizingMaskIntoConstraints = false
        usedLabel.font = BearyDynamicType.secondaryFont()
        usedLabel.adjustsFontForContentSizeCategory = true
        usedLabel.textColor = BearyColors.gray
        usedLabel.text = NSLocalizedString("tag.used", comment: "")
        scrollContentView.addSubview(usedLabel)

        tagsTableView.translatesAutoresizingMaskIntoConstraints = false
        tagsTableView.dataSource = self
        tagsTableView.keyboardDismissMode = .interactive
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
        confirmButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight).bearyPriority998().isActive = true
        confirmButton.setTitle(NSLocalizedString("tag_picker.confirm", comment: ""), for: .normal)
        confirmButton.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)
        confirmButton.bearyAddPressFeedback()
        buttonStack.addArrangedSubview(confirmButton)
        // Li 2026-11-23 定（第三批第 49 题）：底部弹窗不留最底部「取消」钮，
        // 只留确定钮；关闭走抓手／点外。
        view.addSubview(buttonStack)

        listBottom = tagsAreaView.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor, constant: -16)
        listBottom?.isActive = true
        configureChildForm()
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
            usedLabel.topAnchor.constraint(equalTo: fieldContainer.bottomAnchor, constant: 12),
            usedLabel.leadingAnchor.constraint(equalTo: fieldContainer.leadingAnchor),
            tagsAreaView.topAnchor.constraint(equalTo: usedLabel.bottomAnchor, constant: 4),

            addButton.centerYAnchor.constraint(equalTo: fieldContainer.centerYAnchor),
            addButton.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            addButton.widthAnchor.constraint(equalToConstant: 44),

            tagsAreaView.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
            tagsAreaView.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            addButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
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
        if suggestion != nil {
            newTagField.isEnabled = false
            childField.isEnabled = false
            tagsTableView.allowsSelection = false
            confirmButton.isEnabled = false
        }
        if let suggestion, let path = BearyTagPath.components(suggestion) {
            addButton.isEnabled = false
            showChildForm(parent: path.parent, input: path.child)
        } else if let suggestion {
            newTagField.text = suggestion
        }
        loadMyTags()

        // 停靠键盘顶升按钮组（只跟停靠键盘，浮动/分屏不动；顶升量＝键盘盖住安全区底边的部分）。
        keyboardAvoidance = BearySheetKeyboardAvoidance(view: view) { [weak self] _, lift in
            guard let self = self else { return }
            self.buttonStackBottomConstraint?.constant = -BearySheetChrome.listBottomPadding - lift
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高（与 BearyInputSheet 同款公式：
    /// 滚动内容高＋按钮组高＋底边 listBottomPadding＋安全区底边；封顶 88%）。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        BearySystemSheet.applyCachedFittingContentSize(
            for: self, cache: heightCache,
            contentKey: UIFont.preferredFont(forTextStyle: .body).pointSize * 100000 + CGFloat(displayRows.count * 100 + selectedKeys.count) + (loadFailed ? 0.5 : 0) + (childParent == nil ? 0 : 0.25),
            segments: [BearySystemSheet.FittingSegment(scrollContentView), BearySystemSheet.FittingSegment(buttonStack)],
            bottomPadding: BearySheetChrome.listBottomPadding,
            extraBottomInset: extraBottomInset
        )
    }

    private func loadMyTags() {
        // 本地先行（批2 C）：本地可见篇（滤暗格/上锁，标签名不
        // 泄露）聚合标签+计数先出；本地存档完整时不打服务器
        // （本地化第四批），不完整才后台合并补齐旧篇标签；
        // 断网保留本地列不亮失败。
        guard originCurrent, !localTagLoading else { return }
        creationQuota = nil
        quotaSourceReady = false
        let initial = initialKeys
        let owner = originOwner
        guard let clear = BearyLocalClearDurableState.captureLocalMutation(),
              let proof = BearyEntrySyncStore.RowSnapshot.capture() else {
            if childParent != nil { closeChildForm() }
            loadFailed = true
            refreshTagList()
            return
        }
        localTagGeneration += 1
        let generation = localTagGeneration
        localTagLoading = true
        if childParent != nil { formGeneration = generation }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // 单次全量读：原先 loadAllEntries 判完整 + visibleLocalEntries
            // 聚合各全量解码一遍全部日文件，打开标签页白等一倍。
            let localSnapshot = BearyTagStats.strictProjection(accountId: owner.accountId, proof: proof, quotaKeys: initial)
            let localComplete = localSnapshot?.complete == true
            var counts: [String: (tag: String, count: Int)] = [:]
            for entry in localSnapshot?.entries ?? [] {
                var seen = Set<String>()
                for tag in entry.tags ?? [] where !tag.isEmpty {
                    let key = BearyTagPath.key(tag)
                    guard seen.insert(key).inserted else { continue }
                    counts[key] = (counts[key]?.tag ?? tag, (counts[key]?.count ?? 0) + 1)
                }
            }
            let local = counts.values
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag < $1.tag }
                .map { BearyTag(tag: $0.tag, count: $0.count) }
            DispatchQueue.main.async {
                guard let self, !self.resolved, generation == self.localTagGeneration else { return }
                self.localTagLoading = false
                guard self.originCurrent, BearyBookmarkStore.currentOwner() == owner,
                      BearyLocalClearDurableState.acceptsLocalMutation(clear), proof.current() else {
                    self.retireLocalTagNames()
                    return
                }
                guard let quota = localSnapshot?.quota else {
                    self.localTagProof = nil
                    if self.childParent != nil { self.closeChildForm() }
                    self.loadFailed = true
                    self.refreshTagList()
                    return
                }
                self.localTagProof = proof
                self.creationQuota = quota
                if !localComplete, let uid = SessionManager.shared.currentUser?.id {
                    self.quotaSourceReady = !BearySyncRouter.allowsBearyServerSync(accountId: uid)
                } else {
                    self.quotaSourceReady = true
                }
                self.refreshChildPreview()
                self.loadFailed = false
                let oldVerified = self.verifiedLocalKeys
                self.verifiedLocalKeys = Set(local.map { BearyTagPath.key($0.tag) })
                self.localTags.removeAll {
                    let key = BearyTagPath.key($0.tag)
                    return oldVerified.contains(key) && !self.verifiedLocalKeys.contains(key)
                        && !self.selectedKeys.contains(key)
                }
                for item in local where !self.serverTags.contains(where: { $0.tag.lowercased() == item.tag.lowercased() })
                    && !self.localTags.contains(where: { $0.tag.lowercased() == item.tag.lowercased() }) {
                    self.localTags.append(item)
                }
                self.rebuildMyTags()
                self.refreshTagList()
                // 本地完整：标签以本地聚合为准，不发服务器请求。
                // 路线门（16 主要1）：游客无完整性标记此前必打
                // 服务器；现行非云路恒拦，本地聚合即终态。
                guard !self.quotaSourceReady else { return }
                self.fetchServerTags()
            }
        }
    }

    private func fetchServerTags() {
        guard originCurrent, localTagProof?.current() == true else { return }
        let generation = localTagGeneration
        BearyAPI.shared.fetchMyTags { [weak self] result in
            guard let self = self else { return }
            // 回包跑在 NSURLSession delegate 队列（后台线程）：直接碰 UI
            // 会在 systemLayoutSizeFitting 里触发 _AssertAutoLayoutOnAllowedThreadsOnly
            // 抛异常闪退（134 真机实证），先切回主线程再做事。
            DispatchQueue.main.async {
                guard self.originCurrent, self.localTagGeneration == generation,
                      self.localTagProof?.current() == true else { return }
                switch result {
                case .success(let tags):
                    self.loadFailed = false
                    self.serverTags = tags
                    self.quotaSourceReady = true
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
                    // Keep admitted rows and allow retry when the quota source is incomplete.
                    self.loadFailed = true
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
        for name in selectedTags where !merged.contains(where: { BearyTagPath.key($0.tag) == BearyTagPath.key(name) }) {
            merged.append(BearyTag(tag: name, count: nil))
        }
        myTags = merged
    }

    private func refreshTagList() {
        rebuildDisplayRows()
        tagsTableView.reloadData()
        let count = displayRows.count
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

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard originCurrent else { dismiss(animated: false); return }
        if childParent != nil, suggestion == nil { childField.becomeFirstResponder() }
    }

    private func configureChildForm() {
        let title = UILabel()
        title.font = UIFont.preferredFont(forTextStyle: .headline)
        title.textColor = BearyColors.ink
        title.adjustsFontForContentSizeCategory = true
        title.text = NSLocalizedString("tag.add_child", comment: "")
        title.numberOfLines = 0
        title.textAlignment = .center
        let back = BearyHit44Button(type: .system)
        let cancel = BearyHit44Button(type: .system)
        back.setTitle("← " + NSLocalizedString("collections.tags", comment: ""), for: .normal)
        cancel.setTitle(NSLocalizedString("common.cancel", comment: ""), for: .normal)
        for button in [back, cancel] {
            button.setTitleColor(BearyColors.gray, for: .normal)
            button.titleLabel?.font = BearyDynamicType.secondaryFont()
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight).isActive = true
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.addAction(UIAction { [weak self] _ in self?.closeChildForm() }, for: .touchUpInside)
        }
        back.contentHorizontalAlignment = .leading
        cancel.contentHorizontalAlignment = .trailing
        let header = UIStackView(arrangedSubviews: [back, title, cancel])
        back.widthAnchor.constraint(equalTo: cancel.widthAnchor).isActive = true
        let parentCaption = UILabel()
        let childCaption = UILabel()
        parentCaption.text = NSLocalizedString("tag.parent", comment: "")
        childCaption.text = NSLocalizedString("tag.child", comment: "")
        for label in [parentCaption, childCaption, pathPreview, lengthLabel, parentLabel] {
            label.font = BearyDynamicType.secondaryFont()
            label.adjustsFontForContentSizeCategory = true
            label.textColor = BearyColors.gray
        }
        parentLabel.font = UIFont.preferredFont(forTextStyle: .headline)
        parentLabel.textColor = BearyColors.ink
        parentLabel.numberOfLines = 0
        lengthLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        pathPreview.lineBreakMode = .byTruncatingMiddle
        let preview = UIStackView(arrangedSubviews: [pathPreview, lengthLabel])
        preview.spacing = BearySpace.sm
        BearyFormField.configure(childField, placeholder: childCaption.text ?? "",
                                 accessibilityLabel: childCaption.text,
                                 autocapitalizationType: .none, returnKeyType: .done,
                                 clearButtonMode: .whileEditing, delegate: self)
        childField.addTarget(self, action: #selector(refreshChildPreview), for: .editingChanged)
        let field = BearyInputContainer(content: childField)
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyInputMetrics.standardHeight).isActive = true
        childForm.axis = .vertical
        childForm.spacing = BearySpace.md
        childForm.translatesAutoresizingMaskIntoConstraints = false
        for part in [header, parentCaption, parentLabel, childCaption, field, preview] as [UIView] {
            childForm.addArrangedSubview(part)
        }
        childForm.setCustomSpacing(24, after: header)
        childForm.setCustomSpacing(20, after: parentLabel)
        childForm.isHidden = true
        scrollContentView.addSubview(childForm)
        formBottom = childForm.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor, constant: -32)
        NSLayoutConstraint.activate([
            childForm.topAnchor.constraint(equalTo: scrollContentView.topAnchor, constant: 12),
            childForm.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 20),
            childForm.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -20)
        ])
    }

    private func showChildForm(parent: String, input: String = "") {
        guard originCurrent, !resolved, childParent == nil, BearyTagPath.acceptsParent(parent) else { return }
        if input.isEmpty {
            guard localTagProof?.current() == true,
                  displayRows.contains(where: { $0.isAdd && $0.item.tag == parent }) else { return }
        }
        formGeneration = localTagGeneration
        childParent = parent
        parentLabel.text = "#   " + parent
        childField.text = input
        newTagField.resignFirstResponder()
        setChildMode(true)
        refreshChildPreview()
        if suggestion == nil, view.window != nil { childField.becomeFirstResponder() }
    }

    private func setChildMode(_ editing: Bool) {
        for part in scrollContentView.subviews where part !== childForm { part.isHidden = editing }
        childForm.isHidden = !editing
        if editing { listBottom?.isActive = false; formBottom?.isActive = true }
        else { formBottom?.isActive = false; listBottom?.isActive = true }
        confirmButton.setTitle(NSLocalizedString(editing ? "tag_picker.add" : "tag_picker.confirm", comment: ""), for: .normal)
        scrollView.setContentOffset(.zero, animated: false)
        updatePreferredContentSize()
    }

    private func closeChildForm(added: Bool = false) {
        guard childParent != nil else { return }
        childParent = nil
        if suggestion != nil, !added {
            resolved = true
            dismiss(animated: BearyMotion.animated(true))
            return
        }
        childField.resignFirstResponder()
        childField.text = nil
        parentLabel.text = nil
        pathPreview.text = nil
        confirmButton.isEnabled = true
        setChildMode(false)
        refreshSelectedCount()
        refreshTagList()
        UIAccessibility.post(notification: .layoutChanged, argument: titleLabel)
    }

    @objc private func refreshChildPreview() {
        guard let parent = childParent else { return }
        let child = (childField.text ?? "").trimmed
        let path = parent + "/" + child
        let preview = NSMutableAttributedString(string: "#  " + parent + " / ")
        preview.append(NSAttributedString(string: child, attributes: [
            .font: UIFont.preferredFont(forTextStyle: .headline), .foregroundColor: BearyColors.ink
        ]))
        pathPreview.attributedText = preview
        lengthLabel.text = "\(path.count) / \(BearyTagPath.maximumLength)"
        lengthLabel.textColor = path.count > BearyTagPath.maximumLength ? BearyColors.destructiveText : BearyColors.gray
        confirmButton.isEnabled = childField.markedTextRange == nil && localTagProof?.current() == true
            && BearyTagPath.childPath(parent: parent, input: child) != nil
    }

    private func canCreateTag(_ key: String) -> Bool {
        permitsPending(stagedKeys.union([key]), presentLimit: true)
    }

    private func permitsPending(_ pending: Set<String>, presentLimit: Bool) -> Bool {
        guard !pending.isEmpty,
              !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) else { return true }
        let quota = originCurrent && localTagProof?.current() == true ? creationQuota : nil
        switch quota?.decision(pending, serverKeys: Set(serverTags.map { BearyTagPath.key($0.tag) }),
                               sourceReady: quotaSourceReady, limit: BearyPlusGate.freeTagLimit) {
        case .allowed:
            return true
        case nil, .incomplete:
            if presentLimit {
                BearyToast.show(in: view, message: NSLocalizedString("tag.local_source_incomplete", comment: ""))
            }
            return false
        case .overLimit:
            if presentLimit { BearyPlusGate.presentPlusPage(from: self) }
            return false
        }
    }

    private func toggleTag(_ tag: String) {
        guard suggestion == nil, originCurrent, !resolved, childParent == nil else { return }
        let key = tag.lowercased()
        if !selectedKeys.contains(key), localTagProof?.current() != true {
            retireLocalTagNames()
            return
        }
        if selectedKeys.contains(key) {
            selectedKeys.remove(key)
            selectedTags.removeAll { $0.lowercased() == key }
        } else {
            let exists = myTags.contains { BearyTagPath.key($0.tag) == key }
            guard exists || canCreateTag(key), originCurrent, localTagProof?.current() == true else { return }
            selectedKeys.insert(key)
            selectedTags.append(tag)
            if !exists {
                stagedKeys.insert(key)
                localTags.insert(BearyTag(tag: tag, count: nil), at: 0)
                rebuildMyTags()
            }
        }
        refreshSelectedCount()
        refreshTagList()
    }

    @objc private func addTapped() {
        guard !resolved, originCurrent, newTagField.markedTextRange == nil,
              childField.markedTextRange == nil else { return }
        if localTagProof != nil, localTagProof?.current() != true {
            retireLocalTagNames()
            return
        }
        let input: String
        let addingChild = childParent != nil
        if let parent = childParent {
            if let suggestion {
                guard let expected = BearyTagPath.components(suggestion),
                      (childField.text ?? "").utf8.elementsEqual(expected.child.utf8) else { return }
            }
            guard formGeneration == localTagGeneration, localTagProof?.current() == true,
                  let path = BearyTagPath.childPath(parent: parent, input: childField.text ?? "") else { return }
            input = path
        } else {
            input = newTagField.text ?? ""
        }
        if let suggestion {
            guard stagedKeys.isEmpty, input.utf8.elementsEqual(suggestion.utf8),
                  !myTags.contains(where: { BearyTagPath.key($0.tag) == BearyTagPath.key(suggestion) }) else { return }
        }
        // 空输入点添加静默无事（polish-p4-22）：没写字不是超长，不误报。
        let trimmed = input.trimmed
        guard !trimmed.isEmpty else { return }
        guard let tag = BearyTagPicker.normalizeTag(trimmed) else {
            BearyToast.show(in: view, message: NSLocalizedString("tag_picker.max_length", comment: ""))
            return
        }
        let key = tag.lowercased()
        guard BearyTagPath.acceptsNew(tag) else {
            BearyToast.show(in: view, message: NSLocalizedString("tag.invalid_path", comment: ""))
            return
        }
        guard localTagProof != nil else {
            BearyToast.show(in: view, message: NSLocalizedString("tag.local_source_incomplete", comment: ""))
            return
        }
        guard canCreateTag(key), originCurrent,
              localTagProof?.current() == true else { return }
        if !myTags.contains(where: { BearyTagPath.key($0.tag) == key }) {
            stagedKeys.insert(key)
        }
        if !selectedKeys.contains(key) {
            selectedKeys.insert(key)
            selectedTags.append(tag)
        }
        // 直接新建子标签排在已有兄弟之后，普通输入新建仍置顶。
        // 服务端已有、本地没有的不重复插行。回包只刷新服务端列，不动本地列。
        if !serverTags.contains(where: { $0.tag.lowercased() == key })
            && !localTags.contains(where: { $0.tag.lowercased() == key }) {
            let item = BearyTag(tag: tag, count: nil)
            if addingChild { localTags.append(item) }
            else { localTags.insert(item, at: 0) }
        }
        // 展开路径仅影响显示，父标签仍按自己的 key 独立勾选。
        let path = BearyTagPath.components(tag)
        if let path {
            expandedParents.insert(BearyTagPath.key(path.parent))
        }
        rebuildMyTags()
        if addingChild { closeChildForm(added: true) }
        else { newTagField.text = nil }
        if suggestion != nil {
            addButton.isEnabled = false
            confirmButton.isEnabled = true
        }
        // 连续加标签不收键盘（加完直接打下一个；点确定才收）。
        refreshSelectedCount()
        refreshTagList()
        if path != nil, tagsTableView.isScrollEnabled,
           let row = displayRows.firstIndex(where: { $0.isChild && BearyTagPath.key($0.item.tag) == key }) {
            tagsTableView.scrollToRow(at: IndexPath(row: row, section: 0), at: .none, animated: false)
        }
    }

    @objc private func confirmTapped() {
        guard !resolved, originCurrent else { return }
        if childParent != nil { addTapped(); return }
        let proof = localTagProof
        guard proof?.current() != false else { retireLocalTagNames(); return }
        guard selectedKeys.isSubset(of: initialKeys) || proof != nil else { return }
        let pending = stagedKeys.intersection(selectedKeys)
        if let suggestion {
            let key = BearyTagPath.key(suggestion)
            guard pending == Set([key]), selectedKeys == initialKeys.union([key]),
                  selectedTags.last?.utf8.elementsEqual(suggestion.utf8) == true,
                  !verifiedLocalKeys.contains(key),
                  !serverTags.contains(where: { BearyTagPath.key($0.tag) == key }) else { return }
        }
        guard permitsPending(pending, presentLimit: true), originCurrent, proof?.current() != false else { return }
        resolved = true
        let tags = selectedTags
        let handler = onConfirm
        let owner = originOwner
        let clear = originClear
        let generation = localTagGeneration
        dismiss(animated: BearyMotion.animated(true)) { [self] in
            guard generation == localTagGeneration, admission(), proof?.current() != false,
                  BearyBookmarkStore.currentOwner() == owner,
                  BearyLocalClearDurableState.acceptsLocalMutation(clear),
                  permitsPending(pending, presentLimit: false), originCurrent, proof?.current() != false else { return }
            handler(tags)
        }
    }
}

extension BearyTagPickerViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        displayRows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "BearyTagPickerCell", for: indexPath)
        let row = displayRows[indexPath.row]
        let item = row.item
        if row.isAdd {
            cell.textLabel?.text = "＋ " + row.title
            cell.textLabel?.font = UIFont.preferredFont(forTextStyle: .headline)
            cell.textLabel?.adjustsFontForContentSizeCategory = true
            cell.textLabel?.textColor = BearyColors.ink
            cell.detailTextLabel?.text = nil
            cell.accessoryView = nil
            cell.accessibilityCustomActions = nil
            cell.accessibilityLabel = row.title + "，" + item.tag
            cell.accessibilityTraits = .button
            cell.indentationLevel = 1
            cell.backgroundColor = .clear
            cell.selectionStyle = .none
            return cell
        }
        cell.textLabel?.text = "#   " + row.title
        cell.indentationLevel = row.isChild ? 1 : 0
        cell.textLabel?.font = row.hasChildren && expandedParents.contains(BearyTagPath.key(item.tag))
            ? UIFont.preferredFont(forTextStyle: .headline) : BearyDynamicType.diaryBodyFont()
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.textLabel?.textColor = BearyColors.ink
        if let count = item.count, !row.isChild {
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
        var accessories: [UIView] = []
        if row.isChild, item.count != nil || stagedKeys.contains(BearyTagPath.key(item.tag)) {
            let detail = UILabel()
            detail.textColor = BearyColors.gray
            detail.font = BearyDynamicType.secondaryFont()
            detail.adjustsFontForContentSizeCategory = true
            detail.text = item.count.map {
                NSString.localizedStringWithFormat(NSLocalizedString("tag_picker.count", comment: "") as NSString, $0) as String
            } ?? NSLocalizedString("tag.new", comment: "")
            accessories.append(detail)
        }
        if isSelected {
            let check = UIImageView(image: BearyIconImages.image(named: "icon_check", pointSize: 16))
            check.tintColor = BearyColors.ink
            check.widthAnchor.constraint(equalToConstant: 16).isActive = true
            check.contentMode = .center
            accessories.append(check)
        }
        cell.accessibilityCustomActions = nil
        if row.hasChildren {
            let expanded = expandedParents.contains(BearyTagPath.key(item.tag))
            let label = NSLocalizedString(expanded ? "tag.collapse_children" : "tag.expand_children", comment: "")
            let disclosure = BearyHit44Button(type: .custom)
            disclosure.setImage(BearyIconImages.image(named: expanded ? "icon_chevron_down" : "icon_chevron_right", pointSize: 16), for: .normal)
            disclosure.accessibilityLabel = label
            let caption = NSLocalizedString("tag.child", comment: "")
            disclosure.setTitle(row.childCount > 0 ? caption + " " + String(row.childCount) : caption, for: .normal)
            disclosure.setTitleColor(BearyColors.gray, for: .normal)
            disclosure.titleLabel?.font = BearyDynamicType.secondaryFont()
            disclosure.titleLabel?.adjustsFontForContentSizeCategory = true
            disclosure.semanticContentAttribute = .forceRightToLeft
            disclosure.tintColor = BearyColors.gray
            disclosure.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            disclosure.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            let generation = localTagGeneration
            disclosure.addAction(UIAction { [weak self] _ in
                guard let self, generation == self.localTagGeneration else { return }
                self.toggleChildren(item.tag)
            }, for: .touchUpInside)
            accessories.append(disclosure)
            cell.accessibilityCustomActions = [UIAccessibilityCustomAction(name: label) { [weak self] _ in
                guard let self, generation == self.localTagGeneration else { return false }
                self.toggleChildren(item.tag)
                return true
            }]
        }
        if accessories.isEmpty {
            cell.accessoryView = nil
        } else {
            let stack = UIStackView(arrangedSubviews: accessories)
            stack.axis = .horizontal
            stack.alignment = .center
            stack.spacing = BearySpace.sm
            let size = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            stack.frame = CGRect(x: 0, y: 0, width: ceil(size.width), height: max(44, size.height))
            cell.accessoryView = stack
        }
        // 选中态除对勾外补 .selected trait（polish-p4-22），读屏不只靠文案。
        cell.accessibilityTraits = isSelected ? [.button, .selected] : .button
        if suggestion != nil { cell.accessibilityTraits.remove(.button) }
        let baseLabel = item.count.map {
            String(format: NSLocalizedString("state.combined.accessibility_label_format", comment: ""), item.tag, NSString.localizedStringWithFormat(NSLocalizedString("books.count", comment: "") as NSString, $0) as String)
        } ?? item.tag
        cell.accessibilityLabel = String(format: NSLocalizedString("state.combined.accessibility_label_format", comment: ""), baseLabel, NSLocalizedString(isSelected ? "tag_picker.selected" : "tag_picker.unselected", comment: ""))
        return cell
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        guard indexPath.row < displayRows.count else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard suggestion == nil, displayRows.indices.contains(indexPath.row) else { return }
        let row = displayRows[indexPath.row]
        if row.isAdd { showChildForm(parent: row.item.tag) }
        else { toggleTag(row.item.tag) }
    }
}

extension BearyTagPickerViewController: UITextFieldDelegate {

    /// 键盘 Return（.done）走添加同款路径。
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        guard textField.markedTextRange == nil,
              textField === (childParent == nil ? newTagField : childField) else { return false }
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
