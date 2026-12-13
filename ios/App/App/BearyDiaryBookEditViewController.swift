import PhotosUI
import UIKit

// ===== 新建／重命名日记本（2026-12-06 Li 定，本地优先改造）=====
// 底部 sheet：名字输入框＋封面网格（自定义图片、自定义纯色在前，16 款
// 封面主题在后，只裁不新画，见 BearyDiaryBookCoverView）＋保存钮。
// 自定义图片走系统图片选择器（编辑资料同款 PHPicker）＋ Mantis 固定 1:1
// 裁剪（App 唯一裁剪实现），缩到 512px 存本地；保存后后台上传 R2 拿 key
// 随本同步（失败不拦保存，下轮同步自愈）；自定义纯色走系统颜色选择器，
// #RRGGBB 存模型，随本同步。
// 输入框在页面里竖滚，与 Messages 同款标准做法；键盘升起时只垫 scrollView 底 inset。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

final class BearyDiaryBookEditViewController: UIViewController, BearySystemSheetSizing {

    /// 保存成功后回调（新建时回新本，重命名时回改后本）。
    var onSaved: ((BearyDiaryBook) -> Void)?

    /// 自定义封面图存盘边长（px）与 JPEG 质量。
    private static let coverImagePixelSize: CGFloat = 512
    private static let coverImageJPEGQuality: CGFloat = 0.85

    /// 封面选择：自定义图片／自定义纯色／16 款主题之一。
    private enum CoverChoice: Equatable {
        case customImage
        case customColor
        case theme(BearyProfileViewController.FestivalTheme)
    }

    private let editingBook: BearyDiaryBook?
    private var selectedTheme: BearyProfileViewController.FestivalTheme
    /// 当前封面选择；选主题时才改 selectedTheme，选自定义时 selectedTheme
    /// 留作兜底（图片文件丢了时退回该主题封面，同步也只推它）。
    private var selectedChoice: CoverChoice
    /// 待存自定义图片（选图后裁好、未落盘）；nil = 未选或已清掉。
    private var pendingCoverImage: UIImage?
    /// 待存图是否由本次选图新裁出（是才在保存后上传拿 key；只改名未重选图时
    /// 沿用旧 key，不重传）。
    private var pendingCoverImageChanged = false
    /// 待存自定义纯色（#RRGGBB）；nil = 未选或已清掉。
    private var pendingCoverColorHex: String?
    /// Mantis 裁剪回调转接（delegate 是 weak，须强持有到回调跑完）。
    private var mantisCropHandler: BearyMantisCropHandler?
    /// 待裁剪原图与选图退场门（两者都齐才呈现裁剪页，防退场中 presented 检查误杀）。
    private var pickedCoverImage: UIImage?
    private var coverPickerDismissed = false

    /// 封面选项：自定义图片、自定义纯色在前，16 款主题在后。
    private var coverChoices: [CoverChoice] {
        var choices: [CoverChoice] = [.customImage, .customColor]
        for rawValue in BearyDiaryBookStore.allThemeRawValues {
            choices.append(.theme(BearyProfileViewController.FestivalTheme(rawValue: rawValue) ?? .none))
        }
        return choices
    }

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let titleLabel = UILabel()
    private let nameField = UITextField()
    private let coverLabel = UILabel()
    private let collectionView: UICollectionView
    private let saveButton: BearyButton

    private var lastPreferredSheetHeight: CGFloat = 0
    private var pendingSheetHeight: CGFloat?

    init(book: BearyDiaryBook?) {
        self.editingBook = book
        self.selectedTheme = BearyProfileViewController.FestivalTheme(rawValue: book?.coverTheme ?? "") ?? .none
        if book?.customCoverImageFileName != nil {
            self.selectedChoice = .customImage
            let accountId = SessionManager.shared.currentUser?.id ?? -1
            if let fileName = book?.customCoverImageFileName,
               let data = BearyDiaryBookStore.loadCoverImageData(accountId: accountId, fileName: fileName) {
                self.pendingCoverImage = UIImage(data: data)
            }
        } else if let hex = book?.customCoverColorHex, hex.isEmpty == false {
            self.selectedChoice = .customColor
            self.pendingCoverColorHex = hex
        } else {
            self.selectedChoice = .theme(self.selectedTheme)
        }
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = BearySpace.sm
        layout.minimumLineSpacing = BearySpace.sm
        layout.sectionInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        self.saveButton = BearyButton.make(style: .primaryPill(.ink), title: NSLocalizedString("books.save", comment: ""))
        super.init(nibName: nil, bundle: nil)
        nameField.text = book?.name
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        buildLayout()
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        updatePreferredSheetHeight()
        updateSaveEnabled()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateGridItemSize()
        updatePreferredSheetHeight()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        flushPendingSheetHeight()
        nameField.becomeFirstResponder()
    }

