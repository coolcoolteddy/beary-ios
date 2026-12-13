import UIKit

// ===== 日记本列表（2026-12-06 Li 定，本地优先改造）=====
// 入口：时间线头栏「日记本」钮。行点按进本内日记列表（同 nav 内 push，
// 不是新 modal）；左滑行动作：重命名／删除（删本只清映射，日记回未分类）。
// 封面只裁不新画：见 BearyDiaryBookCoverView。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

/// 本内日记的筛选口径：全部／未分类／某一本。
enum BearyDiaryBookFilter {
    case all
    case uncategorized
    case book(BearyDiaryBook)
}

/// 封面缩略图：景深 13 款在书格／列表里嵌真 ProfileCoverView 走陀螺仪
/// 视差（2026-12-13 Li 真机报选了景深封面没重力感应——此前只贴静态
/// 海报）；选择网格里只有选中格开视差，其余格贴海报防图集全幅解码爆内存。
/// 万圣节／春节两款走节日墙纸视图（视差开时动画同开）；默认档纯底色占位。
/// 本视图永不吃点按：它常作按钮／行子视图，普通 UIView 子视图会吞掉
/// 按钮 touchUpInside（新建日记本格点虚线框无反应同根因）。
final class BearyDiaryBookCoverView: UIView {

    private let imageView: UIImageView = {
        let viewValue = UIImageView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.contentMode = .scaleAspectFill
        viewValue.clipsToBounds = true
        return viewValue
    }()

    private var wallpaperPreview: UIView?
    private var depthPreview: ProfileCoverView?
    private var depthPreviewTheme: ProfileCoverTheme?

    /// 当前在显本的身份（本 id＋封面 key／文件名）：异步下载完成时核对，
    /// 复用错位（旧本的图贴到新本上）直接丢弃。
    private var coverIdentity: String?

