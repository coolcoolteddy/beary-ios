import UIKit

// 许愿墙原生列表页（2026-12-08）：App 干净风，功能与网页版 1:1。
// 结构照快照列表同款底 sheet 口径：logo＋标题＋副标题＋发起钮＋表单在表头，
// 愿望卡片走表体，页脚只留一行说明文字（网页版三链接去掉，Li 2026-12-08 定，
// App 不加载网页内容）；下拉刷新不做（网页版也没有，列表靠进页／发愿后重拉＋失败重试）。
// 投票乐观更新＋失败回滚＋单条串行，照网页版逻辑；排序服务端定序，客户端不排序。
final class BearyWishWallViewController: UIViewController, BearySystemSheetSizing {

    /// 空态表高（快照列表同款：加载态即按此预留，面板打开就不以 0 高亮相）。
    private static let emptyTableHeight: CGFloat = 76
    /// 表体封顶高：最多露约 3 张卡，超出滚动；sheet 本身另有 88% 屏高封顶。
    private static let maxTableHeight: CGFloat = 420
    /// 头图宽（网页版 logo 148×52 同款尺寸，高等比）。
    private static let logoWidth: CGFloat = 148

    private var wishes: [BearyWish] = []
    private var isLoading = false
    private var loadFailed = false
    private var isFormOpen = false
    private var expandedWishIds = Set<Int>()
    private var voteBusyWishIds = Set<Int>()

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let headerView = UIView()
    private let logoImageView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let startButton = BearyButton(style: .primaryPill(.orange))
    private let formView = BearyWishWallFormView()
    private let footerLabel = UILabel()
    private let emptyLabel = BearyEmptyLabel.make(font: BearyDynamicType.secondaryFont())
    private let retryButton = BearyButton.retryPage()
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)
    private var tableHeightConstraint: NSLayoutConstraint?
    private var keyboardAvoidance: BearySheetKeyboardAvoidance?

    /// 量高缓存（快照列表同款：viewDidLayoutSubviews 每轮都进，只有宽／表高／
    /// 底安全区变了才重算 systemLayoutSizeFitting，动画帧不再整树量一遍）。
    private var lastMeasuredWidth: CGFloat = -1
    private var lastMeasuredTableHeight: CGFloat = -1
    private var lastMeasuredSafeAreaBottom: CGFloat = -1
    private var lastFittingHeight: CGFloat = 0
    private var lastHeaderWidth: CGFloat = -1
    private var lastHeaderHeight: CGFloat = -1
    private var lastFooterWidth: CGFloat = -1

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.layer.cornerRadius = BearySheetChrome.topCornerRadius
        view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        view.layer.masksToBounds = true

        buildHeader()
        buildTable()

        keyboardAvoidance = BearySheetKeyboardAvoidance(view: view) { [weak self] keyboardTop in
            self?.adjustForKeyboard(keyboardTop)
        }
        loadWishes()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if abs(tableView.bounds.width - lastHeaderWidth) > 0.5 {
            lastHeaderWidth = tableView.bounds.width
            updateHeaderView()
        }
        if abs(tableView.bounds.width - lastFooterWidth) > 0.5 {
            lastFooterWidth = tableView.bounds.width
            updateFooterView()
        }
        updatePreferredContentSize()
    }

    /// 字号档变化时量高缓存失效，下一帧按新字号重算。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            lastMeasuredWidth = -1
            tableView.reloadData()
        }
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高（快照列表同款缓存口径）。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = view.bounds.width > 0 ? view.bounds.width : 375
        let tableHeight = tableHeightConstraint?.constant ?? 0
        let safeBottom = view.safeAreaInsets.bottom
        let fittingHeight: CGFloat
        if width == lastMeasuredWidth && tableHeight == lastMeasuredTableHeight && safeBottom == lastMeasuredSafeAreaBottom {
            fittingHeight = lastFittingHeight
        } else {
            let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
            let size = view.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            fittingHeight = size.height
            lastMeasuredWidth = width
            lastMeasuredTableHeight = tableHeight
            lastMeasuredSafeAreaBottom = safeBottom
            lastFittingHeight = fittingHeight
        }
        let height = ceil(fittingHeight) + extraBottomInset
        let preferred = CGSize(width: width, height: height)
        if preferredContentSize != preferred {
            preferredContentSize = preferred
            BearySystemSheet.refreshDetentsIfNeeded(for: self)
        }
    }

    private func buildHeader() {
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        logoImageView.image = UIImage(named: "LogoHorizontal")
        logoImageView.contentMode = .scaleAspectFit
        logoImageView.accessibilityLabel = "Beary"

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.text = NSLocalizedString("wishwall.title", comment: "")

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = BearyDynamicType.diaryBodyFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray
        subtitleLabel.numberOfLines = 0
        subtitleLabel.text = NSLocalizedString("wishwall.subtitle", comment: "")

        startButton.translatesAutoresizingMaskIntoConstraints = false
        startButton.setTitle(NSLocalizedString("wishwall.start", comment: ""), for: .normal)
        startButton.heightAnchor.constraint(equalToConstant: BearyButtonStyle.primaryPill(.orange).height).isActive = true
        startButton.addTarget(self, action: #selector(startTapped), for: .touchUpInside)
        startButton.bearyAddPressFeedback()

        formView.isHidden = true
        formView.onCancel = { [weak self] in self?.setFormOpen(false) }
        formView.onSubmit = { [weak self] title, detail in self?.submitWish(title: title, detail: detail) }

        let stack = UIStackView(arrangedSubviews: [logoImageView, titleLabel, subtitleLabel, startButton, formView])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.sm
        stack.alignment = .fill
        stack.setCustomSpacing(BearySpace.xl, after: subtitleLabel)
        stack.setCustomSpacing(BearySpace.md, after: startButton)
        headerView.addSubview(stack)
        NSLayoutConstraint.activate([
            logoImageView.widthAnchor.constraint(equalToConstant: Self.logoWidth),
            logoImageView.heightAnchor.constraint(equalTo: logoImageView.widthAnchor, multiplier: 220.0 / 620.0),
            stack.topAnchor.constraint(equalTo: headerView.topAnchor, constant: BearySheetChrome.listTopPadding + BearySheetChrome.grabberHeight + BearySpace.lg),
            stack.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: BearySpace.lg),
            stack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -BearySpace.lg),
            stack.bottomAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -BearySpace.sm),
        ])

        footerLabel.translatesAutoresizingMaskIntoConstraints = false
        footerLabel.font = BearyDynamicType.captionFont()
        footerLabel.adjustsFontForContentSizeCategory = true
        footerLabel.textColor = BearyColors.gray
        footerLabel.textAlignment = .center
        footerLabel.numberOfLines = 0
        footerLabel.text = NSLocalizedString("wishwall.footer_note", comment: "")
    }

    private func buildTable() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 120
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(BearyWishWallCell.self, forCellReuseIdentifier: "BearyWishWallCell")
        view.addSubview(tableView)

        view.addSubview(emptyLabel)
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
        retryButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.xl, bottom: 0, right: BearySpace.xl)
        retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButton.retryPageStyle.height).isActive = true
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        retryButton.bearyAddPressFeedback()
        retryButton.isHidden = true
        view.addSubview(retryButton)

        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        loadingIndicator.hidesWhenStopped = true
        view.addSubview(loadingIndicator)

        let tableHeight = tableView.heightAnchor.constraint(equalToConstant: Self.emptyTableHeight)
        tableHeightConstraint = tableHeight
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableHeight,
            tableView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySheetChrome.listBottomPadding),

            emptyLabel.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.xxxl),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.xxxl),

            loadingIndicator.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),

            retryButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            retryButton.topAnchor.constraint(equalTo: emptyLabel.bottomAnchor, constant: BearySpace.lg),
        ])
        updateHeaderView()
        updateFooterView()
    }

    /// 表头是表的一部分：表单展开／收起改高度后重挂一次，表才认新高。
    /// 只在高度真变时重挂——无条件重挂会把表滚回顶部。
    private func updateHeaderView() {
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : 375
        headerView.frame = CGRect(x: 0, y: 0, width: width, height: 0)
        headerView.setNeedsLayout()
        headerView.layoutIfNeeded()
        let height = ceil(headerView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height)
        headerView.frame.size.height = height
        guard abs(height - lastHeaderHeight) > 0.5 else { return }
        lastHeaderHeight = height
        tableView.tableHeaderView = headerView
    }

    private func updateFooterView() {
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : 375
        let footer = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 0))
        footer.addSubview(footerLabel)
        NSLayoutConstraint.activate([
            footerLabel.topAnchor.constraint(equalTo: footer.topAnchor, constant: BearySpace.lg),
            footerLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: BearySpace.xxxl),
            footerLabel.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -BearySpace.xxxl),
            footerLabel.bottomAnchor.constraint(equalTo: footer.bottomAnchor, constant: -BearySpace.sm),
        ])
        footer.setNeedsLayout()
        footer.layoutIfNeeded()
        let height = footer.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        footer.frame.size.height = ceil(height)
        tableView.tableFooterView = footer
    }

    @objc private func retryTapped() {
        loadWishes()
    }

    @objc private func startTapped() {
        setFormOpen(!isFormOpen)
        if isFormOpen {
            formView.focusTitle()
        }
    }

    private func setFormOpen(_ open: Bool) {
        guard isFormOpen != open else { return }
        isFormOpen = open
        if !open {
            view.endEditing(true)
            formView.reset()
        }
        startButton.setTitle(
            NSLocalizedString(open ? "wishwall.collapse" : "wishwall.start", comment: ""),
            for: .normal
        )
        let changes = {
            self.formView.isHidden = !open
            self.updateHeaderView()
            self.view.layoutIfNeeded()
        }
        if UIAccessibility.isReduceMotionEnabled {
            changes()
        } else {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: changes)
        }
        updatePreferredContentSize()
    }

    private func loadWishes() {
        guard !isLoading else { return }
        isLoading = true
        loadFailed = false
        loadingIndicator.startAnimating()
        refreshEmptyState()
        BearyWishWallAPI.fetchWishes { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isLoading = false
                self.loadingIndicator.stopAnimating()
                switch result {
                case .success(let wishes):
                    self.loadFailed = false
                    self.wishes = wishes
                case .failure:
                    self.loadFailed = true
                    self.wishes = []
                }
                self.refreshEmptyState()
                self.tableView.reloadData()
                self.updateTableHeight()
            }
        }
    }

    private func refreshEmptyState() {
        if isLoading {
            emptyLabel.isHidden = true
            retryButton.isHidden = true
        } else if loadFailed {
            emptyLabel.text = NSLocalizedString("wishwall.load_failed", comment: "")
            emptyLabel.isHidden = false
            retryButton.isHidden = false
        } else if wishes.isEmpty {
            emptyLabel.text = NSLocalizedString("wishwall.empty", comment: "")
            emptyLabel.isHidden = false
            retryButton.isHidden = true
        } else {
            emptyLabel.isHidden = true
            retryButton.isHidden = true
        }
    }

    private func updateTableHeight() {
        let height: CGFloat
        if loadFailed {
            height = Self.emptyTableHeight + BearySpace.lg + BearyButton.retryPageStyle.height
        } else if wishes.isEmpty {
            height = Self.emptyTableHeight
        } else {
            tableView.layoutIfNeeded()
            height = min(tableView.contentSize.height, Self.maxTableHeight)
        }
        if tableHeightConstraint?.constant != height {
            tableHeightConstraint?.constant = height
        }
    }

    private func submitWish(title: String, detail: String) {
        if title.isEmpty {
            formView.showError(NSLocalizedString("wishwall.error_empty_title", comment: ""))
            return
        }
        if title.count > BearyWishWallFormView.titleMaxLength || detail.count > BearyWishWallFormView.detailMaxLength {
            formView.showError(NSLocalizedString("wishwall.error_length", comment: ""))
            return
        }
        formView.hideError()
        formView.setSubmitting(true)
        BearyWishWallAPI.createWish(title: title, detail: detail) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.formView.setSubmitting(false)
                switch result {
                case .success:
                    self.formView.reset()
                    self.setFormOpen(false)
                    BearyToast.show(in: self.view, message: NSLocalizedString("wishwall.toast_published", comment: ""))
                    self.loadWishes()
                case .failure(let error):
                    switch error {
                    case .rateLimited:
                        self.formView.showError(NSLocalizedString("wishwall.error_rate_limited", comment: ""))
                    case .badWish:
                        self.formView.showError(NSLocalizedString("wishwall.error_length", comment: ""))
                    default:
                        self.formView.showError(NSLocalizedString("wishwall.error_publish_failed", comment: ""))
                    }
                }
            }
        }
    }

    /// 投票：网页版逻辑——再点同票取消、点按即改数、失败回滚、每条同时只一个请求在途。
    private func vote(wish: BearyWish, target: Int) {
        guard !voteBusyWishIds.contains(wish.id) else { return }
        guard let row = wishes.firstIndex(where: { $0.id == wish.id }) else { return }
        let next = (wishes[row].myVote == target) ? 0 : target
        let prevVote = wishes[row].myVote
        let prevUp = wishes[row].upCount
        let prevDown = wishes[row].downCount
        applyVoteState(row: row, next: next)
        voteBusyWishIds.insert(wish.id)
        tableView.reloadRows(at: [IndexPath(row: row, section: 0)], with: .none)
        BearyWishWallAPI.vote(wishId: wish.id, vote: next) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.voteBusyWishIds.remove(wish.id)
                guard let row = self.wishes.firstIndex(where: { $0.id == wish.id }) else { return }
                switch result {
                case .success(let response):
                    self.wishes[row].upCount = response.up ?? self.wishes[row].upCount
                    self.wishes[row].downCount = response.down ?? self.wishes[row].downCount
                    if let myVote = response.myVote {
                        self.wishes[row].myVote = (myVote == 1 || myVote == -1) ? myVote : nil
                    } else {
                        self.wishes[row].myVote = nil
                    }
                case .failure(let error):
                    self.wishes[row].myVote = prevVote
                    self.wishes[row].upCount = prevUp
                    self.wishes[row].downCount = prevDown
                    switch error {
                    case .rateLimited:
                        BearyToast.show(in: self.view, message: NSLocalizedString("wishwall.error_rate_limited", comment: ""))
                    case .wishClosed:
                        BearyToast.show(in: self.view, message: NSLocalizedString("wishwall.toast_wish_closed", comment: ""))
                        // 愿望已完成：重拉一次，卡片翻成已完成态（网页版只 toast，本处多做一步）。
                        self.loadWishes()
                    default:
                        BearyToast.show(in: self.view, message: NSLocalizedString("wishwall.toast_vote_failed", comment: ""))
                    }
                }
                self.tableView.reloadRows(at: [IndexPath(row: row, section: 0)], with: .none)
            }
        }
    }

    /// 乐观改数（网页版 applyVoteState 同款）：先撤旧票、再计新票。
    private func applyVoteState(row: Int, next: Int) {
        let prev = wishes[row].myVote ?? 0
        if prev == 1 { wishes[row].upCount = max(0, wishes[row].upCount - 1) }
        if prev == -1 { wishes[row].downCount = max(0, wishes[row].downCount - 1) }
        if next == 1 { wishes[row].upCount += 1 }
        if next == -1 { wishes[row].downCount += 1 }
        wishes[row].myVote = next == 0 ? nil : next
    }

    /// 停靠键盘顶升：只改滚动区底边距（BearySheetKeyboardAvoidance 口径），
    /// 表单被键盘盖住时把表滚上去，让发布钮露出来。
    private func adjustForKeyboard(_ keyboardTop: CGFloat?) {
        let overlap: CGFloat
        if let keyboardTop {
            overlap = max(0, view.bounds.height - keyboardTop)
        } else {
            overlap = 0
        }
        tableView.contentInset.bottom = overlap
        tableView.scrollIndicatorInsets.bottom = overlap
        guard overlap > 0, isFormOpen else { return }
        let headerBottom = headerView.frame.maxY - tableView.contentOffset.y
        let visibleBottom = tableView.bounds.height - overlap
        if headerBottom > visibleBottom {
            let target = tableView.contentOffset.y + (headerBottom - visibleBottom) + BearySpace.sm
            tableView.setContentOffset(CGPoint(x: 0, y: target), animated: BearyMotion.animated(true))
        }
    }
}

// MARK: - UITableViewDataSource / UITableViewDelegate

extension BearyWishWallViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        wishes.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "BearyWishWallCell", for: indexPath) as? BearyWishWallCell else {
            return UITableViewCell()
        }
        let wish = wishes[indexPath.row]
        cell.configure(
            with: wish,
            isExpanded: expandedWishIds.contains(wish.id),
            isVoteBusy: voteBusyWishIds.contains(wish.id),
            tableWidth: tableView.bounds.width
        )
        cell.onVote = { [weak self] target in
            guard let self else { return }
            self.vote(wish: wish, target: target)
        }
        cell.onToggleExpand = { [weak self] in
            guard let self else { return }
            if self.expandedWishIds.contains(wish.id) {
                self.expandedWishIds.remove(wish.id)
            } else {
                self.expandedWishIds.insert(wish.id)
            }
            self.tableView.reloadRows(at: [indexPath], with: .none)
            self.updateTableHeight()
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }
}
