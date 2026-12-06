import UIKit

// ===== 本内日记列表（2026-12-06 Li 定，本地优先改造）=====
// 日记本行点按进来：只展示本地已落盘的日记（完整快照优先，
// 不完整时退回可读日并集），不走网络、不分页。卡片复用标签页同款
// BearyDiaryCardCell（首页模式）；行点按／图片／九宫格／引用卡进详情页
// （容器接线）；详情返回不做滚动锚点恢复——列表本身不重拉，原位不动。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

final class BearyDiaryBookEntriesViewController: UIViewController {

    /// 行点按／图片／九宫格／引用卡进详情（容器接线）。
    var onOpenEntry: ((Entry) -> Void)?
    /// 引用卡点按：按引用 id 进详情（容器接线）。
    var onOpenEntryById: ((String) -> Void)?
    /// 根页返回走容器（同 nav 内 pop 回日记本列表）。
    var onBack: (() -> Void)?

    private let filter: BearyDiaryBookFilter
    private var entries: [Entry] = []

    private lazy var topBarView: BearyTopBar = {
        BearyTopBar(title: Self.title(for: filter), backgroundColor: BearyColors.surface1, onBack: { [weak self] in
            self?.backButtonTapped()
        })
    }()

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let stateLabel = UILabel()

    /// iPad 600 列上限约束（宽 ≥821 才激活，开关在 viewDidLayoutSubviews；标签页同款）。
    private var colCapConstraint: NSLayoutConstraint?

