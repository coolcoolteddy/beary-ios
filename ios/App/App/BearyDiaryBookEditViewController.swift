import PhotosUI
import UIKit

// ===== 新建／重命名日记本（2026-12-06 Li 定，本地优先改造）=====
// 底部 sheet：名字输入框＋封面网格（一格「自定义」在前，15 款封面主题
// 在后，只裁不新画，见 BearyDiaryBookCoverView）＋保存钮。
// 2026-12-14 Li 定：自定义纯色与自定义图片整合为一个入口（点开进自定义
// 封面页，上半色板含任意色、下半选图），「默认」主题格去掉，新建默认
// 选中第一个景深主题「中国·归舟」；存量 coverTheme="none" 的本子不迁移，
// 编辑时网格无格选中、不动封面保存仍保留 none。
// 自定义图片走系统图片选择器（编辑资料同款 PHPicker）＋ Mantis 固定 1:1
// 裁剪（App 唯一裁剪实现），缩到 512px 存本地。编辑器只按已验证的本地回执
// 完成，提交后由现有同步腿处理封面；自定义纯色 #RRGGBB 存模型，
// 随本同步。封面字体（2026-12-09 Li 定 25 款、2026-12-14 实现）：
// 封面网格下加字体选择（中文 10＋英文 15 两行横滑，字体名用自身字体
// 显示），选完把本名按该字体印在封面上（选中格实时预览，抽屉／本内页
// 同款封面视图自动生效）；从未选过不印、保持旧样子。
// 输入框在页面里竖滚，与 Messages 同款标准做法；键盘升起时只垫 scrollView 底 inset。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

final class BearyDiaryBookEditViewController: UIViewController, BearySystemSheetSizing {

    /// 保存成功后回调（新建时回新本，重命名时回改后本）。
    var onSaved: ((BearyDiaryBook) -> Void)?

    /// 自定义封面图 JPEG 质量（边长在自定义封面页裁剪时定，512px）。
    private static let coverImageJPEGQuality: CGFloat = 0.85

    /// 封面选择：自定义（纯色或图片，靠待存字段区分）／15 款主题之一。
    /// 存量 none 本子编辑时是 .theme(.none)，网格里无此格、无选中态。
    private enum CoverChoice: Equatable {
        case custom
        case theme(BearyProfileViewController.FestivalTheme)
    }

    private let editingBook: BearyDiaryBook?
    private let editorTransaction: BearyDiaryBookStore.EditorTransaction
    private let editorAccountId: Int
    private let editorAuthEpoch: Int
    private let editorSessionGeneration: Int
    private var didCommitSave = false
    private var selectedTheme: BearyProfileViewController.FestivalTheme
    /// 当前封面选择；选主题时才改 selectedTheme，选自定义时 selectedTheme
    /// 留作兜底（图片文件丢了时退回该主题封面，同步也只推它）。
    private var selectedChoice: CoverChoice
    /// 待存自定义图片（选图后裁好、未落盘）；nil = 未选或已清掉。
    private var pendingCoverImage: UIImage?
    /// 待存图是否由本次选图新裁出（是才在保存后上传拿 key；只改名未重选图时
    /// 沿用旧 key，不重传）。
    private var coverIntent: BearyDiaryBookStore.EditorCoverIntent = .original
    /// 待存自定义纯色（#RRGGBB）；nil = 未选或已清掉。
    private var pendingCoverColorHex: String?
    /// 待存封面字体 id（BearyBookCoverFont）；nil = 从未选过、不印本名。
    /// 编辑存量本带入原值，点字体片才改；选系统字体是显式 id 不是 nil。
    private var selectedCoverFont: String?
    /// 封面选项：一格自定义在前，15 款主题在后（默认格已去掉，只在编辑页
    /// 滤掉 none，不动 allThemeRawValues——播种逻辑与测试还在用它）。
    private var coverChoices: [CoverChoice] {
        var choices: [CoverChoice] = [.custom]
        for rawValue in BearyDiaryBookStore.allThemeRawValues where rawValue != "none" {
            choices.append(.theme(BearyProfileViewController.FestivalTheme(rawValue: rawValue) ?? .none))
        }
        return choices
    }

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let titleLabel = UILabel()
    private let nameField = UITextField()
    private var didAutoFocusName = false
    private let coverLabel = UILabel()
    private let collectionView: UICollectionView
    private let fontLabel = UILabel()
    private let chineseFontLabel = UILabel()
    private let englishFontLabel = UILabel()
    private var fontChips: [UIButton] = []
    private var fontScrollViews: [UIScrollView] = []
    private var didScrollFontChipsToSelected = false
    private let saveButton: BearyButton

    /// 字体片高（命中目标 44pt）。
    private static let fontChipHeight: CGFloat = 44

    private var lastPreferredSheetHeight: CGFloat = 0
    private var pendingSheetHeight: CGFloat?

