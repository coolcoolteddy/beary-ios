// BearyTagListViewController.swift
// 标签聚合页（合集页 → 日常笺 → 标签）：列出本机全部标签，按篇数降序、
// 同篇数按名字升序；点进单标签页。标签统计从本机日记的 Entry.tags 现算
// （日常笺自动归类多对多，不另建表），一篇日记同一标签只计一次。

import UIKit

/// 标签页的裸数值收口。
private enum BearyTagListMetrics {
    static let estimatedRowHeight: CGFloat = 56
}

final class BearyTagListViewController: UIViewController {

    /// 标签统计：按篇数降序、同篇数按名字升序。合集页的标签行副标题共用。
    /// bookId 非 nil 时只算该本内日记（标签附属当前日记本，2026-12-13
    /// Li 定；同名标签在不同本互不影响）；nil 为全量（含未归本）。
    static func tagStats(accountId: Int, bookId: String? = nil) -> [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        let assignments = bookId == nil ? [:] : BearyDiaryBookStore.loadState(accountId: accountId).assignments
        for entry in BearyDiaryBookStore.visibleLocalEntries(accountId: accountId) {
            if let bookId = bookId {
                guard let entryId = entry.id, assignments[entryId] == bookId else { continue }
            }
            guard let tags = entry.tags else { continue }
            for tag in Set(tags) {
                counts[tag, default: 0] += 1
            }
        }
        return counts.map { (tag: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.tag < rhs.tag
            }
    }

    /// 行点按：进单标签页（容器在同 nav 内 push）。
    var onOpenTag: ((String) -> Void)?
    /// 根页返回走容器（关整个合集 modal）。
    var onBack: (() -> Void)?

    private lazy var topBarView: BearyTopBar = {
        BearyTopBar(title: NSLocalizedString("collections.tags", comment: ""), onBack: { [weak self] in
            self?.backButtonTapped()
        })
    }()

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()
    private var tags: [(tag: String, count: Int)] = []
    private var accountId = -1
    /// iPad 600 列上限约束（宽 ≥821 才激活，开关在 viewDidLayoutSubviews；日记本列表页同款）。
    private var colCapConstraint: NSLayoutConstraint?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildTopBar()
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.backgroundColor = .clear
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = BearyTagListMetrics.estimatedRowHeight
        tableView.register(BearyTagListCell.self, forCellReuseIdentifier: "BearyTagListCell")
        view.addSubview(tableView)
        let colWidth = tableView.widthAnchor.constraint(equalTo: view.widthAnchor)
        colWidth.priority = .defaultHigh
        let colCap = tableView.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth)
        colCapConstraint = colCap
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            colCap,
            colWidth,
        ])
        emptyLabel.font = BearyDynamicType.captionFont()
        emptyLabel.adjustsFontForContentSizeCategory = true
        emptyLabel.textColor = BearyColors.gray
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.text = NSLocalizedString("collections.tags_empty", comment: "")
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.lg),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.lg),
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
        // 从单标签页回来时篇数可能变了（删篇／新写），重算一次。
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
            nav.popViewController(animated: BearyMotion.animated(true))
            return
        }
        onBack?()
    }

    private func reload() {
        accountId = SessionManager.shared.currentUser?.id ?? -1
        tags = Self.tagStats(accountId: accountId)
        tableView.reloadData()
        emptyLabel.isHidden = !tags.isEmpty
    }
}

extension BearyTagListViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return tags.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "BearyTagListCell", for: indexPath) as? BearyTagListCell else {
            return UITableViewCell()
        }
        let stat = tags[indexPath.row]
        cell.configure(tag: stat.tag, count: stat.count)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        onOpenTag?(tags[indexPath.row].tag)
    }
}

/// 标签行：#标签名＋篇数＋右箭头（日记本列表行同款字号）。
private final class BearyTagListCell: UITableViewCell {
    private let nameLabel = UILabel()
    private let countLabel = UILabel()
    private let chevron = BearySettingsUI.makeChevron()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .default
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = BearyDynamicType.smallBodyFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = BearyColors.ink
        nameLabel.numberOfLines = 1
        nameLabel.lineBreakMode = .byTruncatingTail
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        // 篇数等宽数字＋右对齐：128／42／7 篇的个位与十百位逐列对齐。
        countLabel.font = BearyDynamicType.tabularDigitsFont(ofSize: 12)
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textAlignment = .right
        countLabel.textColor = BearyColors.gray
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        nameLabel.isAccessibilityElement = false
        countLabel.isAccessibilityElement = false
        contentView.addSubview(nameLabel)
        contentView.addSubview(countLabel)
        contentView.addSubview(chevron)
        NSLayoutConstraint.activate([
            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: BearySpace.lg),
            nameLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            nameLabel.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: BearySpace.md),
            nameLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -BearySpace.md),
            countLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: BearySpace.md),
            countLabel.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -BearySpace.sm),
            countLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            chevron.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -BearySpace.lg),
            chevron.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func configure(tag: String, count: Int) {
        nameLabel.text = "#" + tag
        countLabel.text = String(format: NSLocalizedString("books.count", comment: ""), count)
        // 读屏整行一停：标签名＋篇数组合朗读，箭头／两 label 不单独停靠。
        accessibilityLabel = nameLabel.text.map { $0 + ", " + (countLabel.text ?? "") }
    }
}