    private func buildLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.delaysContentTouches = false
        view.addSubview(scrollView)
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.spacing = BearySpace.md
        stackView.alignment = .fill
        scrollView.addSubview(stackView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        BearySheetChrome.configureTitle(titleLabel)
        titleLabel.textAlignment = .center
        titleLabel.text = editingBook == nil ? NSLocalizedString("books.create", comment: "") : NSLocalizedString("books.rename", comment: "")

        // 审查批3-32：走字段工厂，字体传原 diaryBodyFont 保缩放曲线；
        // 底色/圆角/左右垫片仍本页自有（工厂不碰容器外观）。
        BearyFormField.configure(
            nameField,
            placeholder: NSLocalizedString("books.name_placeholder", comment: ""),
            font: BearyDynamicType.diaryBodyFont(),
            returnKeyType: .done,
            delegate: self,
            changeTarget: self,
            changeAction: #selector(nameChanged))
        nameField.backgroundColor = BearyColors.surface2
        nameField.layer.cornerRadius = BearyCorners.single
        // polish-p4-6：输入框绑读屏标签（占位文案同款 key）。
        nameField.accessibilityLabel = NSLocalizedString("books.name_placeholder", comment: "")
        nameField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: BearySpace.lg, height: 0))
        nameField.leftViewMode = .always
        nameField.rightView = UIView(frame: CGRect(x: 0, y: 0, width: BearySpace.lg, height: 0))
        nameField.rightViewMode = .always