    init(book: BearyDiaryBook?) {
        self.editingBook = book
        self.editorAccountId = SessionManager.shared.currentUser?.id ?? -1
        self.editorAuthEpoch = SessionManager.shared.currentAuthEpoch
        self.editorSessionGeneration = SessionManager.shared.currentSessionGeneration
        self.editorTransaction = BearyDiaryBookStore.EditorTransaction(book: book, admission: BearyDiaryBookStore.editorAdmission())
        // 新建默认选中第一个景深主题「中国·归舟」（2026-12-14 Li 定）；
        // 编辑存量本按其 coverTheme，none 原样保留、网格无格选中。
        if let book = book {
            self.selectedTheme = BearyProfileViewController.FestivalTheme(rawValue: book.coverTheme) ?? .none
        } else {
            self.selectedTheme = .china
        }
        if book?.customCoverImageFileName != nil || book?.customCoverImageKey != nil {
            self.selectedChoice = .custom
            let accountId = SessionManager.shared.currentUser?.id ?? -1
            if let fileName = book?.customCoverImageFileName,
               let data = BearyDiaryBookStore.loadCoverImageData(accountId: accountId, fileName: fileName) {
                self.pendingCoverImage = UIImage(data: data)
            }
        } else if let hex = book?.customCoverColorHex, hex.isEmpty == false {
            self.selectedChoice = .custom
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
        self.selectedCoverFont = book?.coverFont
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
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        updatePreferredSheetHeight()
        updateSaveEnabled()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateGridItemSize()
        updatePreferredSheetHeight()
        scrollFontChipsToSelectedIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        flushPendingSheetHeight()
        // 只首次自动聚焦：从封面/Plus 返回不把用户已收的键盘弹回来。
        if !didAutoFocusName { didAutoFocusName = true; nameField.becomeFirstResponder() }
    }

    private func buildLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.delaysContentTouches = false
        scrollView.keyboardDismissMode = .interactive
        view.bearyInstallTapToDismissKeyboard()
        view.addSubview(scrollView)
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.spacing = BearySpace.md
        stackView.alignment = .fill
        scrollView.addSubview(stackView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        BearySheetChrome.configureTitle(titleLabel)
        titleLabel.text = editingBook == nil ? NSLocalizedString("books.create", comment: "") : NSLocalizedString("books.rename", comment: "")

        // 审查批3-32：走字段工厂，字体传原 diaryBodyFont 保缩放曲线；
        // 底色/圆角/左右垫片仍本页自有（工厂不碰容器外观）。
        BearyFormField.configure(
            nameField,
            placeholder: NSLocalizedString("books.name_placeholder", comment: ""),
            accessibilityLabel: NSLocalizedString("books.name_placeholder", comment: ""),
            font: BearyDynamicType.diaryBodyFont(),
            returnKeyType: .done,
            clearButtonMode: .whileEditing,
            delegate: self,
            changeTarget: self,
            changeAction: #selector(nameChanged))
        // 名字框走共享输入容器（N20）：标准高 48＋聚焦阴影，
        // 左右内边距保原 lg；清除钮在容器内边距里让位。
        let nameContainer = BearyInputContainer(
            content: nameField,
            insets: UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.lg),
            fixedHeight: BearyInputMetrics.standardHeight)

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

        fontLabel.translatesAutoresizingMaskIntoConstraints = false
        fontLabel.font = BearyDynamicType.secondaryFont()
        fontLabel.adjustsFontForContentSizeCategory = true
        fontLabel.textColor = BearyColors.ink
        fontLabel.text = NSLocalizedString("books.cover_font", comment: "")
        for (label, key) in [(chineseFontLabel, "books.cover_font.chinese"), (englishFontLabel, "books.cover_font.english")] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = BearyDynamicType.captionFont()
            label.adjustsFontForContentSizeCategory = true
            label.textColor = BearyColors.gray
            label.text = NSLocalizedString(key, comment: "")
        }
        let chineseFontRow = makeFontRow(fonts: BearyBookCoverFont.chinese)
        let englishFontRow = makeFontRow(fonts: BearyBookCoverFont.english)
        refreshFontChips()

        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.addTarget(self, action: #selector(didTapSave), for: .touchUpInside)
        saveButton.bearyAddPressFeedback()

        stackView.addArrangedSubview(titleLabel)
        stackView.addArrangedSubview(nameContainer)
        stackView.addArrangedSubview(coverLabel)
        stackView.addArrangedSubview(collectionView)
        stackView.addArrangedSubview(fontLabel)
        stackView.addArrangedSubview(chineseFontLabel)
        stackView.addArrangedSubview(chineseFontRow)
        stackView.addArrangedSubview(englishFontLabel)
        stackView.addArrangedSubview(englishFontRow)
        stackView.setCustomSpacing(BearySpace.xxl, after: nameContainer)
        stackView.setCustomSpacing(BearySpace.xxl, after: collectionView)
        stackView.setCustomSpacing(BearySpace.sm, after: chineseFontLabel)
        stackView.setCustomSpacing(BearySpace.sm, after: englishFontLabel)
        // 保存钮钉底不进滚动区：内容超 detent 88% 封顶时打开也看得见保存。
        view.addSubview(saveButton)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: saveButton.topAnchor, constant: -BearySpace.xxl),
            saveButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            saveButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            saveButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.sm),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: BearySpace.lg),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -BearySpace.lg),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -BearySpace.lg * 2),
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

    /// 一行横滑字体片：字体名用自身字体显示，选中态橙描边＋浅橙底＋
    /// 墨色字（与封面格选中态同语言，不只靠颜色深浅，读屏带 selected）。
    private func makeFontRow(fonts: [BearyBookCoverFont]) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.delaysContentTouches = false
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.sm
        row.alignment = .center
        scrollView.addSubview(row)
        NSLayoutConstraint.activate([
            scrollView.heightAnchor.constraint(equalTo: row.heightAnchor),
            row.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.fontChipHeight),
        ])
        for font in fonts {
            let chip = UIButton(type: .custom)
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.tag = fontChips.count
            chip.setTitle(font.displayName, for: .normal)
            chip.titleLabel?.font = BearyDynamicType.scaledFont(for: font.uiFont(size: 17)) // beary-lint: allow（基值 17=次要 15+2，缩放只走 scaledFont 一层）
            chip.titleLabel?.adjustsFontForContentSizeCategory = true
            chip.titleLabel?.lineBreakMode = .byTruncatingTail
            chip.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.lg)
            chip.backgroundColor = BearyColors.surface2
            chip.layer.cornerRadius = 999 // 全圆：大字号 chip 长高后仍是药丸
            chip.accessibilityLabel = font.displayName
            chip.addTarget(self, action: #selector(fontChipTapped(_:)), for: .touchUpInside)
            chip.bearyAddPressFeedback()
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.fontChipHeight).isActive = true
            row.addArrangedSubview(chip)
            fontChips.append(chip)
        }
        fontScrollViews.append(scrollView)
        return scrollView
    }

    private func refreshFontChips() {
        for (index, chip) in fontChips.enumerated() {
            let selected = BearyBookCoverFont.all[index].id == selectedCoverFont
            chip.setTitleColor(selected ? BearyColors.ink : BearyColors.gray, for: .normal)
            if chip.accessibilityTraits.contains(.selected) != selected {
                BearyMotion.crossfade(chip) { chip.backgroundColor = selected ? BearyColors.alpha(BearyColors.orange, 0.15) : BearyColors.surface2 }
            } else {
                chip.backgroundColor = selected ? BearyColors.alpha(BearyColors.orange, 0.15) : BearyColors.surface2
            }
            chip.layer.borderWidth = selected ? 2 : 1
            chip.layer.bearyDynamicBorderColor = selected ? BearyColors.deepOrangeText : BearyColors.line
            if selected {
                chip.accessibilityTraits.insert(.selected)
            } else {
                chip.accessibilityTraits.remove(.selected)
            }
        }
    }

    @objc private func fontChipTapped(_ sender: UIButton) {
        guard fontChips.indices.contains(sender.tag) else { return }
        selectedCoverFont = BearyBookCoverFont.all[sender.tag].id
        refreshFontChips()
        refreshCoverNamePreview()
    }

    /// 打开时把已选字体片滚进可见区（只做一次，不抢用户横滑）。
    private func scrollFontChipsToSelectedIfNeeded() {
        guard !didScrollFontChipsToSelected, let selectedCoverFont = selectedCoverFont,
              let index = BearyBookCoverFont.all.firstIndex(where: { $0.id == selectedCoverFont }),
              fontChips.indices.contains(index) else { return }
        let chip = fontChips[index]
        guard chip.bounds.width > 0, let scrollView = fontScrollViews.first(where: { chip.isDescendant(of: $0) }) else { return }
        didScrollFontChipsToSelected = true
        let rect = chip.convert(chip.bounds, to: scrollView)
        scrollView.scrollRectToVisible(rect.insetBy(dx: -BearySpace.lg, dy: 0), animated: false)
    }

    /// 选中封面格上的本名预览随名字／字体即时更新（只刷那一格，
    /// 不整表 reload 重建景深预览）。
    private func refreshCoverNamePreview() {
        guard let index = coverChoices.firstIndex(of: selectedChoice),
              let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0)) as? BearyDiaryBookCoverCell else { return }
        cell.updateCoverNamePreview(name: nameField.text, fontId: selectedCoverFont)
    }

    @objc private func nameChanged() {
        updateSaveEnabled()
        refreshCoverNamePreview()
    }

    private func updateSaveEnabled() {
        let trimmed = (nameField.text ?? "").trimmed
        saveButton.setEnabledVisual(!trimmed.isEmpty)
        // polish-p4-6：保存禁用时读屏说明原因（复用占位 key，不新增文案）。
        saveButton.accessibilityHint = saveButton.isEnabled
            ? nil
            : NSLocalizedString("books.name_placeholder", comment: "")
    }

    private var editorOwnerIsCurrent: Bool {
        editorAccountId == (SessionManager.shared.currentUser?.id ?? -1)
            && editorAuthEpoch == SessionManager.shared.currentAuthEpoch
            && editorSessionGeneration == SessionManager.shared.currentSessionGeneration
            && editorTransaction.admission != nil
            && editorTransaction.admission == BearyDiaryBookStore.editorAdmission()
    }

    @objc private func didTapSave() {
        let name = (nameField.text ?? "").trimmed
        guard !name.isEmpty, !didCommitSave else { return }
        guard editorOwnerIsCurrent else {
            BearyToast.show(in: view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            return
        }
        let cover: BearyDiaryBookStore.EditorCover
        switch selectedChoice {
        case .theme:
            cover = .theme
        case .custom:
            if coverIntent == .image || (editingBook == nil && pendingCoverImage != nil) {
                guard BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) else {
                    BearyPlusGate.presentPlusPage(from: self)
                    return
                }
                guard let image = pendingCoverImage,
                      let data = image.jpegData(compressionQuality: Self.coverImageJPEGQuality) else {
                    BearyToast.show(in: view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
                    return
                }
                cover = .image(data)
            } else if let hex = pendingCoverColorHex {
                cover = .color(hex)
            } else {
                // Existing cover not changed: keep its pointer/key even
                // when the local cache cannot be decoded or is unavailable.
                cover = .preserve
            }
        }
        guard let committed = BearyDiaryBookStore.saveEditorBook(accountId: editorAccountId,
            transaction: editorTransaction, name: name, theme: selectedTheme.rawValue,
            font: selectedCoverFont, cover: cover, ownerIsCurrent: {
                guard case .image = cover else { return self.editorOwnerIsCurrent }
                return BearyDiaryBookStore.EditorCover.permitsPhotoWrite(ownerIsCurrent: self.editorOwnerIsCurrent,
                    hasPlus: BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser))
            }),
            editorOwnerIsCurrent else {
            BearyToast.show(in: view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            return
        }
        // The receipt contains the actual unique name and model. Do not
        // synthesize a separate row from the old input snapshot.
        didCommitSave = true
        saveButton.setEnabledVisual(false)
        dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            guard let self = self, self.editorOwnerIsCurrent else { return }
            self.onSaved?(committed)
        }
    }

    // MARK: - 自定义封面入口

    /// 点「自定义」格进自定义封面页（纯色＋图片一页）；页内草稿点完成才
    /// 回写待存字段并切到自定义档，取消不动当前选择。
    /// 存量本是否已在用自定义封面（纯色或图片）；存量不回退、不动
    /// 封面保存照常，只拦新建／新换自定义封面（与主题门同口径）。
    private var hasStockCustomCover: Bool {
        if editingBook?.customCoverImageFileName != nil { return true }
        if let hex = editingBook?.customCoverColorHex, hex.isEmpty == false { return true }
        return false
    }

    private func presentCustomCoverPage() {
        guard presentedViewController == nil else { return }
        // 自定义封面（纯色／图片）Plus 专属：新建本、或存量本当前不是
        // 自定义封面时，点「自定义」即撞门；存量已用自定义的放行进页，
        // 页内真换了新图／新色在 onDone 再拦（原样完成不拦、不回退）。
        if hasStockCustomCover == false,
           !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            BearyPlusGate.presentPlusPage(from: self)
            return
        }
        let page = BearyDiaryBookCustomCoverViewController(
            initialImage: selectedChoice == .custom ? pendingCoverImage : nil,
            initialColorHex: selectedChoice == .custom ? pendingCoverColorHex : nil)
        page.ownerIsCurrent = { [weak self] in self?.editorOwnerIsCurrent == true }
        page.onDone = { [weak self] image, hex, imageChanged in
            guard let self = self, self.editorOwnerIsCurrent else { return }
            // 存量自定义封面原样完成（图未新裁、色未变）不拦；新裁图或
            // 换了新纯色属新换自定义封面，免费档撞门且不回写待存字段，
            // 当前选择与存量封面原样保留。
            let nextIntent = self.coverIntent.acceptingCustom(hasImage: image != nil,
                imageChanged: imageChanged, previousWasCustom: self.selectedChoice == .custom)
            let isNewCustomCover = nextIntent == .image
                || (hex != nil && hex != self.editingBook?.customCoverColorHex)
            if isNewCustomCover,
               !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
                BearyPlusGate.presentPlusPage(from: self)
                return
            }
            self.pendingCoverImage = image
            self.coverIntent = nextIntent
            self.pendingCoverColorHex = hex
            self.selectedChoice = .custom
            BearyMotion.crossfade(self.collectionView) { self.collectionView.reloadData() }
        }
        BearySystemSheet.present(page, from: self)
    }

    // MARK: - 键盘避让（反馈页／邀请页同口径：只垫底 inset，不动布局）

    @objc private func keyboardWillShow(_ note: Notification) {
        guard let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let frameInView = view.convert(value.cgRectValue, from: nil)
        // 2026-12-14 键盘批统一口径：inset = 遮挡 + 12（helper 内算；sheet
        // 滚动区底锚 view 底，遮挡含安全区那截，保存钮仍能滚到键盘上方）；
        // 名称框滚到距键盘顶 ≥24。键盘高度变化走 WillChangeFrame 同路重算。
        view.layoutIfNeeded()
        let focusedRect = nameField.isFirstResponder ? view.convert(nameField.bounds, from: nameField) : nil
        KeyboardInset.apply(to: scrollView, keyboardFrame: frameInView, focusedRect: focusedRect, in: view, note: note)
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        KeyboardInset.reset(scrollView, note: note)
    }

    // MARK: - 系统 sheet 尺寸（邀请页同款：内容高＋边距，超高封顶 88%）

    private func updatePreferredSheetHeight(extraBottomInset: CGFloat = 0) {
        // 顶距 lg＋内容＋钮上距 xxl＋保存钮高＋钮下距 sm＋底安全区；
        // 分段合成与封面编辑页同走一处（收口第 2 项），本页只留
        // 转场期暂存写回。
        let size = BearySystemSheet.composedContentSize(
            for: self,
            fittingHeights: BearySystemSheet.fittingHeights(
                for: [BearySystemSheet.FittingSegment(stackView, widthInset: BearySpace.lg * 2, maxWidth: 432)],
                sheetWidth: BearySystemSheet.sheetWidth(for: self)
            ),
            bottomPadding: BearySpace.lg + BearySpace.xxl
                + BearyButtonStyle.primaryPill(.ink).height + BearySpace.sm,
            extraBottomInset: extraBottomInset
        )
        if transitionCoordinator != nil {
            if abs(size.height - lastPreferredSheetHeight) > 0.5 {
                pendingSheetHeight = size.height
            } else {
                pendingSheetHeight = nil
            }
            return
        }
        applySheetHeight(size.height, width: size.width)
    }

    private func applySheetHeight(_ height: CGFloat, width: CGFloat) {
        guard abs(height - lastPreferredSheetHeight) > 0.5 else { return }
        lastPreferredSheetHeight = height
        preferredContentSize = CGSize(width: width, height: height)
        BearySystemSheet.refreshDetentsIfNeeded(for: self)
    }

    private func flushPendingSheetHeight() {
        guard let height = pendingSheetHeight else { return }
        pendingSheetHeight = nil
        applySheetHeight(height, width: BearySystemSheet.sheetWidth(for: self))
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

/// 封面格：缩略图＋主题名；选中态橙描边＋右上角橙圆黑勾，不只靠颜色深浅区分。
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
        check.tintColor = BearyColors.onBrand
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
        return BearyIconImageView.make(
            image: BearyIconImages.image(named: "icon_plus", pointSize: 24),
            tintColor: BearyColors.ink, isHidden: true)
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
        coverView.layer.bearyDynamicBorderColor = selected ? BearyColors.deepOrangeText : nil
        checkBadge.isHidden = !selected // cell 复用不播，选中变化由整表交叉淡化承接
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

    /// 本格封面种类决定的本名样式（选中格预览用，名字／字体变时重刷）。
    private var coverNameStyle: BearyDiaryBookCoverView.CoverNameStyle = .onDefault

    func configure(theme: BearyProfileViewController.FestivalTheme, selected: Bool, coverName: String?, coverFontId: String?) {
        // 只有选中格开景深视差：选了哪款哪款动，其余格静态海报防图集爆内存。
        coverView.configure(theme: theme, parallax: selected)
        plusImageView.isHidden = true
        titleLabel.text = theme.title
        coverNameStyle = theme == .none ? .onDefault : .onImageOrTheme
        if selected {
            coverView.setCoverNamePreview(name: coverName, fontId: coverFontId, style: coverNameStyle)
        }
        applySelected(selected)
    }

    /// 名字／字体变化时只刷选中格的本名预览，不重建封面。
    func updateCoverNamePreview(name: String?, fontId: String?) {
        coverView.setCoverNamePreview(name: name, fontId: fontId, style: coverNameStyle)
    }

    /// 自定义格：有图贴图、其次整格纯色，都没有只留纯底色＋加号
    /// （点按打开自定义封面页）。
    func configureCustom(image: UIImage?, hex: String?, selected: Bool, coverName: String?, coverFontId: String?) {
        if let image = image {
            coverView.configure(image: image)
            plusImageView.isHidden = true
            coverNameStyle = .onImageOrTheme
        } else if let hex = hex, let color = BearyDiaryBookCoverView.color(fromHex: hex) {
            coverView.configure(color: color)
            plusImageView.isHidden = true
            coverNameStyle = .onSolid(color)
        } else {
            coverView.configure(theme: .none)
            plusImageView.isHidden = false
            coverNameStyle = .onDefault
        }
        titleLabel.text = NSLocalizedString("books.cover_custom", comment: "")
        if selected {
            coverView.setCoverNamePreview(name: coverName, fontId: coverFontId, style: coverNameStyle)
        }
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
        case .custom:
            cell.configureCustom(image: pendingCoverImage, hex: pendingCoverColorHex, selected: selectedChoice == .custom, coverName: nameField.text, coverFontId: selectedCoverFont)
            cell.accessibilityLabel = NSLocalizedString("books.cover_custom", comment: "")
        case .theme(let theme):
            cell.configure(theme: theme, selected: selectedChoice == .theme(theme), coverName: nameField.text, coverFontId: selectedCoverFont)
            cell.accessibilityLabel = theme.title
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didHighlightItemAt indexPath: IndexPath) {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func collectionView(_ collectionView: UICollectionView, didUnhighlightItemAt indexPath: IndexPath) {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        switch coverChoices[indexPath.item] {
        case .theme(let theme):
            // 高级封面（景深主题）Plus 专属；存量本已用的主题不回退、仍可
            // 重选，只拦新换高级封面（新建默认归舟不经点选，见 init）。
            if theme != .none, editingBook?.coverTheme != theme.rawValue,
               !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
                BearyPlusGate.presentPlusPage(from: self)
                return
            }
            selectedTheme = theme
            selectedChoice = .theme(theme)
            pendingCoverImage = nil
            coverIntent = .theme
            pendingCoverColorHex = nil
            BearyMotion.crossfade(collectionView) { self.collectionView.reloadData() }
        case .custom:
            presentCustomCoverPage()
        }
    }
}


