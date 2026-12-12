// BearyCollectionsViewController.swift
// 合集页（2026-12-09 Li 定）：从整理抽屉最上面一行进。
// 上半是日记本（每行 4 本，书脊封面，名字＋篇数在下，末尾新建格）；
// 下半是日常笺，只剩标签一行（天气与季节行已拿掉，记忆已有底栏入口）。
// 顶部是全部日记——删本子只解除归类，不删日记，里面的日记回这里。

import UIKit

/// 合集页的裸数值收口：列数、封面纵横比、书脊、行高、虚线。
private enum BearyCollectionsMetrics {
    static let columns = 4
    static let coverAspectRatio: CGFloat = 4.0 / 3.0
    static let spineWidth: CGFloat = 7
    static let spineAlpha: CGFloat = 0.14
    static let spineLineWidth: CGFloat = 1
    static let spineLineAlpha: CGFloat = 0.25
    static let rowHeight: CGFloat = 64
    static let rowCoverSize: CGFloat = 48
    static let createPlusSize: CGFloat = 24
    static let dashLineWidth: CGFloat = 1
    static let dashLineAlpha: CGFloat = 0.5
    static let dashPattern: [NSNumber] = [6, 4]
}

final class BearyCollectionsViewController: UIViewController {

    /// 根页返回走容器（关整个合集 modal）。
    var onBack: (() -> Void)?
    /// 行点按：进本内日记列表或全部日记（容器在同 nav 内 push）。
    var onOpenBook: ((BearyDiaryBookFilter) -> Void)?
    /// 标签行点按：进标签聚合页（容器在同 nav 内 push）。
    var onOpenTagList: (() -> Void)?

    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let stackView = UIStackView()
    private var colWidth: NSLayoutConstraint?
    private var colCap: NSLayoutConstraint?

    private lazy var topBarView: BearyTopBar = {
        BearyTopBar(
            title: NSLocalizedString("collections.title", comment: ""),
            backgroundColor: BearyColors.surface1,
            onBack: { [weak self] in self?.backButtonTapped() })
    }()
    private var gridStack: UIStackView?
    private var createFirstBookLabel: UILabel?
    private var allCountLabel: UILabel?
    private var tagSubtitleLabel: UILabel?
    private weak var allRowButton: BearyHit44Button?
    private weak var tagRowButton: BearyHit44Button?