        coverLabel.translatesAutoresizingMaskIntoConstraints = false
        coverLabel.font = BearyDynamicType.secondaryFont()
        coverLabel.adjustsFontForContentSizeCategory = true
        coverLabel.textColor = BearyColors.ink
        coverLabel.text = NSLocalizedString("books.cover", comment: "")

        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isScrollEnabled = false
        collectionView.register(BearyDiaryBookCoverCell.self, forCellWithReuseIdentifier: "BearyDiaryBookCoverCell")

        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.addTarget(self, action: #selector(didTapSave), for: .touchUpInside)
        saveButton.bearyAddPressFeedback()

        stackView.addArrangedSubview(titleLabel)
        stackView.addArrangedSubview(nameField)
        stackView.addArrangedSubview(coverLabel)
        stackView.addArrangedSubview(collectionView)
        stackView.addArrangedSubview(saveButton)
        stackView.setCustomSpacing(BearySpace.xl, after: nameField)
        stackView.setCustomSpacing(BearySpace.xl, after: collectionView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: BearySpace.lg),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -BearySpace.xl),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: BearySpace.xl),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -BearySpace.xl),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -BearySpace.xl * 2),
            // polish-p4-6：格高是最小高，大字号下随字长高不裁字。
            nameField.heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
            saveButton.heightAnchor.constraint(equalToConstant: BearyButtonStyle.primaryPill(.ink).height),
        ])
        collectionViewHeightConstraint = collectionView.heightAnchor.constraint(equalToConstant: 0)
        collectionViewHeightConstraint?.isActive = true
    }

    private var collectionViewHeightConstraint: NSLayoutConstraint?

    /// 4 列网格：格宽随 sheet 宽走，格高＝格宽＋标题行；总高随列数重算。
    private func updateGridItemSize() {
        guard let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let width = collectionView.bounds.width
        guard width > 0 else { return }
        let columns: CGFloat = 4
        let interitemSpacing = layout.minimumInteritemSpacing
        let lineSpacing = layout.minimumLineSpacing
        let itemWidth = (width - interitemSpacing * (columns - 1)) / columns
        guard itemWidth > 0 else { return }
        // polish-p4-6：标题行高随字号（正常档仍为 xxl，视觉不变；
        // 大字号下按 caption 行高＋xs 撑开，主题名不裁）。
        let titleRowHeight = max(BearySpace.xxl, ceil(BearyDynamicType.captionFont().lineHeight) + BearySpace.xs)
        layout.itemSize = CGSize(width: itemWidth, height: itemWidth + titleRowHeight)
        let rows = ceil(CGFloat(coverChoices.count) / columns)
        let height = rows * (itemWidth + titleRowHeight) + lineSpacing * (rows - 1)
        if collectionViewHeightConstraint?.constant != height {
            collectionViewHeightConstraint?.constant = height
        }
    }

    @objc private func nameChanged() {
        updateSaveEnabled()
    }

    private func updateSaveEnabled() {
        let trimmed = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        saveButton.isEnabled = !trimmed.isEmpty
        // polish-p4-6：保存禁用时读屏说明原因（复用占位 key，不新增文案）。
        saveButton.accessibilityHint = saveButton.isEnabled
            ? nil
            : NSLocalizedString("books.name_placeholder", comment: "")
    }

    @objc private func didTapSave() {
        let name = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        if let book = editingBook {
            saveEditedBook(book, name: name, accountId: accountId)
        } else {
            saveNewBook(name: name, accountId: accountId)
        }
    }

    /// 重命名：按当前选择定自定义字段；自定义图片先落盘再改记录，
    /// 落盘失败留旧图、不拦保存（封面退回主题／纯色兜底）。
    /// 新裁的图保存后后台上传拿 R2 key、补写进本随同步走；上传失败
    /// key 留空，本地封面照常用，下轮同步自愈重传。
    private func saveEditedBook(_ book: BearyDiaryBook, name: String, accountId: Int) {
        var fileName = book.customCoverImageFileName
        var key = book.customCoverImageKey
        var hex = book.customCoverColorHex
        var coverData: Data?
        switch selectedChoice {
        case .customImage:
            if let image = pendingCoverImage, let data = image.jpegData(compressionQuality: Self.coverImageJPEGQuality) {
                if let saved = BearyDiaryBookStore.saveCoverImage(accountId: accountId, bookId: book.id, data: data) {
                    fileName = saved
                    // 本次新裁的图才重传拿 key；只改名未重选图时沿用旧 key。
                    if pendingCoverImageChanged {
                        key = nil
                        coverData = data
                    }
                }
            }
            hex = nil
        case .customColor:
            hex = pendingCoverColorHex ?? book.customCoverColorHex
            fileName = nil
            key = nil
        case .theme(let theme):
            selectedTheme = theme
            fileName = nil
            hex = nil
            key = nil
        }
        guard BearyDiaryBookStore.renameBook(accountId: accountId, bookId: book.id, name: name, coverTheme: selectedTheme.rawValue, customCoverImageFileName: fileName, customCoverImageKey: key, customCoverColorHex: hex) else {
            BearyToast.show(in: view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            return
        }
        var updated = book
        updated.name = name
        updated.coverTheme = selectedTheme.rawValue
        updated.customCoverImageFileName = fileName
        updated.customCoverImageKey = key
        updated.customCoverColorHex = hex
        if let data = coverData {
            uploadCoverImageKey(data: data, bookId: book.id, fileName: fileName)
        }
        dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            self?.onSaved?(updated)
        }
    }

    /// 新裁的封面图后台上传拿 key、补写进本（改名即刷新 updatedAt、记一笔，
    /// 同步随即把 key 推上服务端）。上传失败不做任何事：本地封面照常用，
    /// 下轮同步轮次自愈重传；期间本被删／封面又被换掉时也不写（按当前本核对）。
    private func uploadCoverImageKey(data: Data, bookId: String, fileName: String?) {
        BearyBookSync.uploadCoverImageData(data) { uploadedKey in
            guard let uploadedKey = uploadedKey else { return }
            let accountId = SessionManager.shared.currentUser?.id ?? -1
            guard let current = BearyDiaryBookStore.loadBooks(accountId: accountId).first(where: { $0.id == bookId }),
                  current.customCoverImageFileName == fileName else { return }
            _ = BearyDiaryBookStore.renameBook(accountId: accountId, bookId: bookId, name: current.name, coverTheme: current.coverTheme, customCoverImageFileName: current.customCoverImageFileName, customCoverImageKey: uploadedKey, customCoverColorHex: current.customCoverColorHex)
        }
    }

    /// 新建：先建本再贴自定义图片（文件名取本 id）；贴图失败本还在，
    /// 封面退回主题兜底。
    private func saveNewBook(name: String, accountId: Int) {
        let hex: String?
        if case .customColor = selectedChoice {
            hex = pendingCoverColorHex
        } else {
            hex = nil
        }
        guard var created = BearyDiaryBookStore.createBook(accountId: accountId, name: name, coverTheme: selectedTheme.rawValue, customCoverColorHex: hex) else {
            BearyToast.show(in: view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            return
        }
        if case .customImage = selectedChoice,
           let image = pendingCoverImage,
           let data = image.jpegData(compressionQuality: Self.coverImageJPEGQuality),
           let saved = BearyDiaryBookStore.saveCoverImage(accountId: accountId, bookId: created.id, data: data),
           BearyDiaryBookStore.renameBook(accountId: accountId, bookId: created.id, name: name, coverTheme: selectedTheme.rawValue, customCoverImageFileName: saved, customCoverColorHex: nil) {
            created.customCoverImageFileName = saved
            // 新图后台上传拿 key（同重命名口径：失败不拦、同步自愈）。
            uploadCoverImageKey(data: data, bookId: created.id, fileName: saved)
        }
        dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            self?.onSaved?(created)
        }
    }

    // MARK: - 自定义封面选择器

    /// 自定义图片：系统图片选择器（编辑资料同款 PHPicker）；选后按封面方形
    /// 中心裁切、缩到 512px 存待存图，选好才切到自定义图片档，取消不动。
    private func presentCoverImagePicker() {
        guard presentedViewController == nil else { return }
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    /// 自定义纯色：系统颜色选择器；点完成才切到自定义纯色档，取消不动。
    private func presentCoverColorPicker() {
        guard presentedViewController == nil else { return }
        let picker = UIColorPickerViewController()
        if let hex = pendingCoverColorHex ?? editingBook?.customCoverColorHex,
           let color = BearyDiaryBookCoverView.color(fromHex: hex) {
            picker.selectedColor = color
        }
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    /// 封面是方形：Mantis 已按 1:1 裁好，这里只缩到 512px；方向跟原图走。
    private static func resizedCoverImage(_ image: UIImage) -> UIImage? {
        guard image.cgImage != nil else { return nil }
        let targetSize = CGSize(width: coverImagePixelSize, height: coverImagePixelSize)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    // MARK: - 键盘避让（反馈页／邀请页同口径：只垫底 inset，不动布局）

    @objc private func keyboardWillShow(_ note: Notification) {
        guard let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let frameInView = view.convert(value.cgRectValue, from: nil)
        // 键盘只要盖住 sheet 就垫满重叠高：内容钉 contentLayoutGuide 后
        // contentSize 随内容长，垫了 inset 保存钮才能滚到键盘上方；
        // 只在盖住输入框时垫、且少垫安全区那截，保存钮会被键盘压住够不到。
        let bottom = frameInView.intersects(view.bounds) ? max(0, view.bounds.maxY - frameInView.minY) : 0
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? BearyMotion.normal
        let curveRaw = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 0
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, UIView.AnimationOptions(rawValue: curveRaw << 16)], animations: {
            self.scrollView.contentInset.bottom = bottom
            self.scrollView.verticalScrollIndicatorInsets.bottom = bottom
        })
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? BearyMotion.normal
        let curveRaw = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 0
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, UIView.AnimationOptions(rawValue: curveRaw << 16)], animations: {
            self.scrollView.contentInset.bottom = 0
            self.scrollView.verticalScrollIndicatorInsets.bottom = 0
        })
    }

    // MARK: - 系统 sheet 尺寸（邀请页同款：内容高＋边距，超高封顶 88%）

    private func updatePreferredSheetHeight(extraBottomInset: CGFloat = 0) {
        let baseWidth = view.bounds.width > 0 ? view.bounds.width : bearyFallbackWidth(for: view)
        let width = min(max(0, baseWidth - 44), 432)
        let fitting = stackView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        let bottomInset = view.safeAreaInsets.bottom > 0 ? view.safeAreaInsets.bottom : extraBottomInset
        let height = view.safeAreaInsets.top + fitting.height + BearySpace.lg + BearySpace.xl + bottomInset
        if transitionCoordinator != nil {
            if abs(height - lastPreferredSheetHeight) > 0.5 {
                pendingSheetHeight = height
            } else {
                pendingSheetHeight = nil
            }
            return
        }
        applySheetHeight(height)
    }

    private func applySheetHeight(_ height: CGFloat) {
        guard abs(height - lastPreferredSheetHeight) > 0.5 else { return }
        lastPreferredSheetHeight = height
        preferredContentSize = CGSize(width: 0, height: height)
        BearySystemSheet.refreshDetentsIfNeeded(for: self)
    }

    private func flushPendingSheetHeight() {
        guard let height = pendingSheetHeight else { return }
        pendingSheetHeight = nil
        applySheetHeight(height)
    }

    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        updatePreferredSheetHeight(extraBottomInset: extraBottomInset)
    }
}