// MARK: - 自定义封面页（2026-12-14 Li 定：纯色与图片整合一页）

/// 自定义封面：上半纯色色板（15 预置色＋彩虹圈系统颜色选择器选任意色）、
/// 下半选图片（PHPicker＋Mantis 1:1 裁剪，与整合前同路）。页内是草稿态：
/// 点「完成」才回写编辑页，返回／下滑／点外取消都不动原选择；草稿为空时
/// 「完成」禁用，不产生无色无图的自定义封面。
private final class BearyDiaryBookCustomCoverViewController: UIViewController, BearySystemSheetSizing {

    /// 完成回调：图片（新裁或原图）、纯色 hex、二者互斥；imageChanged 只在
    /// 本次新裁图时为 true（保存后才重传拿 key，只改名沿用旧 key）。
    var onDone: ((UIImage?, String?, Bool) -> Void)?

    /// 预置纯色（暖色系，与预览 v2 一致）；任意色走彩虹圈系统选择器。
    private static let presetColorHexes: [String] = [
        "#F3E7D7", "#F2B562", "#E8862E", "#C75B39",
        "#9E2B25", "#6B7F4E", "#2F4632", "#2A9D8F",
        "#4A7FA5", "#23405E", "#6E5A7E", "#B56576",
        "#E5989B", "#F4C6A5", "#A8C3BC",
    ]
    /// 自定义封面图存盘边长（px），与编辑页保存口径一致。
    private static let coverImagePixelSize: CGFloat = 512
    /// 色块圆直径与命中高（命中高 44，HIG 下限；圆本身小于命中区）。
    private static let swatchCircleSize: CGFloat = 36
    private static let swatchHitHeight: CGFloat = 44
    /// 顶部预览边长上限（窄屏随宽收，方形）。
    private static let previewMaxSize: CGFloat = 240