    private var accountId = -1
    private var books: [BearyDiaryBook] = []
    private var assignments: [String: String] = [:]
    private var countsByBookId: [String: Int] = [:]
    private var totalCount = 0
    // polish-p4-3: last rendered grid inputs; unchanged data skips rebuild.
    private var lastGridBooks: [BearyDiaryBook]? = nil
    private var lastGridCounts: [String: Int] = [:]
    private var lastGridAccountId: Int? = nil

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildTopBar()
        buildScroll()
        buildStack()
        reload()
        // 同步完成静默重算篇数（只认当前账号，游客 -1 同路）；不在屏上
        // 时不刷，回页 viewWillAppear 自会 reload。
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleSyncDidComplete(_:)),
            name: .bearySyncDidComplete, object: nil)
    }

    @objc private func handleSyncDidComplete(_ note: Notification) {
        let effectiveAccountId = SessionManager.shared.currentUser?.id ?? -1
        guard note.userInfo?["accountId"] as? Int == effectiveAccountId,
              note.userInfo?["diaryFailed"] as? Bool != true,
              view.window != nil, !view.isHidden else { return }
        let offset = scrollView.contentOffset
        reload()
        scrollView.layoutIfNeeded()
        let maxOffsetY = max(-scrollView.adjustedContentInset.top,
                             scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        scrollView.contentOffset = CGPoint(x: offset.x, y: min(offset.y, maxOffsetY))
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从本内列表／标签页回来时篇数可能变了（删篇／新写），重算一次。
        reload()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // iPad 600 列上限（日记本列表页同款）。
        let wantColCap = BearyDesktop.isWide(view.bounds.width)
        if colCap?.isActive != wantColCap {
            colCap?.isActive = wantColCap
        }
    }

    private func buildTopBar() {
        view.addSubview(topBarView)
        NSLayoutConstraint.activate([
            topBarView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func buildScroll() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        contentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentView)
        let width = contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        width.priority = .defaultHigh
        let cap = contentView.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        colWidth = width
        colCap = cap
        NSLayoutConstraint.activate([
            contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentView.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            width,
            cap,
        ])
        cap.isActive = false
    }

    private func buildStack() {
        stackView.axis = .vertical
        stackView.spacing = BearySpace.xxl
        stackView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: BearySpace.lg),
            stackView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: BearySpace.lg),
            stackView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -BearySpace.lg),
            stackView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -BearySpace.lg),
        ])
        stackView.addArrangedSubview(makeAllRow())
        stackView.addArrangedSubview(makeBooksSection())
        stackView.addArrangedSubview(makeDailySection())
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
        // 默认两本播种（2026-12-09 Li 定，2026-12-10 Li 改补播口径）：
        // 首次打开合集页时按名字补齐缺的生活／工作，幂等，标记置位后不再播种。
        BearyDiaryBookStore.ensureDefaultBooksSeeded(
            accountId: accountId,
            lifeName: NSLocalizedString("books.default.life", comment: ""),
            workName: NSLocalizedString("books.default.work", comment: ""))
        let state = BearyDiaryBookStore.loadState(accountId: accountId)
        books = state.books
        assignments = state.assignments
        let entries = BearyDiaryBookStore.visibleLocalEntries(accountId: accountId)
        totalCount = entries.count
        var bookCounts: [String: Int] = [:]
        for entry in entries {
            guard let id = entry.id, let bookId = assignments[id] else { continue }
            bookCounts[bookId, default: 0] += 1
        }
        countsByBookId = bookCounts
        let allCountText = String(format: NSLocalizedString("books.count", comment: ""), totalCount)
        allCountLabel?.text = allCountText
        allRowButton?.accessibilityLabel = String(
            format: NSLocalizedString("collections.row_accessibility_format", comment: ""),
            NSLocalizedString("collections.all_diaries", comment: ""), allCountText)
        rebuildGrid()
        rebuildTagSubtitle()
    }

    // MARK: - 全部日记行

    private func makeAllRow() -> UIView {
        let coverView = BearyDiaryBookCoverView()
        coverView.configure(theme: .none)
        // 全部格不再是空白方块：官方手绘包日记本图标染橙居中（不用回顾的四宫格，形制明显区分；日常笺标签格同款摆法）。
        let icon = UIImageView(image: BearyIconImages.image(named: "icon_diary", pointSize: BearyCollectionsMetrics.createPlusSize))
        icon.tintColor = BearyColors.orange
        icon.isAccessibilityElement = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        coverView.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: coverView.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: coverView.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: BearyCollectionsMetrics.createPlusSize),
            icon.heightAnchor.constraint(equalToConstant: BearyCollectionsMetrics.createPlusSize),
        ])
        let countLabel = UILabel()
        allCountLabel = countLabel
        let button = makeRowButton(
            leftView: coverView,
            title: NSLocalizedString("collections.all_diaries", comment: ""),
            subtitleLabel: countLabel)
        button.addTarget(self, action: #selector(allRowTapped), for: .touchUpInside)
        button.accessibilityLabel = NSLocalizedString("collections.all_diaries", comment: "")
        allRowButton = button
        return button
    }

    @objc private func allRowTapped() {
        onOpenBook?(.all)
    }

    // MARK: - 日记本分区

    private func makeBooksSection() -> UIView {
        let section = UIStackView()
        section.axis = .vertical
        section.spacing = BearySpace.md
        section.addArrangedSubview(makeSectionHeader(NSLocalizedString("books.title", comment: "")))
        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = BearySpace.lg
        gridStack = grid
        section.addArrangedSubview(grid)
        let hint = UILabel()
        hint.font = BearyDynamicType.captionFont()
        hint.adjustsFontForContentSizeCategory = true
        hint.textColor = BearyColors.gray
        hint.textAlignment = .center
        hint.text = NSLocalizedString("collections.create_first_book", comment: "")
        createFirstBookLabel = hint
        section.addArrangedSubview(hint)
        return section
    }

    private func rebuildGrid() {
        guard let grid = gridStack else { return }
        // polish-p4-3: data unchanged -> keep existing cells (focus/scroll).
        if lastGridBooks == books, lastGridCounts == countsByBookId, lastGridAccountId == accountId {
            createFirstBookLabel?.isHidden = !books.isEmpty
            return
        }
        lastGridBooks = books
        lastGridCounts = countsByBookId
        lastGridAccountId = accountId
        for arranged in grid.arrangedSubviews {
            grid.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        // 每行 4 本，末尾新建格；不足一行的尾行用空位补齐，等宽不乱。
        var cells: [UIView] = books.map { makeBookCell(book: $0, count: countsByBookId[$0.id] ?? 0) }
        cells.append(makeCreateCell())
        var index = 0
        while index < cells.count {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.spacing = BearySpace.md
            for offset in 0..<BearyCollectionsMetrics.columns {
                if index + offset < cells.count {
                    row.addArrangedSubview(cells[index + offset])
                } else {
                    row.addArrangedSubview(UIView())
                }
            }
            grid.addArrangedSubview(row)
            index += BearyCollectionsMetrics.columns
        }
        createFirstBookLabel?.isHidden = !books.isEmpty
    }

    private func makeBookCell(book: BearyDiaryBook, count: Int) -> BearyHit44Button {
        let button = BearyHit44Button(type: .custom)
        button.bearyAddPressFeedback()
        button.tag = books.firstIndex(where: { $0.id == book.id }) ?? 0
        button.accessibilityLabel = book.name + "，" + String(format: NSLocalizedString("books.count", comment: ""), count)
        let coverView = BearyDiaryBookCoverView()
        coverView.configure(book: book, accountId: accountId)
        // 书脊：封面左缘一道暗条＋一道亮线，包在圆角容器内。
        let spine = UIView()
        spine.backgroundColor = BearyColors.alpha(BearyColors.ink, BearyCollectionsMetrics.spineAlpha) // polish-p4-3
        spine.translatesAutoresizingMaskIntoConstraints = false
        let spineLine = UIView()
        spineLine.backgroundColor = BearyColors.alpha(BearyColors.bg, BearyCollectionsMetrics.spineLineAlpha) // polish-p4-3
        spineLine.translatesAutoresizingMaskIntoConstraints = false
        coverView.addSubview(spine)
        coverView.addSubview(spineLine)
        NSLayoutConstraint.activate([
            spine.topAnchor.constraint(equalTo: coverView.topAnchor),
            spine.bottomAnchor.constraint(equalTo: coverView.bottomAnchor),
            spine.leadingAnchor.constraint(equalTo: coverView.leadingAnchor),
            spine.widthAnchor.constraint(equalToConstant: BearyCollectionsMetrics.spineWidth),
            spineLine.topAnchor.constraint(equalTo: coverView.topAnchor),
            spineLine.bottomAnchor.constraint(equalTo: coverView.bottomAnchor),
            spineLine.leadingAnchor.constraint(equalTo: spine.trailingAnchor),
            spineLine.widthAnchor.constraint(equalToConstant: BearyCollectionsMetrics.spineLineWidth),
        ])
        let nameLabel = makeCellLabel(text: book.name, font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        let countLabel = makeCellLabel(
            text: String(format: NSLocalizedString("books.count", comment: ""), count),
            font: BearyDynamicType.captionFont(), color: BearyColors.gray)
        button.addSubview(coverView)
        button.addSubview(nameLabel)
        button.addSubview(countLabel)
        NSLayoutConstraint.activate([
            coverView.topAnchor.constraint(equalTo: button.topAnchor),
            coverView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            coverView.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            coverView.heightAnchor.constraint(equalTo: coverView.widthAnchor, multiplier: BearyCollectionsMetrics.coverAspectRatio),
            nameLabel.topAnchor.constraint(equalTo: coverView.bottomAnchor, constant: BearySpace.sm),
            nameLabel.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            countLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: BearySpace.xs),
            countLabel.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            countLabel.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            countLabel.bottomAnchor.constraint(equalTo: button.bottomAnchor),
        ])
        button.addTarget(self, action: #selector(bookCellTapped(_:)), for: .touchUpInside)
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(bookCellLongPressed(_:)))
        button.addGestureRecognizer(longPress)
        // VoiceOver 到不了长按菜单：重命名／删除同时挂自定义操作（删除仍走二次确认）。
        button.accessibilityHint = NSLocalizedString("collections.book_actions_hint", comment: "")
        button.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: NSLocalizedString("books.rename", comment: "")) { [weak self] _ in
                guard let self = self else { return false }
                self.presentEditSheet(book: book)
                return true
            },
            UIAccessibilityCustomAction(name: NSLocalizedString("books.delete", comment: "")) { [weak self] _ in
                guard let self = self else { return false }
                self.confirmDelete(book: book)
                return true
            },
        ]
        return button
    }

    private func makeCreateCell() -> BearyHit44Button {
        let button = BearyHit44Button(type: .custom)
        button.bearyAddPressFeedback()
        button.accessibilityLabel = NSLocalizedString("books.create", comment: "")
        let dashed = BearyDashedCoverView()
        let plus = UIImageView(image: BearyIconImages.image(named: "icon_plus", pointSize: BearyCollectionsMetrics.createPlusSize))
        plus.tintColor = BearyColors.gray
        plus.translatesAutoresizingMaskIntoConstraints = false
        dashed.addSubview(plus)
        NSLayoutConstraint.activate([
            plus.centerXAnchor.constraint(equalTo: dashed.centerXAnchor),
            plus.centerYAnchor.constraint(equalTo: dashed.centerYAnchor),
            plus.widthAnchor.constraint(equalToConstant: BearyCollectionsMetrics.createPlusSize),
            plus.heightAnchor.constraint(equalToConstant: BearyCollectionsMetrics.createPlusSize),
        ])
        let nameLabel = makeCellLabel(text: NSLocalizedString("books.create", comment: ""), font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        // 空篇数行：与本书格同高，行底对齐。
        let countLabel = makeCellLabel(text: "", font: BearyDynamicType.captionFont(), color: BearyColors.gray)
        button.addSubview(dashed)
        button.addSubview(nameLabel)
        button.addSubview(countLabel)
        NSLayoutConstraint.activate([
            dashed.topAnchor.constraint(equalTo: button.topAnchor),
            dashed.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            dashed.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            dashed.heightAnchor.constraint(equalTo: dashed.widthAnchor, multiplier: BearyCollectionsMetrics.coverAspectRatio),
            nameLabel.topAnchor.constraint(equalTo: dashed.bottomAnchor, constant: BearySpace.sm),
            nameLabel.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            countLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: BearySpace.xs),
            countLabel.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            countLabel.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            countLabel.bottomAnchor.constraint(equalTo: button.bottomAnchor),
        ])
        button.addTarget(self, action: #selector(createCellTapped), for: .touchUpInside)
        return button
    }

    private func makeCellLabel(text: String, font: UIFont, color: UIColor) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.text = text
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    @objc private func bookCellTapped(_ sender: BearyHit44Button) {
        guard sender.tag < books.count else { return }
        onOpenBook?(.book(books[sender.tag]))
    }

    @objc private func bookCellLongPressed(_ sender: UILongPressGestureRecognizer) {
        guard sender.state == .began,
              let button = sender.view as? BearyHit44Button,
              button.tag < books.count else { return }
        confirmBookMenu(book: books[button.tag])
    }

    @objc private func createCellTapped() {
        presentEditSheet(book: nil)
    }

    private func presentEditSheet(book: BearyDiaryBook?) {
        // 日记本免费默认本外 1 本、Plus 不限：超额只冻结新建，
        // 存量本照常看/改/删。
        if book == nil, books.count >= BearyPlusGate.freeDiaryBookLimit,
           !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            BearyPlusGate.presentPlusPage(from: self)
            return
        }
        guard presentedViewController == nil else { return }
        let sheet = BearyDiaryBookEditViewController(book: book)
        sheet.onSaved = { [weak self] _ in
            self?.reload()
        }
        BearySystemSheet.present(sheet, from: self)
    }

    /// 长按本书：重命名／删除／取消（列表页左滑同款，删本只解除归类，不删日记）。
    private func confirmBookMenu(book: BearyDiaryBook) {
        BearyConfirmSheet.show(from: self,
                               title: book.name,
                               message: nil,
                               actions: [
                                BearyConfirmSheet.Action(title: NSLocalizedString("books.rename", comment: ""), style: .default) { [weak self] in
                                    self?.presentEditSheet(book: book)
                                },
                                BearyConfirmSheet.Action(title: NSLocalizedString("books.delete", comment: ""), style: .destructive) { [weak self] in
                                    self?.confirmDelete(book: book)
                                },
                                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
                               ])
    }

    private func confirmDelete(book: BearyDiaryBook) {
        BearyConfirmSheet.show(from: self,
                               title: NSLocalizedString("books.delete_title", comment: ""),
                               message: NSLocalizedString("books.delete_message", comment: ""),
                               actions: [
                                BearyConfirmSheet.Action(title: NSLocalizedString("books.delete", comment: ""), style: .destructive) { [weak self] in
                                    guard let self = self else { return }
                                    let accountId = SessionManager.shared.currentUser?.id ?? -1
                                    guard BearyDiaryBookStore.deleteBook(accountId: accountId, bookId: book.id) else {
                                        BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
                                        return
                                    }
                                    self.reload()
                                },
                                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
                               ])
    }

    // MARK: - 日常笺分区

    private func makeDailySection() -> UIView {
        let section = UIStackView()
        section.axis = .vertical
        section.spacing = BearySpace.md
        section.addArrangedSubview(makeSectionHeader(NSLocalizedString("collections.daily_notes", comment: "")))
        let tile = UIView()
        tile.backgroundColor = BearyColors.surface2
        tile.layer.cornerRadius = BearyCorners.single
        tile.clipsToBounds = true
        let icon = UIImageView(image: BearyIconImages.image(named: "icon_tag", pointSize: BearyCollectionsMetrics.createPlusSize))
        icon.tintColor = BearyColors.iconPrimary
        icon.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: BearyCollectionsMetrics.createPlusSize),
            icon.heightAnchor.constraint(equalToConstant: BearyCollectionsMetrics.createPlusSize),
        ])
        let subtitleLabel = UILabel()
        tagSubtitleLabel = subtitleLabel
        let button = makeRowButton(
            leftView: tile,
            title: NSLocalizedString("collections.tags", comment: ""),
            subtitleLabel: subtitleLabel)
        button.addTarget(self, action: #selector(tagRowTapped), for: .touchUpInside)
        button.accessibilityLabel = NSLocalizedString("collections.tags", comment: "")
        tagRowButton = button
        section.addArrangedSubview(button)
        return section
    }

    private func rebuildTagSubtitle() {
        let stats = BearyTagListViewController.tagStats(accountId: accountId)
        let subtitle: String
        if stats.isEmpty {
            subtitle = NSLocalizedString("collections.tags_empty", comment: "")
        } else {
            subtitle = String(
                format: NSLocalizedString("collections.tags_summary", comment: ""),
                stats.count, stats[0].tag)
        }
        tagSubtitleLabel?.text = subtitle
        tagRowButton?.accessibilityLabel = String(
            format: NSLocalizedString("collections.row_accessibility_format", comment: ""),
            NSLocalizedString("collections.tags", comment: ""), subtitle)
    }

    @objc private func tagRowTapped() {
        onOpenTagList?()
    }

    // MARK: - 行与分区头

    private func makeSectionHeader(_ text: String) -> UILabel {
        let label = UILabel()
        label.font = BearyDynamicType.captionFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.text = text
        // 读屏分区头语义：标题导航可跳到本分区。
        label.accessibilityTraits.insert(.header)
        return label
    }

    /// 行按钮：左 48 格＋标题／副标题＋右箭头（抽屉行同款字号）。
    private func makeRowButton(leftView: UIView, title: String, subtitleLabel: UILabel) -> BearyHit44Button {
        let button = BearyHit44Button(type: .custom)
        button.bearyAddPressFeedback()
        leftView.translatesAutoresizingMaskIntoConstraints = false
        let titleLabel = UILabel()
        titleLabel.font = BearyDynamicType.smallBodyFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.text = title
        titleLabel.numberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.alignment = .leading
        textStack.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = BearyDynamicType.captionFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray
        subtitleLabel.numberOfLines = 0
        subtitleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        let chevron = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16))
        chevron.tintColor = BearyColors.gray
        chevron.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(leftView)
        button.addSubview(textStack)
        button.addSubview(chevron)
        // 64 是最小高度：大字号下标题／副标题多行，文本栈上下留白撑高整行。
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyCollectionsMetrics.rowHeight),
            button.heightAnchor.constraint(greaterThanOrEqualTo: textStack.heightAnchor, constant: BearySpace.lg),
            leftView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            leftView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            leftView.widthAnchor.constraint(equalToConstant: BearyCollectionsMetrics.rowCoverSize),
            leftView.heightAnchor.constraint(equalToConstant: BearyCollectionsMetrics.rowCoverSize),
            textStack.leadingAnchor.constraint(equalTo: leftView.trailingAnchor, constant: BearySpace.md),
            textStack.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -BearySpace.sm),
            textStack.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor, constant: BearySpace.sm),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -BearySpace.sm),
            chevron.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            chevron.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])
        return button
    }
}

/// 新建日记本格：虚线圆角框（书脊封面同款纵横比与圆角）。
private final class BearyDashedCoverView: UIView {
    private let borderLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        borderLayer.strokeColor = BearyColors.gray.withAlphaComponent(BearyCollectionsMetrics.dashLineAlpha).cgColor
        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = BearyCollectionsMetrics.dashLineWidth
        borderLayer.lineDashPattern = BearyCollectionsMetrics.dashPattern
        layer.addSublayer(borderLayer)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        borderLayer.frame = bounds
        borderLayer.path = UIBezierPath(roundedRect: bounds, cornerRadius: BearyCorners.single).cgPath
    }
}