extension BearyDiaryBookEditViewController: UITextFieldDelegate {

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        if saveButton.isEnabled {
            didTapSave()
        }
        return true
    }
}

/// 封面格：缩略图＋主题名；选中态橙描边＋右上角橙圆白勾，不只靠颜色深浅区分。
private final class BearyDiaryBookCoverCell: UICollectionViewCell {

    /// 选中勾徽标边长与勾图标边长。
    private static let checkBadgeSize: CGFloat = 20
    private static let checkIconSize: CGFloat = 12
    private static let selectedBorderWidth: CGFloat = 2

    let coverView = BearyDiaryBookCoverView()
    private let titleLabel = UILabel()
    private let checkBadge: UIView = {
        let badge = UIView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.backgroundColor = BearyColors.orange
        badge.layer.cornerRadius = 999
        badge.isUserInteractionEnabled = false
        badge.isAccessibilityElement = false
        badge.isHidden = true
        let check = UIImageView(image: BearyIconImages.image(named: "icon_check", pointSize: BearyDiaryBookCoverCell.checkIconSize))
        check.tintColor = .white
        check.contentMode = .scaleAspectFit
        check.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(check)
        NSLayoutConstraint.activate([
            check.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            check.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: BearyDiaryBookCoverCell.checkIconSize),
            check.heightAnchor.constraint(equalToConstant: BearyDiaryBookCoverCell.checkIconSize),
        ])
        return badge
    }()
    private let plusImageView: UIImageView = {
        let viewValue = UIImageView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.image = BearyIconImages.image(named: "icon_plus", pointSize: 24)
        viewValue.tintColor = BearyColors.ink
        viewValue.contentMode = .scaleAspectFit
        viewValue.isHidden = true
        return viewValue
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        coverView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.captionFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.gray
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(coverView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(checkBadge)
        coverView.addSubview(plusImageView)
        NSLayoutConstraint.activate([
            coverView.topAnchor.constraint(equalTo: contentView.topAnchor),
            coverView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            coverView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            coverView.heightAnchor.constraint(equalTo: coverView.widthAnchor),
            checkBadge.topAnchor.constraint(equalTo: coverView.topAnchor, constant: BearySpace.xs),
            checkBadge.trailingAnchor.constraint(equalTo: coverView.trailingAnchor, constant: -BearySpace.xs),
            checkBadge.widthAnchor.constraint(equalToConstant: Self.checkBadgeSize),
            checkBadge.heightAnchor.constraint(equalToConstant: Self.checkBadgeSize),
            titleLabel.topAnchor.constraint(equalTo: coverView.bottomAnchor, constant: BearySpace.xs),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
            plusImageView.centerXAnchor.constraint(equalTo: coverView.centerXAnchor),
            plusImageView.centerYAnchor.constraint(equalTo: coverView.centerYAnchor),
            plusImageView.widthAnchor.constraint(equalToConstant: 24),
            plusImageView.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 选中态一处收口：橙描边（动态色入口，深浅切换自动重刷）＋右上角橙圆白勾
    /// ＋标题墨色＋读屏 selected trait；未选中逐项清掉，复用格不残留。
    private func applySelected(_ selected: Bool) {
        titleLabel.textColor = selected ? BearyColors.ink : BearyColors.gray
        coverView.layer.borderWidth = selected ? Self.selectedBorderWidth : 0
        coverView.layer.bearyDynamicBorderColor = selected ? BearyColors.orange : nil
        checkBadge.isHidden = !selected
        if selected {
            accessibilityTraits.insert(.selected)
        } else {
            accessibilityTraits.remove(.selected)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        applySelected(false)
    }

    func configure(theme: BearyProfileViewController.FestivalTheme, selected: Bool) {
        // 只有选中格开景深视差：选了哪款哪款动，其余格静态海报防图集爆内存。
        coverView.configure(theme: theme, parallax: selected)
        plusImageView.isHidden = true
        titleLabel.text = theme.title
        applySelected(selected)
    }

    /// 自定义图片格：有图贴图，无图只留纯底色＋加号（点按打开选图）。
    func configureCustomImage(image: UIImage?, selected: Bool) {
        if let image = image {
            coverView.configure(image: image)
            plusImageView.isHidden = true
        } else {
            coverView.configure(theme: .none)
            plusImageView.isHidden = false
        }
        titleLabel.text = NSLocalizedString("books.cover_custom_image", comment: "")
        applySelected(selected)
    }

    /// 自定义纯色格：整格纯色；未选时只留纯底色＋加号。
    func configureCustomColor(hex: String?, selected: Bool) {
        if let hex = hex, let color = BearyDiaryBookCoverView.color(fromHex: hex) {
            coverView.configure(color: color)
            plusImageView.isHidden = true
        } else {
            coverView.configure(theme: .none)
            plusImageView.isHidden = false
        }
        titleLabel.text = NSLocalizedString("books.cover_custom_color", comment: "")
        applySelected(selected)
    }
}

extension BearyDiaryBookEditViewController: UICollectionViewDataSource, UICollectionViewDelegate {

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return coverChoices.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "BearyDiaryBookCoverCell", for: indexPath) as? BearyDiaryBookCoverCell else {
            return UICollectionViewCell()
        }
        switch coverChoices[indexPath.item] {
        case .customImage:
            cell.configureCustomImage(image: pendingCoverImage, selected: selectedChoice == .customImage)
            cell.accessibilityLabel = NSLocalizedString("books.cover_custom_image", comment: "")
        case .customColor:
            cell.configureCustomColor(hex: pendingCoverColorHex, selected: selectedChoice == .customColor)
            cell.accessibilityLabel = NSLocalizedString("books.cover_custom_color", comment: "")
        case .theme(let theme):
            cell.configure(theme: theme, selected: selectedChoice == .theme(theme))
            cell.accessibilityLabel = theme.title
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        switch coverChoices[indexPath.item] {
        case .theme(let theme):
            // 高级封面（景深主题）Plus 专属，免费默认 1 款（none）；
            // 存量本已用的主题不回退、仍可重选，只拦新换高级封面。
            if theme != .none, editingBook?.coverTheme != theme.rawValue,
               !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
                BearyPlusGate.presentPlusPage(from: self)
                return
            }
            selectedTheme = theme
            selectedChoice = .theme(theme)
            pendingCoverImage = nil
            pendingCoverImageChanged = false
            pendingCoverColorHex = nil
            collectionView.reloadData()
        case .customImage:
            presentCoverImagePicker()
        case .customColor:
            presentCoverColorPicker()
        }
    }
}

extension BearyDiaryBookEditViewController: PHPickerViewControllerDelegate {

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        pickedCoverImage = nil
        coverPickerDismissed = false
        guard let result = results.first else {
            picker.dismiss(animated: BearyMotion.animated(true))
            return
        }
        let provider = result.itemProvider
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            picker.dismiss(animated: BearyMotion.animated(true))
            BearyToast.show(in: view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            return
        }
        // 退场与读图并行：两者都完成才呈现裁剪页（编辑资料同款，防退场中
        // presented 检查误杀）；读图失败 toast，不动选择。
        picker.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            self?.coverPickerDismissed = true
            self?.maybePresentCoverCropEditor()
        }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard let image = object as? UIImage else {
                    BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
                    return
                }
                self.pickedCoverImage = image
                self.maybePresentCoverCropEditor()
            }
        }
    }

    /// 选图退场＋读图都完成才呈现 Mantis 裁剪页（固定 1:1，与封面方形存盘一致）；
    /// 确认后缩到 512px 存待存图、切到自定义图片档；取消不动选择。
    private func maybePresentCoverCropEditor() {
        guard coverPickerDismissed, let image = pickedCoverImage, presentedViewController == nil else { return }
        pickedCoverImage = nil
        coverPickerDismissed = false
        let handler = BearyMantisCropHandler(
            onCrop: { [weak self] cropped in
                guard let self = self, let resized = Self.resizedCoverImage(cropped) else { return }
                self.pendingCoverImage = resized
                self.pendingCoverImageChanged = true
                self.pendingCoverColorHex = nil
                self.selectedChoice = .customImage
                self.collectionView.reloadData()
            },
            onFinished: { [weak self] in
                self?.mantisCropHandler = nil
            })
        mantisCropHandler = handler
        let cropViewController = BearyMantisCrop.makeCropViewController(image: image, aspectRatio: 1)
        cropViewController.delegate = handler
        present(cropViewController, animated: BearyMotion.animated(true))
    }
}

extension BearyDiaryBookEditViewController: UIColorPickerViewControllerDelegate {

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        pendingCoverColorHex = BearyDiaryBookCoverView.hexString(from: viewController.selectedColor)
        pendingCoverImage = nil
        pendingCoverImageChanged = false
        selectedChoice = .customColor
        collectionView.reloadData()
    }
}