    /// 封面海报原图（只建对象不解码；52pt 级小图，解码量可忽略）。
    /// 有海报的 13 款走 <theme>-poster.png；默认／万圣节／春节无海报，返回 nil，
    /// 调用方按主题走纯底色占位或节日墙纸静态缩略图。
    static func posterImage(for theme: BearyProfileViewController.FestivalTheme) -> UIImage? {
        guard theme.coverTheme != nil else { return nil }
        guard let url = Bundle.main.url(forResource: theme.rawValue + "-poster", withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = BearyColors.surface2
        clipsToBounds = true
        layer.cornerRadius = BearyCorners.single
        isUserInteractionEnabled = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// 只清本视图自己挂的动态预览，不动调用方加进来的子视图（如新建行的加号图）。
    private func clearDynamicPreview() {
        wallpaperPreview?.removeFromSuperview()
        wallpaperPreview = nil
        depthPreview?.removeFromSuperview()
        depthPreview = nil
        depthPreviewTheme = nil
    }

    private func pinToEdges(_ preview: UIView) {
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.isUserInteractionEnabled = false
        addSubview(preview)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: topAnchor),
            preview.bottomAnchor.constraint(equalTo: bottomAnchor),
            preview.leadingAnchor.constraint(equalTo: leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    /// parallax 开时景深款嵌真 ProfileCoverView（共享陀螺仪驱动、减动效
    /// 自动静止、无陀螺仪降级静止），墙纸款开动画；关时只贴静态海报。
    func configure(theme: BearyProfileViewController.FestivalTheme, parallax: Bool = false) {
        if parallax, let coverTheme = theme.coverTheme {
            if depthPreviewTheme == coverTheme, depthPreview != nil { return }
            clearDynamicPreview()
            imageView.image = nil
            let preview = ProfileCoverView(theme: coverTheme)
            pinToEdges(preview)
            depthPreview = preview
            depthPreviewTheme = coverTheme
            return
        }
        clearDynamicPreview()
        imageView.image = nil
        if let poster = Self.posterImage(for: theme) {
            imageView.image = poster
            return
        }
        if let wallpaperTheme = theme.wallpaperTheme {
            // 节日墙纸款：与景深选择页缩略图同款；起不来时留纯底色占位，不拦点按。
            if let preview = try? BearyFestivalWallpaperView(theme: wallpaperTheme) {
                preview.isAnimationEnabled = parallax
                pinToEdges(preview)
                wallpaperPreview = preview
            }
        }
    }

    /// 自定义封面：图片优先、纯色其次、主题再次、默认纯底色占位；
    /// 图片文件读不到时退回纯色／主题，不拦点按。
    /// 本地无图但有远端 key 时按 key 下载（走日记图现成加载器），成功落盘
    /// 成本地封面文件再显示；失败留纯色／主题占位，不亮失败态。
    func configure(book: BearyDiaryBook, accountId: Int) {
        clearDynamicPreview()
        imageView.image = nil
        backgroundColor = BearyColors.surface2
        coverIdentity = book.id + "|" + (book.customCoverImageKey ?? book.customCoverImageFileName ?? "")
        if let fileName = book.customCoverImageFileName,
           let data = BearyDiaryBookStore.loadCoverImageData(accountId: accountId, fileName: fileName),
           let image = UIImage(data: data) {
            imageView.image = image
            return
        }
        if let key = book.customCoverImageKey, let url = BearyImageURLs.imageURL(key: key, thumb: false) {
            let identity = coverIdentity
            BearyImageLoader.shared.fetchRawData(url: url) { [weak self] data in
                // 回调在后台队列：这里只做解码与落盘，不碰视图（身份核对只在
                // 主线程做，不跨线程读 coverIdentity）。
                guard let data = data, let image = UIImage(data: data) else { return }
                // 落盘前再核一次：本的 key 若已变（远端合并且／本地又换图），
                // 这份旧图不再写盘；本已删也不写。
                let currentKey = BearyDiaryBookStore.loadBooks(accountId: accountId).first(where: { $0.id == book.id })?.customCoverImageKey
                guard currentKey == key else { return }
                guard let fileName = BearyDiaryBookStore.saveCoverImage(accountId: accountId, bookId: book.id, data: data) else { return }
                _ = BearyDiaryBookStore.setCoverImageFileName(accountId: accountId, bookId: book.id, fileName: fileName)
                DispatchQueue.main.async {
                    guard let self = self, self.coverIdentity == identity else { return }
                    self.clearDynamicPreview()
                    self.imageView.image = image
                }
            }
        }
        if let hex = book.customCoverColorHex, let color = Self.color(fromHex: hex) {
            backgroundColor = color
            return
        }
        configure(theme: BearyProfileViewController.FestivalTheme(rawValue: book.coverTheme) ?? .none, parallax: true)
    }

    /// 编辑页自定义图片格：直接贴待存图片（未落盘）。
    func configure(image: UIImage) {
        clearDynamicPreview()
        backgroundColor = BearyColors.surface2
        imageView.image = image
    }

    /// 编辑页自定义纯色格：整格纯色。
    func configure(color: UIColor) {
        clearDynamicPreview()
        imageView.image = nil
        backgroundColor = color
    }

    /// #RRGGBB → UIColor；格式不对返回 nil（调用方退回主题封面）。
    static func color(fromHex hex: String) -> UIColor? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let red = CGFloat((value >> 16) & 0xFF) / 255
        let green = CGFloat((value >> 8) & 0xFF) / 255
        let blue = CGFloat(value & 0xFF) / 255
        return UIColor(red: red, green: green, blue: blue, alpha: 1)
    }

    /// UIColor → #RRGGBB（自定义纯色存模型用；取整到最近的整数通道）。
    static func hexString(from color: UIColor) -> String {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        if color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            return String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
        }
        guard let components = color.cgColor.components, components.count >= 2 else { return "#000000" }
        if components.count == 2 {
            let white = Int((components[0] * 255).rounded())
            return String(format: "#%02X%02X%02X", white, white, white)
        }
        let r = Int((components[0] * 255).rounded())
        let g = Int((components[1] * 255).rounded())
        let b = Int((components[2] * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

/// 日记本行：封面缩略图＋本名＋篇数， disclosure 指示进本内列表。
private final class BearyDiaryBookCell: UITableViewCell {

    let coverView = BearyDiaryBookCoverView()
    private let nameLabel = UILabel()
    private let countLabel = UILabel()
    private let plusImageView: UIImageView = {
        let viewValue = UIImageView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.image = BearyIconImages.image(named: "icon_plus", pointSize: 24)
        viewValue.tintColor = BearyColors.ink
        viewValue.contentMode = .scaleAspectFit
        viewValue.isHidden = true
        return viewValue
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .default
        accessoryType = .disclosureIndicator
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = BearyDynamicType.secondaryFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = BearyColors.ink
        nameLabel.numberOfLines = 1
        nameLabel.lineBreakMode = .byTruncatingTail
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = BearyDynamicType.captionFont()
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = BearyColors.gray
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        // 审查批3-17：整行合并朗读（封面/名称/篇数不再分开停靠）；字号与图标待预览。
        coverView.isAccessibilityElement = false
        nameLabel.isAccessibilityElement = false
        countLabel.isAccessibilityElement = false
        plusImageView.isAccessibilityElement = false
        let textStack = UIStackView(arrangedSubviews: [nameLabel, countLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.alignment = .leading
        contentView.addSubview(coverView)
        coverView.addSubview(plusImageView)
        NSLayoutConstraint.activate([
            plusImageView.centerXAnchor.constraint(equalTo: coverView.centerXAnchor),
            plusImageView.centerYAnchor.constraint(equalTo: coverView.centerYAnchor),
            plusImageView.widthAnchor.constraint(equalToConstant: 24),
            plusImageView.heightAnchor.constraint(equalToConstant: 24),
        ])
        contentView.addSubview(textStack)
        NSLayoutConstraint.activate([
            coverView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: BearySpace.lg),
            coverView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            coverView.widthAnchor.constraint(equalToConstant: 48),
            coverView.heightAnchor.constraint(equalToConstant: 48),
            textStack.leadingAnchor.constraint(equalTo: coverView.trailingAnchor, constant: BearySpace.md),
            textStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -BearySpace.sm),
            textStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: BearySpace.md),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -BearySpace.md),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func configure(name: String, count: Int, book: BearyDiaryBook?, accountId: Int) {
        nameLabel.text = name
        countLabel.text = String(format: NSLocalizedString("books.count", comment: ""), count)
        accessibilityLabel = String(
            format: NSLocalizedString("collections.row_accessibility_format", comment: ""),
            name, countLabel.text ?? "")
        countLabel.isHidden = false
        plusImageView.isHidden = true
        if let book = book {
            coverView.configure(book: book, accountId: accountId)
        } else {
            coverView.configure(theme: .none)
        }
    }

    /// 新建行：只留加号＋名字，不挂篇数。
    func configureCreate(name: String) {
        nameLabel.text = name
        accessibilityLabel = name
        countLabel.isHidden = true
        plusImageView.isHidden = false
        coverView.configure(theme: .none)
    }
}

final class BearyDiaryBooksViewController: UIViewController {

    /// 行点按：进本内日记列表（容器在同 nav 内 push）。
    var onOpenBook: ((BearyDiaryBookFilter) -> Void)?
    /// 根页返回走容器（关整个日记本 modal）。
    var onBack: (() -> Void)?

    private lazy var topBarView: BearyTopBar = {
        BearyTopBar(title: NSLocalizedString("books.title", comment: ""), onBack: { [weak self] in
            self?.backButtonTapped()
        })
    }()

    private let tableView = UITableView(frame: .zero, style: .plain)

    private var books: [BearyDiaryBook] = []
    private var assignments: [String: String] = [:]
    private var totalCount = 0
    private var uncategorizedCount = 0
    /// 当前账号 id（reload 时取，供行封面读本地自定义图片）。
    private var accountId = -1

    /// iPad 600 列上限约束（宽 ≥821 才激活，开关在 viewDidLayoutSubviews；标签页同款）。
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
        tableView.estimatedRowHeight = 72
        tableView.register(BearyDiaryBookCell.self, forCellReuseIdentifier: "BearyDiaryBookCell")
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
        // 从本内列表回来时篇数可能变了（删篇／新写），重算一次。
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
        self.accountId = accountId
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
        uncategorizedCount = totalCount - bookCounts.values.reduce(0, +)
        countsByBookId = bookCounts
        tableView.reloadData()
    }

    private var countsByBookId: [String: Int] = [:]

    private enum Row {
        case all
        case uncategorized
        case book(BearyDiaryBook)
        case create
    }

    private var rows: [Row] {
        var result: [Row] = [.all, .uncategorized]
        result.append(contentsOf: books.map({ Row.book($0) }))
        result.append(.create)
        return result
    }

    private func presentEditSheet(book: BearyDiaryBook?) {
        // 日记本免费默认本外 1 本、Plus 不限：超额只冻结新建，
        // 存量本照常看/改/删。
        if book == nil, books.count >= BearyPlusGate.freeDiaryBookLimit,
           !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            BearyPlusGate.presentPlusPage(from: self)
            return
        }
        // 不再 presented 非空就静默 return 吞点按：BearySystemSheet.present
        // 自走呈现链顶、退场中补弹；链顶已是编辑 sheet 时才拦连点叠弹。
        guard !(BearyPlusGate.topPresenter(from: self) is BearyDiaryBookEditViewController) else { return }
        let sheet = BearyDiaryBookEditViewController(book: book)
        sheet.onSaved = { [weak self] _ in
            self?.reload()
        }
        BearySystemSheet.present(sheet, from: self)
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
}

extension BearyDiaryBooksViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "BearyDiaryBookCell", for: indexPath) as? BearyDiaryBookCell else {
            return UITableViewCell()
        }
        switch rows[indexPath.row] {
        case .all:
            cell.configure(name: NSLocalizedString("books.all", comment: ""), count: totalCount, book: nil, accountId: accountId)
            cell.accessoryType = .disclosureIndicator
        case .uncategorized:
            cell.configure(name: NSLocalizedString("books.uncategorized", comment: ""), count: uncategorizedCount, book: nil, accountId: accountId)
            cell.accessoryType = .disclosureIndicator
        case .book(let book):
            cell.configure(name: book.name, count: countsByBookId[book.id] ?? 0, book: book, accountId: accountId)
            cell.accessoryType = .disclosureIndicator
        case .create:
            cell.configureCreate(name: NSLocalizedString("books.create", comment: ""))
            cell.accessoryType = .none
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch rows[indexPath.row] {
        case .all:
            onOpenBook?(.all)
        case .uncategorized:
            onOpenBook?(.uncategorized)
        case .book(let book):
            onOpenBook?(.book(book))
        case .create:
            presentEditSheet(book: nil)
        }
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard case .book(let book) = rows[indexPath.row] else { return nil }
        let delete = UIContextualAction(style: .destructive, title: NSLocalizedString("books.delete", comment: "")) { [weak self] _, _, completion in
            self?.confirmDelete(book: book)
            completion(true)
        }
        let rename = UIContextualAction(style: .normal, title: NSLocalizedString("books.rename", comment: "")) { [weak self] _, _, completion in
            self?.presentEditSheet(book: book)
            completion(true)
        }
        return UISwipeActionsConfiguration(actions: [delete, rename])
    }
}