    private var draftImage: UIImage?
    private var draftImageChanged = false
    private var draftColorHex: String?
    /// Mantis 裁剪回调转接（delegate 是 weak，须强持有到回调跑完）。
    private var mantisCropHandler: BearyMantisCropHandler?
    /// 待裁剪原图与选图退场门（两者都齐才呈现裁剪页）。
    var ownerIsCurrent: () -> Bool = { false }
    private weak var activePicker: PHPickerViewController?
    private var photoRequest: UUID? {
        didSet {
            pickedCoverImage = nil
            coverPickerDismissed = false
        }
    }

    private func acceptsPhoto(_ request: UUID) -> Bool {
        guard photoRequest == request else { return false }
        guard !isBeingDismissed, BearyDiaryBookStore.EditorCover.acceptsPhotoResult(
            request, active: photoRequest, ownerIsCurrent: ownerIsCurrent(),
            hasPlus: BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)) else {
            photoRequest = nil
            return false
        }
        return true
    }

    private var pickedCoverImage: UIImage?
    private var coverPickerDismissed = false

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let previewCoverView = BearyDiaryBookCoverView()
    private let previewPlusImageView: UIImageView = {
        return BearyIconImageView.make(
            image: BearyIconImages.image(named: "icon_plus", pointSize: 24),
            tintColor: BearyColors.ink, isHidden: true)
    }()
    private var swatchButtons: [UIButton] = []
    private var rainbowButton: UIButton?
    private let photoCardButton = UIButton(type: .custom)
    private let doneButton: BearyButton
    private var lastPreferredSheetHeight: CGFloat = 0

    init(initialImage: UIImage?, initialColorHex: String?) {
        self.draftImage = initialImage
        self.draftColorHex = initialImage == nil ? initialColorHex : nil
        self.doneButton = BearyButton.make(style: .primaryPill(.ink), title: NSLocalizedString("common.done", comment: ""))
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        buildLayout()
        updateDraftUI()
        updatePreferredContentSize(extraBottomInset: 0)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize(extraBottomInset: 0)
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

        // 头行：左返回（取消草稿）、标题居中、右等宽占位保居中。
        let headerView = UIView()
        headerView.translatesAutoresizingMaskIntoConstraints = false
        let backButton = UIButton(type: .custom)
        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        backButton.tintColor = BearyColors.ink
        backButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        backButton.addTarget(self, action: #selector(didTapBack), for: .touchUpInside)
        backButton.bearyAddPressFeedback()
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        BearySheetChrome.configureTitle(titleLabel)
        titleLabel.text = NSLocalizedString("books.cover_custom_title", comment: "")
        headerView.addSubview(backButton)
        headerView.addSubview(titleLabel)
        NSLayoutConstraint.activate([
            backButton.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            backButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: Self.swatchHitHeight),
            backButton.heightAnchor.constraint(equalToConstant: Self.swatchHitHeight),
            titleLabel.centerXAnchor.constraint(equalTo: headerView.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: backButton.trailingAnchor, constant: BearySpace.sm),
            headerView.heightAnchor.constraint(equalToConstant: Self.swatchHitHeight),
        ])

        // 顶部方形预览：当前草稿（图优先、纯色其次、空态纯底色＋加号）。
        previewCoverView.translatesAutoresizingMaskIntoConstraints = false
        previewCoverView.layer.cornerRadius = BearyCorners.groupedCard
        previewCoverView.addSubview(previewPlusImageView)
        let previewWrap = UIView()
        previewWrap.translatesAutoresizingMaskIntoConstraints = false
        previewWrap.addSubview(previewCoverView)
        NSLayoutConstraint.activate([
            previewCoverView.centerXAnchor.constraint(equalTo: previewWrap.centerXAnchor),
            previewCoverView.topAnchor.constraint(equalTo: previewWrap.topAnchor),
            previewCoverView.bottomAnchor.constraint(equalTo: previewWrap.bottomAnchor),
            previewCoverView.widthAnchor.constraint(equalToConstant: Self.previewMaxSize),
            previewCoverView.heightAnchor.constraint(equalTo: previewCoverView.widthAnchor),
            previewPlusImageView.centerXAnchor.constraint(equalTo: previewCoverView.centerXAnchor),
            previewPlusImageView.centerYAnchor.constraint(equalTo: previewCoverView.centerYAnchor),
            previewPlusImageView.widthAnchor.constraint(equalToConstant: 24),
            previewPlusImageView.heightAnchor.constraint(equalToConstant: 24),
        ])

        let solidLabel = makeSectionLabel("books.cover_custom_solid")
        let hintLabel = UILabel()
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = BearyDynamicType.captionFont()
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.textColor = BearyColors.gray
        hintLabel.text = NSLocalizedString("books.cover_custom_solid_hint", comment: "")

        let photoLabel = makeSectionLabel("books.cover_custom_photo")
        buildPhotoCard()

        doneButton.translatesAutoresizingMaskIntoConstraints = false
        doneButton.addTarget(self, action: #selector(didTapDone), for: .touchUpInside)
        doneButton.bearyAddPressFeedback()

        stackView.addArrangedSubview(headerView)
        stackView.addArrangedSubview(previewWrap)
        stackView.addArrangedSubview(solidLabel)
        for row in makeSwatchRows() {
            stackView.addArrangedSubview(row)
        }
        stackView.addArrangedSubview(hintLabel)
        stackView.addArrangedSubview(photoLabel)
        stackView.addArrangedSubview(photoCardButton)
        stackView.setCustomSpacing(BearySpace.xxl, after: previewWrap)
        stackView.setCustomSpacing(BearySpace.sm, after: solidLabel)
        stackView.setCustomSpacing(BearySpace.xxl, after: hintLabel)
        stackView.setCustomSpacing(BearySpace.sm, after: photoLabel)
        // 完成钮钉底不进滚动区（同编辑页保存钮口径）：内容超 detent 88%
        // 封顶时打开也看得见完成。
        view.addSubview(doneButton)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: doneButton.topAnchor, constant: -BearySpace.xxl),
            doneButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            doneButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            doneButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.sm),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: BearySpace.lg),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -BearySpace.lg),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -BearySpace.lg * 2),
        ])
    }

    private func makeSectionLabel(_ key: String) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.text = NSLocalizedString(key, comment: "")
        return label
    }

    /// 色板两行：15 预置色＋彩虹圈，每行 8 格等宽、命中高 44。
    private func makeSwatchRows() -> [UIStackView] {
        var buttons: [UIButton] = []
        for (index, hex) in Self.presetColorHexes.enumerated() {
            let button = makeSwatchButton(color: BearyDiaryBookCoverView.color(fromHex: hex))
            button.tag = index
            button.accessibilityLabel = NSLocalizedString("books.cover_custom_solid", comment: "") + " \(index + 1)"
            button.addTarget(self, action: #selector(didTapSwatch(_:)), for: .touchUpInside)
            buttons.append(button)
        }
        let rainbow = makeRainbowButton()
        rainbow.accessibilityLabel = NSLocalizedString("books.cover_custom_any_color", comment: "")
        rainbow.addTarget(self, action: #selector(didTapRainbow), for: .touchUpInside)
        buttons.append(rainbow)
        rainbowButton = rainbow
        swatchButtons = buttons
        var rows: [UIStackView] = []
        for rowStart in stride(from: 0, to: buttons.count, by: 8) {
            let row = UIStackView(arrangedSubviews: Array(buttons[rowStart..<min(rowStart + 8, buttons.count)]))
            row.translatesAutoresizingMaskIntoConstraints = false
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.spacing = 0
            rows.append(row)
        }
        return rows
    }

    /// 单个色块钮：圆＋选中橙环＋右上角橙圆黑勾（与封面格选中态同口径）。
    private func makeSwatchButton(color: UIColor?) -> UIButton {
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        let circle = UIView()
        circle.translatesAutoresizingMaskIntoConstraints = false
        circle.backgroundColor = color ?? BearyColors.surface2
        circle.layer.cornerRadius = Self.swatchCircleSize / 2
        circle.isUserInteractionEnabled = false
        circle.tag = 1
        let badge = makeCheckBadge()
        badge.tag = 2
        button.addSubview(circle)
        button.addSubview(badge)
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: Self.swatchHitHeight),
            circle.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            circle.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            circle.widthAnchor.constraint(equalToConstant: Self.swatchCircleSize),
            circle.heightAnchor.constraint(equalToConstant: Self.swatchCircleSize),
            badge.topAnchor.constraint(equalTo: circle.topAnchor, constant: -BearySpace.xs),
            badge.trailingAnchor.constraint(equalTo: circle.trailingAnchor, constant: BearySpace.xs),
        ])
        button.bearyAddPressFeedback()
        return button
    }

    /// 彩虹圈钮：六段色弧拼环＋中心加号，点开系统颜色选择器选任意色。
    private func makeRainbowButton() -> UIButton {
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        let ringView = UIView()
        ringView.translatesAutoresizingMaskIntoConstraints = false
        ringView.isUserInteractionEnabled = false
        ringView.tag = 1
        let segmentColors: [UIColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .systemPurple]
        for (index, color) in segmentColors.enumerated() {
            let segment = CAShapeLayer()
            let start = CGFloat(index) / CGFloat(segmentColors.count) * 2 * .pi - .pi / 2
            let end = CGFloat(index + 1) / CGFloat(segmentColors.count) * 2 * .pi - .pi / 2
            let center = Self.swatchCircleSize / 2
            segment.path = UIBezierPath(arcCenter: CGPoint(x: center, y: center),
                                        radius: center - 3,
                                        startAngle: start,
                                        endAngle: end,
                                        clockwise: true).cgPath
            segment.strokeColor = color.cgColor
            segment.fillColor = UIColor.clear.cgColor
            segment.lineWidth = 6
            ringView.layer.addSublayer(segment)
        }
        let plus = UIImageView(image: BearyIconImages.image(named: "icon_plus", pointSize: 16))
        plus.translatesAutoresizingMaskIntoConstraints = false
        plus.tintColor = BearyColors.ink
        plus.contentMode = .scaleAspectFit
        plus.isUserInteractionEnabled = false
        ringView.addSubview(plus)
        let badge = makeCheckBadge()
        badge.tag = 2
        button.addSubview(ringView)
        button.addSubview(badge)
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: Self.swatchHitHeight),
            ringView.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            ringView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            ringView.widthAnchor.constraint(equalToConstant: Self.swatchCircleSize),
            ringView.heightAnchor.constraint(equalToConstant: Self.swatchCircleSize),
            plus.centerXAnchor.constraint(equalTo: ringView.centerXAnchor),
            plus.centerYAnchor.constraint(equalTo: ringView.centerYAnchor),
            plus.widthAnchor.constraint(equalToConstant: 16),
            plus.heightAnchor.constraint(equalToConstant: 16),
            badge.topAnchor.constraint(equalTo: ringView.topAnchor, constant: -BearySpace.xs),
            badge.trailingAnchor.constraint(equalTo: ringView.trailingAnchor, constant: BearySpace.xs),
        ])
        button.bearyAddPressFeedback()
        return button
    }

    private func makeCheckBadge() -> UIView {
        let badge = UIView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.backgroundColor = BearyColors.orange
        badge.layer.cornerRadius = 999
        badge.isUserInteractionEnabled = false
        badge.isAccessibilityElement = false
        badge.isHidden = true
        let check = UIImageView(image: BearyIconImages.image(named: "icon_check", pointSize: 10))
        check.tintColor = BearyColors.onBrand
        check.contentMode = .scaleAspectFit
        check.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(check)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 16),
            badge.heightAnchor.constraint(equalToConstant: 16),
            check.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            check.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: 10),
            check.heightAnchor.constraint(equalToConstant: 10),
        ])
        return badge
    }

    /// 选图卡：官方 icon_image_add＋标题＋副文；草稿已选图时橙描边示选中。
    private func buildPhotoCard() {
        photoCardButton.translatesAutoresizingMaskIntoConstraints = false
        photoCardButton.backgroundColor = BearyColors.surface1
        photoCardButton.layer.cornerRadius = BearyCorners.groupedCard
        photoCardButton.layer.borderWidth = 1
        photoCardButton.layer.bearyDynamicBorderColor = BearyColors.line
        photoCardButton.accessibilityLabel = NSLocalizedString("books.cover_custom_photo_pick", comment: "")
        photoCardButton.addTarget(self, action: #selector(didTapPhotoCard), for: .touchUpInside)
        photoCardButton.bearyAddPressFeedback()
        let icon = UIImageView(image: BearyIconImages.image(named: "icon_image_add", pointSize: 36))
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.tintColor = BearyColors.ink
        icon.contentMode = .scaleAspectFit
        icon.isUserInteractionEnabled = false
        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        title.font = BearyDynamicType.secondaryFont()
        title.adjustsFontForContentSizeCategory = true
        title.textColor = BearyColors.ink
        title.textAlignment = .center
        title.text = NSLocalizedString("books.cover_custom_photo_pick", comment: "")
        title.isUserInteractionEnabled = false
        let subtitle = UILabel()
        subtitle.translatesAutoresizingMaskIntoConstraints = false
        subtitle.font = BearyDynamicType.captionFont()
        subtitle.adjustsFontForContentSizeCategory = true
        subtitle.textColor = BearyColors.gray
        subtitle.textAlignment = .center
        subtitle.text = NSLocalizedString("books.cover_custom_photo_hint", comment: "")
        subtitle.isUserInteractionEnabled = false
        let cardStack = UIStackView(arrangedSubviews: [icon, title, subtitle])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.alignment = .center
        cardStack.spacing = BearySpace.sm
        cardStack.isUserInteractionEnabled = false
        photoCardButton.addSubview(cardStack)
        NSLayoutConstraint.activate([
            photoCardButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
            icon.widthAnchor.constraint(equalToConstant: 36),
            icon.heightAnchor.constraint(equalToConstant: 36),
            cardStack.centerXAnchor.constraint(equalTo: photoCardButton.centerXAnchor),
            cardStack.centerYAnchor.constraint(equalTo: photoCardButton.centerYAnchor),
            cardStack.topAnchor.constraint(greaterThanOrEqualTo: photoCardButton.topAnchor, constant: BearySpace.lg),
            cardStack.bottomAnchor.constraint(lessThanOrEqualTo: photoCardButton.bottomAnchor, constant: -BearySpace.lg),
            cardStack.leadingAnchor.constraint(greaterThanOrEqualTo: photoCardButton.leadingAnchor, constant: BearySpace.lg),
            cardStack.trailingAnchor.constraint(lessThanOrEqualTo: photoCardButton.trailingAnchor, constant: -BearySpace.lg),
        ])
    }

    /// 草稿态一处刷新：预览、色块选中环与勾、选图卡描边、完成可用态。
    /// 任意色不在预置表里时，选中态落在彩虹圈上。
    private func updateDraftUI() {
        if let image = draftImage {
            previewCoverView.configure(image: image)
            previewPlusImageView.isHidden = true
        } else if let hex = draftColorHex, let color = BearyDiaryBookCoverView.color(fromHex: hex) {
            previewCoverView.configure(color: color)
            previewPlusImageView.isHidden = true
        } else {
            previewCoverView.configure(theme: .none)
            previewPlusImageView.isHidden = false
        }
        let selectedHex = draftImage == nil ? draftColorHex?.uppercased() : nil
        for button in swatchButtons {
            let isRainbow = button === rainbowButton
            let selected: Bool
            if let selectedHex = selectedHex {
                selected = isRainbow
                    ? !Self.presetColorHexes.contains(selectedHex)
                    : Self.presetColorHexes[button.tag] == selectedHex
            } else {
                selected = false
            }
            if let circle = button.viewWithTag(1) {
                circle.layer.borderWidth = selected ? 2 : 0
                circle.layer.bearyDynamicBorderColor = selected ? BearyColors.deepOrangeText : nil
            }
            button.viewWithTag(2)?.isHidden = !selected // cell 复用不播
            if selected {
                button.accessibilityTraits.insert(.selected)
            } else {
                button.accessibilityTraits.remove(.selected)
            }
        }
        let photoSelected = draftImage != nil
        photoCardButton.layer.borderWidth = photoSelected ? 2 : 1
        photoCardButton.layer.bearyDynamicBorderColor = photoSelected ? BearyColors.deepOrangeText : BearyColors.line
        if photoSelected {
            photoCardButton.accessibilityTraits.insert(.selected)
        } else {
            photoCardButton.accessibilityTraits.remove(.selected)
        }
        doneButton.setEnabledVisual(draftImage != nil || draftColorHex != nil)
    }

    @objc private func didTapBack() {
        photoRequest = nil
        dismiss(animated: BearyMotion.animated(true))
    }

    @objc private func didTapDone() {
        photoRequest = nil
        guard draftImage != nil || draftColorHex != nil else { return }
        let image = draftImage
        let hex = draftImage == nil ? draftColorHex : nil
        let changed = draftImageChanged
        dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            self?.onDone?(image, hex, changed)
        }
    }

    @objc private func didTapSwatch(_ sender: UIButton) {
        photoRequest = nil
        draftColorHex = Self.presetColorHexes[sender.tag]
        draftImage = nil
        draftImageChanged = false
        updateDraftUI()
    }

    /// 彩虹圈：系统颜色选择器选任意色；点完成才进草稿，取消不动。
    @objc private func didTapRainbow() {
        photoRequest = nil
        guard presentedViewController == nil else { return }
        let picker = UIColorPickerViewController()
        if let hex = draftColorHex, let color = BearyDiaryBookCoverView.color(fromHex: hex) {
            picker.selectedColor = color
        }
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    /// 选图卡：系统图片选择器（编辑资料同款 PHPicker）。
    @objc private func didTapPhotoCard() {
        guard ownerIsCurrent(), presentedViewController == nil else { return }
        guard BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) else {
            BearyPlusGate.presentPlusPage(from: self)
            return
        }
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        photoRequest = UUID()
        let picker = PHPickerViewController(configuration: config)
        activePicker = picker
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

    // MARK: - 系统 sheet 尺寸（编辑页同口径：内容高＋边距，超高封顶 88%）

    func updatePreferredContentSize(extraBottomInset: CGFloat) {
        // 顶距 lg＋内容＋钮上距 xxl＋完成钮高＋钮下距 sm＋底安全区；
        // 分段合成与编辑页同走一处（收口第 2 项）。
        let size = BearySystemSheet.composedContentSize(
            for: self,
            fittingHeights: BearySystemSheet.fittingHeights(
                for: [BearySystemSheet.FittingSegment(stackView, widthInset: BearySpace.lg * 2, maxWidth: 432)],
                sheetWidth: BearySystemSheet.sheetWidth(for: self)
            ),
            bottomPadding: BearySpace.lg + BearySpace.xxl
                + BearyButtonStyle.primaryPill(.ink).height + BearySpace.sm,
            extraBottomInset: extraBottomInset
        )
        guard abs(size.height - lastPreferredSheetHeight) > 0.5 else { return }
        lastPreferredSheetHeight = size.height
        BearySystemSheet.applyPreferredContentSize(size, for: self)
    }
}

