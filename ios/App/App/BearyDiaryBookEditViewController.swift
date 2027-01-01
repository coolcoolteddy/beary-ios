import PhotosUI
import UIKit

/// One sheet, one editor transaction. Cover controls are the former custom
/// cover page's own controls; no intermediate draft sheet or duplicate save.
final class BearyDiaryBookEditViewController: UIViewController, BearySystemSheetSizing {
    var onSaved: ((BearyDiaryBook) -> Void)?

    private static let coverImageJPEGQuality: CGFloat = 0.85
    private static let coverImagePixelSize: CGFloat = 512
    private static let presetColorHexes: [String] = [
        "#F3E7D7", "#F2B562", "#E8862E", "#C75B39",
        "#9E2B25", "#6B7F4E", "#2F4632", "#2A9D8F",
        "#4A7FA5", "#23405E", "#6E5A7E", "#B56576",
        "#E5989B", "#F4C6A5", "#A8C3BC",
    ]
    private static let swatchCircleSize: CGFloat = 30
    private static let swatchHitHeight: CGFloat = 44
    private static let fontChipHeight: CGFloat = 44
    private static let previewWidth: CGFloat = 150

    private enum CoverChoice: Equatable {
        case custom
        case theme(BearyProfileViewController.FestivalTheme)
    }

    private let editingBook: BearyDiaryBook?
    private let editorTransaction: BearyDiaryBookStore.EditorTransaction
    private let editorAccountId: Int
    private let editorAuthEpoch: Int
    private let editorSessionGeneration: Int
    private let initialDisplayName: String
    private let selectedTheme: BearyProfileViewController.FestivalTheme
    private var selectedChoice: CoverChoice
    private var pendingCoverImage: UIImage?
    private var coverIntent: BearyDiaryBookStore.EditorCoverIntent = .original
    private var pendingCoverColorHex: String?
    private var selectedCoverFont: String?
    private var didCommitSave = false
    private var previewFontID: String? {
        if let selectedCoverFont { return selectedCoverFont }
        guard let book = editingBook else { return nil }
        var draft = book
        if coverIntent == .color {
            draft.customCoverImageFileName = nil
            draft.customCoverImageKey = nil
            draft.customCoverColorHex = pendingCoverColorHex
        } else if coverIntent == .image { return nil }
        return draft.bearyCoverDisplayFontID
    }
    private var previewStyle: BearyDiaryBookCoverView.CoverNameStyle = .onDefault

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let nameField = UITextField()
    private let previewCoverView = BearyDiaryBookCoverView()
    private let saveButton = UIButton(type: .system)
    private let photoCardButton = UIButton(type: .custom)
    private let fontOptions = UIStackView()
    private var fontUnderlines: [UIView] = []
    private var previewShadowSize = CGSize.zero
    private var previewWidthConstraint: NSLayoutConstraint?
    private var scrollCompensation: NSLayoutConstraint?
    private var updatingCoverScroll = false
    private var fontChips: [UIButton] = []
    private var fontScrollViews: [UIScrollView] = []
    private var didScrollFontChipsToSelected = false
    private var swatchButtons: [UIButton] = []
    private var rainbowButton: UIButton?
    private var lastPreferredSheetHeight: CGFloat = 0
    private var pendingSheetHeight: CGFloat?

    private var mantisCropHandler: BearyMantisCropHandler?
    private weak var activePicker: PHPickerViewController?
    private var photoRequest: UUID? {
        didSet {
            pickedCoverImage = nil
            coverPickerDismissed = false
            if isViewLoaded { updateSaveEnabled() }
        }
    }
    private var pickedCoverImage: UIImage?
    private var coverPickerDismissed = false