    init(filter: BearyDiaryBookFilter) {
        self.filter = filter
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func title(for filter: BearyDiaryBookFilter) -> String {
        switch filter {
        case .all:
            return NSLocalizedString("books.all", comment: "")
        case .uncategorized:
            return NSLocalizedString("books.uncategorized", comment: "")
        case .book(let book):
            return book.name
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = Self.title(for: filter)
        view.backgroundColor = BearyColors.bg
        buildTopBar()
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.backgroundColor = .clear
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 240
        tableView.register(BearyDiaryCardCell.self, forCellReuseIdentifier: "BearyDiaryCardCell")
        view.addSubview(tableView)
        stateLabel.translatesAutoresizingMaskIntoConstraints = false
        stateLabel.font = BearyDynamicType.smallBodyFont()
        stateLabel.adjustsFontForContentSizeCategory = true
        stateLabel.textColor = BearyColors.gray
        stateLabel.textAlignment = .center
        stateLabel.numberOfLines = 0
        stateLabel.isHidden = true
        view.addSubview(stateLabel)
        let colWidth = tableView.widthAnchor.constraint(equalTo: view.widthAnchor)
        colWidth.priority = .defaultHigh
        let colCap = tableView.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        colCapConstraint = colCap
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            colCap,
            colWidth,
            stateLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stateLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stateLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.xl),
            stateLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.xl),
        ])
        reload()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let wantColCap = BearyDesktop.isWide(view.bounds.width)
        if colCapConstraint?.isActive != wantColCap {
            colCapConstraint?.isActive = wantColCap
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从详情回来时篇目可能变了（删篇／新写），重读本地。
        reload()
    }

    private func buildTopBar() {
        view.addSubview(topBarView)
        NSLayoutConstraint.activate([
            topBarView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    @objc private func backButtonTapped() {
        if let nav = navigationController, nav.viewControllers.count > 1 {
            nav.popViewController(animated: true)
            return
        }
        onBack?()
    }

    private func reload() {
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        let all = BearyDiaryBookStore.localEntries(accountId: accountId)
        switch filter {
        case .all:
            entries = all
        case .uncategorized:
            let assignments = BearyDiaryBookStore.loadState(accountId: accountId).assignments
            entries = all.filter({ entry in
                guard let id = entry.id else { return true }
                return assignments[id] == nil
            })
        case .book(let book):
            let assignments = BearyDiaryBookStore.loadState(accountId: accountId).assignments
            entries = all.filter({ entry in
                guard let id = entry.id else { return false }
                return assignments[id] == book.id
            })
        }
        refreshEmptyState()
        tableView.reloadData()
    }

    private func refreshEmptyState() {
        if entries.isEmpty {
            switch filter {
            case .all:
                stateLabel.text = NSLocalizedString("books.empty_all", comment: "")
            case .uncategorized, .book:
                stateLabel.text = NSLocalizedString("books.empty_entries", comment: "")
            }
            stateLabel.isHidden = false
        } else {
            stateLabel.isHidden = true
        }
    }

    /// 卡片互动接线（标签页同款子集：作者行是本人，不接 onAuthorTapped；
    /// 点赞／回应只改本页模型与可见行，不刷整表）。
    private func wireCell(_ cell: BearyDiaryCardCell, entry: Entry) {
        cell.onQuoteSelected = { [weak self] quoteId in
            self?.onOpenEntryById?(quoteId)
        }
        cell.onImageTapped = { [weak self] _, _, _ in
            self?.onOpenEntry?(entry)
        }
        cell.onNineGridTapped = { [weak self] _ in
            self?.onOpenEntry?(entry)
        }
        cell.onMoreRequested = { [weak self] _, _ in
            self?.onOpenEntry?(entry)
        }
        cell.onPublishTapped = { [weak self] in
            self?.onOpenEntry?(entry)
        }
        cell.onInteractionChanged = { [weak self] changedEntryId, likeCount, likedByMe, bookmarkedByMe in
            guard let self = self,
                  let index = self.entries.firstIndex(where: { $0.id == changedEntryId }) else { return }
            if let v = likeCount { self.entries[index].likeCount = v }
            if let v = likedByMe { self.entries[index].likedByMe = v }
            if let v = bookmarkedByMe { self.entries[index].bookmarkedByMe = v }
            guard let visible = self.tableView.cellForRow(at: IndexPath(row: index, section: 0)) as? BearyDiaryCardCell else { return }
            visible.syncInteraction(entryId: changedEntryId, likeCount: likeCount, likedByMe: likedByMe, bookmarkedByMe: bookmarkedByMe, emotes: nil)
        }
        cell.onEmoteChanged = { [weak self] changedEntryId, emotes in
            guard let self = self,
                  let index = self.entries.firstIndex(where: { $0.id == changedEntryId }),
                  let visible = self.tableView.cellForRow(at: IndexPath(row: index, section: 0)) as? BearyDiaryCardCell else { return }
            self.entries[index].emotes = emotes
            visible.syncInteraction(entryId: changedEntryId, likeCount: nil, likedByMe: nil, bookmarkedByMe: nil, emotes: emotes)
        }
        cell.onEmoteAddRequested = { [weak self] in
            self?.onOpenEntry?(entry)
        }
    }
}

extension BearyDiaryBookEntriesViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return entries.count
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        guard indexPath.row >= 0, indexPath.row < entries.count else { return 240 }
        let entry = entries[indexPath.row]
        let expanded = BearyDiaryCardCell.expandedEntryIds.contains(entry.id ?? "")
        let width: CGFloat
        if tableView.bounds.width > 0 {
            width = tableView.bounds.width
        } else if view.bounds.width > 0 {
            width = view.bounds.width
        } else {
            width = bearyFallbackWidth(for: view)
        }
        return BearyDiaryCardCell.estimatedCardHeight(for: entry, mode: .feed, expanded: expanded, firstRow: false, tableWidth: width)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "BearyDiaryCardCell", for: indexPath) as? BearyDiaryCardCell else {
            return UITableViewCell()
        }
        let entry = entries[indexPath.row]
        cell.configure(with: entry)
        wireCell(cell, entry: entry)
        return cell
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        guard indexPath.row < entries.count else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard indexPath.row < entries.count else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row >= 0, indexPath.row < entries.count else { return }
        onOpenEntry?(entries[indexPath.row])
    }
}