extension BearyDiaryBookCustomCoverViewController: PHPickerViewControllerDelegate {

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        guard picker === activePicker, let request = photoRequest else { return }
        activePicker = nil
        guard acceptsPhoto(request), let result = results.first else {
            photoRequest = nil
            picker.dismiss(animated: BearyMotion.animated(true))
            return
        }
        let provider = result.itemProvider
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            photoRequest = nil
            picker.dismiss(animated: BearyMotion.animated(true))
            BearyToast.show(in: view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            return
        }
        // 退场与读图并行：两者都完成才呈现裁剪页（防退场中 presented 检查误杀）；
        // 读图失败 toast，不动草稿。
        picker.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            guard let self, self.acceptsPhoto(request) else { return }
            self.coverPickerDismissed = true
            self.maybePresentCoverCropEditor(request)
        }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.acceptsPhoto(request) else { return }
                guard let image = object as? UIImage else {
                    self.photoRequest = nil
                    BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
                    return
                }
                self.pickedCoverImage = image
                self.maybePresentCoverCropEditor(request)
            }
        }
    }

    /// 选图退场＋读图都完成才呈现 Mantis 裁剪页（固定 1:1）；确认后缩到
    /// 512px 进草稿、清纯色；取消不动草稿。
    private func maybePresentCoverCropEditor(_ request: UUID) {
        guard acceptsPhoto(request), coverPickerDismissed, let image = pickedCoverImage,
              viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        pickedCoverImage = nil
        coverPickerDismissed = false
        let handler = BearyMantisCropHandler(
            onCrop: { [weak self] cropped in
                guard let self, self.acceptsPhoto(request),
                      let resized = Self.resizedCoverImage(cropped), self.acceptsPhoto(request) else { return }
                self.draftImage = resized
                self.draftImageChanged = true
                self.draftColorHex = nil
                self.updateDraftUI()
            },
            onFinished: { [weak self] in
                guard let self, self.photoRequest == request || self.photoRequest == nil else { return }
                self.photoRequest = nil
                self.mantisCropHandler = nil
            })
        mantisCropHandler = handler
        let cropViewController = BearyMantisCrop.makeCropViewController(image: image, aspectRatio: 1)
        cropViewController.delegate = handler
        present(cropViewController, animated: BearyMotion.animated(true))
    }
}

extension BearyDiaryBookCustomCoverViewController: UIColorPickerViewControllerDelegate {

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        draftColorHex = BearyDiaryBookCoverView.hexString(from: viewController.selectedColor)
        draftImage = nil
        draftImageChanged = false
        updateDraftUI()
    }
}