    init(book: BearyDiaryBook?) {
        editingBook = book
        editorAccountId = SessionManager.shared.currentUser?.id ?? -1
        editorAuthEpoch = SessionManager.shared.currentAuthEpoch
        editorSessionGeneration = SessionManager.shared.currentSessionGeneration
        editorTransaction = BearyDiaryBookStore.EditorTransaction(book: book, admission: BearyDiaryBookStore.editorAdmission())
        initialDisplayName = book?.bearyCoverDisplayName ?? ""
        selectedTheme = BearyProfileViewController.FestivalTheme(rawValue: book?.coverTheme ?? "none") ?? .none
        if book == nil {
            selectedChoice = .custom
            pendingCoverColorHex = "#F3E7D7"
            coverIntent = .color
            selectedCoverFont = BearyLanguageResolver.isChinese ? "songti" : "new_york"
        } else if book?.customCoverImageFileName != nil || book?.customCoverImageKey != nil {
            selectedChoice = .custom
            if let fileName = book?.customCoverImageFileName,
               let data = BearyDiaryBookStore.loadCoverImageData(accountId: editorAccountId, fileName: fileName) {
                pendingCoverImage = UIImage(data: data)
            }
            selectedCoverFont = book?.coverFont
        } else if let hex = book?.customCoverColorHex, !hex.isEmpty {
            selectedChoice = .custom
            pendingCoverColorHex = hex
            selectedCoverFont = book?.coverFont
        } else {
            selectedChoice = .theme(selectedTheme)
            coverIntent = .theme
            selectedCoverFont = book?.coverFont
        }
        super.init(nibName: nil, bundle: nil)
        nameField.text = initialDisplayName
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        buildLayout()
        updateDraftUI()
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        updatePreferredSheetHeight()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        sheetPresentationController?.prefersGrabberVisible = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        sheetPresentationController?.prefersGrabberVisible = false
        flushPendingSheetHeight()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // A cover picker may cover this sheet temporarily; only actual exit
        // invalidates an outstanding crop/read. No async completion commits.
        if isBeingDismissed || presentingViewController == nil { photoRequest = nil }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let bookHost = previewCoverView.superview, previewShadowSize != bookHost.bounds.size {
            previewShadowSize = bookHost.bounds.size
            BearyShadow.updateLayeredShadow(on: bookHost)
        }
        maintainScrollTravel()
        updatePreferredSheetHeight()
        scrollFontChipsToSelectedIfNeeded()
    }

    // Keep at least the 80-point interaction even when the initial content
    // fits the sheet. Never compete with the shared keyboard inset.
    private func maintainScrollTravel() {
        guard !nameField.isFirstResponder, !updatingCoverScroll, scrollView.bounds.height > 0 else { return }
        let extra = max(0, 80 - (scrollView.contentSize.height - scrollView.bounds.height))
        let insetTolerance: CGFloat = 0.5
        guard abs(scrollView.contentInset.bottom - extra) > insetTolerance else { return }
        updatingCoverScroll = true
        var inset = scrollView.contentInset
        inset.bottom = extra
        scrollView.contentInset = inset
        updatingCoverScroll = false
    }

    private func buildLayout() {
        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        let cancel = UIButton(type: .system)
        cancel.translatesAutoresizingMaskIntoConstraints = false
        cancel.setTitle(NSLocalizedString("common.cancel", comment: ""), for: .normal)
        cancel.setTitleColor(BearyColors.ink, for: .normal)
        cancel.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        cancel.titleLabel?.adjustsFontForContentSizeCategory = true
        cancel.addTarget(self, action: #selector(didTapCancel), for: .touchUpInside)
        cancel.bearyAddPressFeedback()
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.setTitle(NSLocalizedString("common.done", comment: ""), for: .normal)
        saveButton.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        saveButton.setTitleColor(BearyColors.gray, for: .disabled)
        saveButton.titleLabel?.font = BearyDynamicType.buttonFont()
        saveButton.titleLabel?.adjustsFontForContentSizeCategory = true
        saveButton.addTarget(self, action: #selector(didTapSave), for: .touchUpInside)
        saveButton.bearyAddPressFeedback()
        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        BearySheetChrome.configureTitle(title)
        title.text = NSLocalizedString(editingBook == nil ? "books.create" : "books.rename", comment: "")
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for item in [cancel, title, saveButton] { header.addSubview(item) }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.delaysContentTouches = false
        scrollView.keyboardDismissMode = .interactive
        scrollView.delegate = self
        scrollView.alwaysBounceVertical = true
        scrollView.contentInsetAdjustmentBehavior = .never
        view.bearyInstallTapToDismissKeyboard()
        view.addSubview(scrollView)
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.spacing = BearySpace.md
        stackView.alignment = .fill
        scrollView.addSubview(stackView)

        let previewWrap = UIView()
        previewWrap.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(previewWrap)
        let bookHost = UIView()
        bookHost.translatesAutoresizingMaskIntoConstraints = false
        previewWrap.addSubview(bookHost)
        bookHost.addSubview(previewCoverView)
        previewCoverView.layer.cornerRadius = BearyCorners.single
        BearyShadow.applyL1(to: bookHost, cornerRadius: BearyCorners.single)
        let preferredWidth = bookHost.widthAnchor.constraint(equalToConstant: Self.previewWidth)
        preferredWidth.priority = .defaultHigh
        previewWidthConstraint = preferredWidth
        let editTitle = UIButton(type: .custom)
        editTitle.translatesAutoresizingMaskIntoConstraints = false
        editTitle.accessibilityLabel = NSLocalizedString("books.name_placeholder", comment: "")
        editTitle.addTarget(self, action: #selector(focusNameField), for: .touchUpInside)
        bookHost.addSubview(editTitle)
        let spine = UIView()
        spine.translatesAutoresizingMaskIntoConstraints = false
        spine.backgroundColor = BearyColors.alpha(BearyColors.ink, 0.14)
        spine.isUserInteractionEnabled = false
        let spineLine = UIView()
        spineLine.translatesAutoresizingMaskIntoConstraints = false
        spineLine.backgroundColor = BearyColors.alpha(BearyColors.bg, 0.25)
        spineLine.isUserInteractionEnabled = false
        previewCoverView.addSubview(spine)
        previewCoverView.addSubview(spineLine)
        NSLayoutConstraint.activate([
            bookHost.centerXAnchor.constraint(equalTo: previewWrap.centerXAnchor),
            bookHost.topAnchor.constraint(equalTo: previewWrap.topAnchor),
            bookHost.bottomAnchor.constraint(equalTo: previewWrap.bottomAnchor),
            bookHost.widthAnchor.constraint(lessThanOrEqualTo: previewWrap.widthAnchor),
            preferredWidth,
            bookHost.heightAnchor.constraint(equalTo: bookHost.widthAnchor, multiplier: 4.0 / 3.0),
            previewCoverView.topAnchor.constraint(equalTo: bookHost.topAnchor),
            previewCoverView.bottomAnchor.constraint(equalTo: bookHost.bottomAnchor),
            previewCoverView.leadingAnchor.constraint(equalTo: bookHost.leadingAnchor),
            previewCoverView.trailingAnchor.constraint(equalTo: bookHost.trailingAnchor),
            editTitle.topAnchor.constraint(equalTo: bookHost.topAnchor),
            editTitle.bottomAnchor.constraint(equalTo: bookHost.bottomAnchor),
            editTitle.leadingAnchor.constraint(equalTo: bookHost.leadingAnchor),
            editTitle.trailingAnchor.constraint(equalTo: bookHost.trailingAnchor),
            spine.leadingAnchor.constraint(equalTo: previewCoverView.leadingAnchor),
            spine.topAnchor.constraint(equalTo: previewCoverView.topAnchor),
            spine.bottomAnchor.constraint(equalTo: previewCoverView.bottomAnchor),
            spine.widthAnchor.constraint(equalTo: previewCoverView.widthAnchor, multiplier: 0.08),
            spineLine.leadingAnchor.constraint(equalTo: spine.trailingAnchor),
            spineLine.topAnchor.constraint(equalTo: spine.topAnchor),
            spineLine.bottomAnchor.constraint(equalTo: spine.bottomAnchor),
            spineLine.widthAnchor.constraint(equalToConstant: 1),
        ])

        BearyFormField.configure(nameField, placeholder: NSLocalizedString("books.name_placeholder", comment: ""),
            accessibilityLabel: NSLocalizedString("books.name_placeholder", comment: ""), font: BearyDynamicType.diaryBodyFont(),
            returnKeyType: .done, clearButtonMode: .always, delegate: self,
            changeTarget: self, changeAction: #selector(nameChanged))
        let nameContainer = BearyInputContainer(content: nameField,
            insets: UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.lg),
            fixedHeight: BearyInputMetrics.standardHeight)

        // Two rows use the original palette and stay paired on narrow widths.
        let paletteScroll = UIScrollView()
        paletteScroll.translatesAutoresizingMaskIntoConstraints = false
        paletteScroll.showsHorizontalScrollIndicator = false
        paletteScroll.delaysContentTouches = false
        let paletteStack = UIStackView(arrangedSubviews: makeSwatchRows())
        paletteStack.translatesAutoresizingMaskIntoConstraints = false
        paletteStack.axis = .vertical
        paletteStack.spacing = 0
        paletteScroll.addSubview(paletteStack)
        let paletteWidth = paletteStack.widthAnchor.constraint(equalTo: paletteScroll.frameLayoutGuide.widthAnchor)
        paletteWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            paletteStack.topAnchor.constraint(equalTo: paletteScroll.contentLayoutGuide.topAnchor),
            paletteStack.bottomAnchor.constraint(equalTo: paletteScroll.contentLayoutGuide.bottomAnchor),
            paletteStack.leadingAnchor.constraint(equalTo: paletteScroll.contentLayoutGuide.leadingAnchor),
            paletteStack.trailingAnchor.constraint(equalTo: paletteScroll.contentLayoutGuide.trailingAnchor),
            paletteStack.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.swatchHitHeight * 8),
            paletteWidth,
            paletteScroll.heightAnchor.constraint(equalTo: paletteStack.heightAnchor),
        ])

        buildPhotoCard()
        fontOptions.axis = .vertical
        fontOptions.spacing = BearySpace.xs
        fontOptions.alignment = .fill
        for (key, fonts) in [("books.cover_font.chinese", BearyBookCoverFont.chinese),
                             ("books.cover_font.english", BearyBookCoverFont.english)] {
            let caption = optionLabel(NSLocalizedString(key, comment: ""), font: BearyDynamicType.captionFont(), color: BearyColors.gray)
            fontOptions.addArrangedSubview(caption)
            fontOptions.addArrangedSubview(makeFontRow(fonts: fonts))
        }
        refreshFontChips()

        stackView.addArrangedSubview(nameContainer)
        stackView.addArrangedSubview(fontOptions)
        let solidHeading = optionLabel(NSLocalizedString("books.cover_custom_solid", comment: ""), font: BearyDynamicType.secondaryFont())
        stackView.addArrangedSubview(solidHeading)
        stackView.setCustomSpacing(BearySpace.xs, after: solidHeading)
        stackView.addArrangedSubview(paletteScroll)
        let photoHeading = optionLabel(NSLocalizedString("books.cover_custom_photo", comment: ""))
        stackView.addArrangedSubview(photoHeading)
        stackView.addArrangedSubview(photoCardButton)
        stackView.setCustomSpacing(BearySpace.sm, after: photoHeading)
        stackView.setCustomSpacing(BearySpace.lg, after: nameContainer)
        stackView.setCustomSpacing(BearySpace.lg, after: fontOptions)
        stackView.setCustomSpacing(BearySpace.lg, after: paletteScroll)
        let stackTop = stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: BearySpace.sm)
        scrollCompensation = stackTop
        let headerHeight = header.heightAnchor.constraint(equalToConstant: BearySheetChrome.listRowMinHeight)
        headerHeight.priority = .defaultHigh
        headerHeight.isActive = true
        let stackWidth = stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -BearySpace.lg * 2)
        stackWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight),
            cancel.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            cancel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            cancel.topAnchor.constraint(greaterThanOrEqualTo: header.topAnchor),
            cancel.bottomAnchor.constraint(lessThanOrEqualTo: header.bottomAnchor),
            cancel.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight),
            saveButton.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            saveButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            saveButton.topAnchor.constraint(greaterThanOrEqualTo: header.topAnchor),
            saveButton.bottomAnchor.constraint(lessThanOrEqualTo: header.bottomAnchor),
            saveButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            saveButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight),
            title.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            title.leadingAnchor.constraint(greaterThanOrEqualTo: cancel.trailingAnchor, constant: BearySpace.sm),
            title.trailingAnchor.constraint(lessThanOrEqualTo: saveButton.leadingAnchor, constant: -BearySpace.sm),
            previewWrap.topAnchor.constraint(equalTo: header.bottomAnchor, constant: BearySpace.sm),
            previewWrap.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            previewWrap.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            scrollView.topAnchor.constraint(equalTo: previewWrap.bottomAnchor, constant: BearySpace.sm),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.contentLayoutGuide.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            stackTop,
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -BearySpace.lg),
            stackView.centerXAnchor.constraint(equalTo: scrollView.contentLayoutGuide.centerXAnchor),
            stackView.widthAnchor.constraint(lessThanOrEqualToConstant: 432),
            stackView.widthAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.widthAnchor, constant: -BearySpace.lg * 2),
            stackWidth,
        ])
    }

    @objc private func focusNameField() { nameField.becomeFirstResponder() }

    private func optionLabel(_ text: String, font: UIFont = BearyDynamicType.secondaryFont(), color: UIColor = BearyColors.ink) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font
        label.textColor = color
        label.adjustsFontForContentSizeCategory = true
        return label
    }

    private func makeFontRow(fonts: [BearyBookCoverFont]) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.delaysContentTouches = false
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.xs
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
            chip.titleLabel?.font = font.uiFont(size: BearyDynamicType.buttonRegularFont().pointSize)
            chip.titleLabel?.adjustsFontForContentSizeCategory = true
            chip.titleLabel?.lineBreakMode = .byTruncatingTail
            chip.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.sm, bottom: BearySpace.sm, right: BearySpace.sm)
            chip.backgroundColor = .clear
            chip.accessibilityLabel = font.displayName
            chip.addTarget(self, action: #selector(fontChipTapped(_:)), for: .touchUpInside)
            chip.bearyAddPressFeedback()
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.fontChipHeight).isActive = true
            chip.widthAnchor.constraint(greaterThanOrEqualToConstant: 58).isActive = true
            let wave = makeFontUnderline()
            chip.addSubview(wave)
            NSLayoutConstraint.activate([
                wave.centerXAnchor.constraint(equalTo: chip.centerXAnchor),
                wave.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -4),
                wave.widthAnchor.constraint(equalToConstant: 29),
                wave.heightAnchor.constraint(equalToConstant: 6)
            ])
            row.addArrangedSubview(chip)
            fontChips.append(chip)
            fontUnderlines.append(wave)
        }
        fontScrollViews.append(scrollView)
        return scrollView
    }

    private func makeFontUnderline() -> UIView {
        let wave = UIView()
        wave.translatesAutoresizingMaskIntoConstraints = false
        wave.isUserInteractionEnabled = false
        wave.isAccessibilityElement = false
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 2, y: 3))
        path.addQuadCurve(to: CGPoint(x: 8, y: 3), controlPoint: CGPoint(x: 5, y: 1))
        path.addQuadCurve(to: CGPoint(x: 14, y: 3), controlPoint: CGPoint(x: 11, y: 5))
        path.addQuadCurve(to: CGPoint(x: 20, y: 3), controlPoint: CGPoint(x: 17, y: 1))
        path.addQuadCurve(to: CGPoint(x: 27, y: 3), controlPoint: CGPoint(x: 23.5, y: 5))
        let line = CAShapeLayer()
        line.path = path.cgPath
        line.fillColor = UIColor.clear.cgColor
        line.strokeColor = BearyColors.orange.cgColor
        line.lineWidth = 2.6
        line.lineCap = .round
        wave.layer.addSublayer(line)
        return wave
    }

    private func refreshFontChips() {
        for (index, chip) in fontChips.enumerated() {
            let selected = BearyBookCoverFont.all[index].id == previewFontID
            chip.setTitleColor(BearyColors.ink, for: .normal)
            fontUnderlines[index].isHidden = !selected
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
        guard !didScrollFontChipsToSelected, let selectedCoverFont = previewFontID,
              let index = BearyBookCoverFont.all.firstIndex(where: { $0.id == selectedCoverFont }),
              fontChips.indices.contains(index) else { return }
        let chip = fontChips[index]
        guard chip.bounds.width > 0, let scrollView = fontScrollViews.first(where: { chip.isDescendant(of: $0) }) else { return }
        didScrollFontChipsToSelected = true
        let rect = chip.convert(chip.bounds, to: scrollView)
        scrollView.scrollRectToVisible(rect.insetBy(dx: -BearySpace.lg, dy: 0), animated: false)
    }

    /// Update the same cover title; do not recreate its photo/theme on every keystroke.
    private func refreshCoverNamePreview() {
        let empty = (nameField.text ?? "").trimmed.isEmpty
        let liftsTitle: Bool
        switch previewStyle { case .onImageOrTheme: liftsTitle = false; default: liftsTitle = true }
        previewCoverView.setCoverNamePreview(name: empty ? NSLocalizedString("books.name_placeholder", comment: "") : nameField.text,
                                             fontId: previewFontID, style: previewStyle, raisedTitle: liftsTitle, placeholder: empty)
    }

    @objc private func nameChanged() {
        updateSaveEnabled()
        refreshCoverNamePreview()
    }

    private func updateSaveEnabled() {
        let enabled = !(nameField.text ?? "").trimmed.isEmpty && !didCommitSave && photoRequest == nil
        saveButton.isEnabled = enabled
        saveButton.accessibilityHint = enabled ? nil : NSLocalizedString("books.name_placeholder", comment: "")
    }

    @objc private func didTapCancel() {
        photoRequest = nil
        dismiss(animated: BearyMotion.animated(true))
    }

    private func acceptsPhoto(_ request: UUID) -> Bool {
        guard photoRequest == request else { return false }
        guard !isBeingDismissed, !didCommitSave,
              BearyDiaryBookStore.EditorCover.acceptsPhotoResult(request, active: photoRequest,
                ownerIsCurrent: editorOwnerIsCurrent,
                hasPlus: BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)) else {
            photoRequest = nil
            return false
        }
        return true
    }

    private var editorOwnerIsCurrent: Bool {
        editorAccountId == (SessionManager.shared.currentUser?.id ?? -1)
            && editorAuthEpoch == SessionManager.shared.currentAuthEpoch
            && editorSessionGeneration == SessionManager.shared.currentSessionGeneration
            && editorTransaction.admission != nil
            && editorTransaction.admission == BearyDiaryBookStore.editorAdmission()
    }

    @objc private func didTapSave() {
        let enteredName = (nameField.text ?? "").trimmed
        guard !enteredName.isEmpty, !didCommitSave, photoRequest == nil,
              presentedViewController == nil else { return }
        // An unchanged translated default-book label is just presentation,
        // never a rename of the stored original name.
        let name = enteredName == initialDisplayName.trimmed ? (editingBook?.name ?? enteredName) : enteredName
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
            transaction: editorTransaction, name: name, theme: editingBook?.coverTheme ?? selectedTheme.rawValue,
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
        saveButton.isEnabled = false
        dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            guard let self = self, self.editorOwnerIsCurrent else { return }
            self.onSaved?(committed)
        }
    }

    // MARK: - Keyboard / sheet sizing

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
        view.setNeedsLayout()
    }

    // MARK: - 系统 sheet 尺寸（邀请页同款：内容高＋边距，超高封顶 88%）

    private func updatePreferredSheetHeight(extraBottomInset: CGFloat = 0) {
        // Budget the full 200pt cover once. Shrinking it during scroll changes
        // only the local header layout, never the whole sheet's detent.
        let size = BearySystemSheet.composedContentSize(
            for: self,
            fittingHeights: BearySystemSheet.fittingHeights(
                for: [BearySystemSheet.FittingSegment(stackView, widthInset: BearySpace.lg * 2, maxWidth: 432)],
                sheetWidth: BearySystemSheet.sheetWidth(for: self)
            ),
            bottomPadding: BearySpace.lg + BearySpace.sm * 3 + BearySheetChrome.listRowMinHeight + 200,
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

    // Ring and check share the selected swatch centre.
    private func makeSwatchOutline() -> UIView {
        let outline = UIView()
        outline.translatesAutoresizingMaskIntoConstraints = false
        outline.tag = 2
        outline.isUserInteractionEnabled = false
        outline.isAccessibilityElement = false
        outline.layer.cornerRadius = (Self.swatchCircleSize + 10) / 2
        outline.layer.borderWidth = 2
        outline.layer.bearyDynamicBorderColor = BearyColors.ink
        outline.isHidden = true
        return outline
    }

    private func makeSwatchButton(color: UIColor?) -> UIButton {
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        let circle = UIView()
        circle.translatesAutoresizingMaskIntoConstraints = false
        circle.backgroundColor = color ?? BearyColors.surface2
        circle.layer.cornerRadius = Self.swatchCircleSize / 2
        circle.isUserInteractionEnabled = false
        let outline = makeSwatchOutline()
        let check = UIImageView(image: BearyIconImages.image(named: "icon_check", pointSize: 17))
        check.translatesAutoresizingMaskIntoConstraints = false
        check.tintColor = color.map(BearyDiaryBookCoverView.isLightColor) == false ? .white : .black
        check.contentMode = .scaleAspectFit
        check.tag = 3
        check.isUserInteractionEnabled = false
        check.isAccessibilityElement = false
        check.isHidden = true
        for item in [circle, outline, check] { button.addSubview(item) }
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: Self.swatchHitHeight),
            circle.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            circle.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            circle.widthAnchor.constraint(equalToConstant: Self.swatchCircleSize),
            circle.heightAnchor.constraint(equalToConstant: Self.swatchCircleSize),
            outline.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            outline.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            outline.widthAnchor.constraint(equalToConstant: 40),
            outline.heightAnchor.constraint(equalToConstant: 40),
            check.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
            check.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: 17),
            check.heightAnchor.constraint(equalToConstant: 17),
        ])
        button.bearyAddPressFeedback()
        return button
    }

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
        let outline = makeSwatchOutline()
        button.addSubview(ringView)
        button.addSubview(outline)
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
            outline.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            outline.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            outline.widthAnchor.constraint(equalToConstant: 40),
            outline.heightAnchor.constraint(equalToConstant: 40),
        ])
        button.bearyAddPressFeedback()
        return button
    }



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
        title.numberOfLines = 0
        title.font = BearyDynamicType.secondaryFont()
        title.adjustsFontForContentSizeCategory = true
        title.textColor = BearyColors.ink
        title.textAlignment = .center
        title.text = NSLocalizedString("books.cover_custom_photo_pick", comment: "")
        title.isUserInteractionEnabled = false
        photoCardButton.accessibilityHint = NSLocalizedString("books.cover_custom_photo_hint", comment: "")
        let subtitle = optionLabel(NSLocalizedString("books.cover_custom_photo_hint", comment: ""),
                                   font: BearyDynamicType.captionFont(), color: BearyColors.gray)
        subtitle.textAlignment = .center
        subtitle.numberOfLines = 0
        let cardStack = UIStackView(arrangedSubviews: [icon, title, subtitle])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.alignment = .center
        cardStack.spacing = BearySpace.sm
        cardStack.isUserInteractionEnabled = false
        cardStack.accessibilityElementsHidden = true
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

    private func updateDraftUI() {
        if let image = pendingCoverImage, selectedChoice == .custom {
            previewCoverView.configure(image: image)
            previewStyle = .onImageOrTheme
        } else if let hex = pendingCoverColorHex, let color = BearyDiaryBookCoverView.color(fromHex: hex),
                  selectedChoice == .custom {
            previewCoverView.configure(color: color)
            previewStyle = .onSolid(color)
        } else {
            // A missing old photo keeps its file/key at save, not a made-up image.
            // Preview the same local static theme fallback without a new fetch.
            previewCoverView.configure(theme: selectedTheme)
            previewStyle = selectedTheme == .none ? .onDefault : .onImageOrTheme
        }
        let selectedHex = selectedChoice == .custom && pendingCoverImage == nil ? pendingCoverColorHex?.uppercased() : nil
        for button in swatchButtons {
            let isRainbow = button === rainbowButton
            let selected = selectedHex.map { value in
                isRainbow ? !Self.presetColorHexes.contains(value) : Self.presetColorHexes[button.tag] == value
            } ?? false
            button.viewWithTag(2)?.isHidden = !selected
            button.viewWithTag(3)?.isHidden = !selected
            if selected { button.accessibilityTraits.insert(.selected) }
            else { button.accessibilityTraits.remove(.selected) }
        }
        let photoSelected = selectedChoice == .custom && (pendingCoverImage != nil ||
            (coverIntent == .original && (editingBook?.customCoverImageKey != nil || editingBook?.customCoverImageFileName != nil)))
        photoCardButton.layer.borderWidth = photoSelected ? 2 : 1
        photoCardButton.layer.bearyDynamicBorderColor = photoSelected ? BearyColors.deepOrangeText : BearyColors.line
        if photoSelected { photoCardButton.accessibilityTraits.insert(.selected) }
        else { photoCardButton.accessibilityTraits.remove(.selected) }
        refreshFontChips()
        refreshCoverNamePreview()
        updateSaveEnabled()
    }

    private func applyColor(_ hex: String) {
        guard editorOwnerIsCurrent, !didCommitSave else { return }
        // Beary-Book-Fonts-First: the existing solid cover interpolates its
        // background colour for 150ms; no image snapshot, no extra motion.
        // Read the currently displayed colour so rapid swatches retarget
        // from the in-flight frame instead of flashing the old model colour.
        let layer = previewCoverView.layer
        let previousColor: CGColor?
        if case .onSolid = previewStyle, viewIfLoaded?.window != nil,
           BearyMotion.animated(true), UIView.areAnimationsEnabled, !UIAccessibility.isReduceMotionEnabled {
            previousColor = layer.presentation()?.backgroundColor ?? layer.backgroundColor
        } else {
            previousColor = nil
        }
        layer.removeAnimation(forKey: "bearyBookSolidColour")
        photoRequest = nil
        pendingCoverColorHex = hex
        pendingCoverImage = nil
        coverIntent = .color
        selectedChoice = .custom
        updateDraftUI()
        if let previousColor, let next = layer.backgroundColor, previousColor != next {
            let fade = CABasicAnimation(keyPath: "backgroundColor")
            fade.fromValue = previousColor
            fade.toValue = next
            fade.duration = 0.15
            fade.timingFunction = CAMediaTimingFunction(name: .default)
            layer.add(fade, forKey: "bearyBookSolidColour")
        }
    }

    @objc private func didTapSwatch(_ sender: UIButton) {
        guard Self.presetColorHexes.indices.contains(sender.tag) else { return }
        applyColor(Self.presetColorHexes[sender.tag])
    }

    @objc private func didTapRainbow() {
        guard editorOwnerIsCurrent, presentedViewController == nil else { return }
        photoRequest = nil
        let picker = UIColorPickerViewController()
        if let hex = pendingCoverColorHex, let color = BearyDiaryBookCoverView.color(fromHex: hex) {
            picker.selectedColor = color
        }
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    @objc private func didTapPhotoCard() {
        guard editorOwnerIsCurrent, presentedViewController == nil else { return }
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

}

extension BearyDiaryBookEditViewController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView, !updatingCoverScroll, !nameField.isFirstResponder,
              scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating,
              let width = previewWidthConstraint else { return }
        let progress = min(1, max(0, (scrollView.contentOffset.y + scrollView.adjustedContentInset.top) / 80))
        let next = Self.previewWidth - 60 * progress
        guard abs(next - width.constant) > 0.25 else { return }
        updatingCoverScroll = true
        // Header and controls follow the same scroll distance, not twice it.
        // Reclaim exactly the height that the sticky cover has given back.
        width.constant = next
        scrollCompensation?.constant = BearySpace.sm + 80 * progress
        UIView.performWithoutAnimation { view.layoutIfNeeded() }
        updatingCoverScroll = false
        maintainScrollTravel()
    }
}

extension BearyDiaryBookEditViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}

extension BearyDiaryBookEditViewController: PHPickerViewControllerDelegate {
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
                self.pendingCoverImage = resized
                self.coverIntent = .image
                self.selectedChoice = .custom
                self.pendingCoverColorHex = nil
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

extension BearyDiaryBookEditViewController: UIColorPickerViewControllerDelegate {

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        guard editorOwnerIsCurrent, !didCommitSave else { return }
        applyColor(BearyDiaryBookCoverView.hexString(from: viewController.selectedColor))
    }
}
