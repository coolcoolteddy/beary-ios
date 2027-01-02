import PhotosUI
import UIKit

// Book-Paper final HTML uses miniature artwork-specific values, not the
// ordinary settings-card tokens. Keep the paired samples, swatch ring and
// full paper transition at those approved dimensions.
private enum BearyBookPaperPreviewMetrics {
    static let swatchCorner: CGFloat = 5
    static let leafCorner: CGFloat = 6
    static let selectionCorner = swatchCorner+2
    static let badgeDiameter: CGFloat = 17
    static let badgeRadius = badgeDiameter/2
    static let gridGap: CGFloat = 15
    static let captionGap: CGFloat = 6
    static let fullDateSize: CGFloat = 12
    static let fullTitleSize: CGFloat = 21
    static let readerDuration: TimeInterval = 0.410
    static let paperColor = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red:0.192,green:0.188,blue:0.180,alpha:1)
            : UIColor(red:1,green:0.996,blue:0.980,alpha:1)
    }
}

/// The paper pair is drawn at its original natural size and scaled as a
/// whole into the *actual* reserved viewport. Auto Layout never positions a
/// transformed view and image/text intrinsic size cannot lengthen that slot.
private final class BearyBookPreviewViewport: UIView {
    let pair = UIView()
    private(set) var naturalSize = CGSize.zero

    init() {
        super.init(frame: .zero)
        pair.autoresizingMask = []
        addSubview(pair)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setNaturalSize(_ size: CGSize) {
        guard naturalSize != size else { return }
        naturalSize = size
        pair.bounds = CGRect(origin: .zero, size: size)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard naturalSize.width > 0, naturalSize.height > 0,
              bounds.width > 0, bounds.height > 0 else { return }
        let scale = min(1, bounds.width / naturalSize.width, bounds.height / naturalSize.height)
        pair.bounds = CGRect(origin: .zero, size: naturalSize)
        pair.center = CGPoint(x: bounds.midX, y: bounds.minY + naturalSize.height * scale / 2)
        pair.transform = CGAffineTransform(scaleX: scale, y: scale)
    }
}

/// One sheet, one editor transaction. Cover controls are the former custom
/// cover page's own controls; no intermediate draft sheet or duplicate save.
final class BearyDiaryBookEditViewController: UIViewController, BearySystemSheetSizing {
    var onSaved: ((BearyDiaryBook) -> Void)?

    private static let coverImageJPEGQuality: CGFloat = 0.85
    private static let coverImagePixelSize: CGFloat = 512
    private static let presetColorHexes = BearyBookCoverPalette.solidHexes
    private static let swatchCircleSize: CGFloat = 30
    private static let swatchHitHeight: CGFloat = 44
    private static let fontChipHeight: CGFloat = 44
    private static let previewWidth: CGFloat = 130
    private static let previewTravel: CGFloat = 100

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
    private var selectedPaperStyle: BearyBookPaperStyle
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
    private let previewWrap = BearyBookPreviewViewport()
    private var previewPair: UIView { previewWrap.pair }
    private let paperSample = BearyBookPaperSampleView(miniature: true)
    private let paperPreviewButton = UIButton(type: .custom)
    private let paperThemeButton = UIButton(type: .custom)
    private var paperChoices: [BearyBookPaperChoiceButton] = []
    private var previewHeightConstraint: NSLayoutConstraint?
    private var previewGapConstraint: NSLayoutConstraint?
    private let saveButton = UIButton(type: .system)
    private let photoCardButton = UIButton(type: .custom)
    private let fontOptions = UIStackView()
    private var fontUnderlines: [UIView] = []
    private var previewShadowSize = CGSize.zero
    private var previewScrollScale: CGFloat = 1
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
        selectedPaperStyle = book?.paperStyle ?? .none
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
        } else if let hex = book?.bearyDisplaySolidHex {
            // Existing true depth themes use the same stable projection as
            // drawer/header covers. This is not an explicit colour change.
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
            if let pageHost = paperSample.superview { BearyShadow.updateLayeredShadow(on:pageHost) }
        }
        updatePreviewGeometry(layOut: false)
        maintainScrollTravel()
        updatePreferredSheetHeight()
        scrollFontChipsToSelectedIfNeeded()
        refreshPaperThemeIcon()
        let compact = (view.window?.bounds.height ?? view.bounds.height) <= 700
        paperChoices.forEach { $0.updateCompact(compact) }
    }

    // Keep the full 100-point paper-pair interaction even when the initial content
    // fits the sheet. Never compete with the shared keyboard inset.
    private func maintainScrollTravel() {
        guard !nameField.isFirstResponder, !updatingCoverScroll, scrollView.bounds.height > 0 else { return }
        let extra = max(0, Self.previewTravel - (scrollView.contentSize.height - scrollView.bounds.height))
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
        title.text = NSLocalizedString(editingBook == nil ? "books.create" : "books.paper.editor_title", comment: "")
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

        previewWrap.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(previewWrap)
        previewWrap.setNaturalSize(CGSize(width: Self.previewWidth * 2 + 18, height: Self.previewWidth * 4 / 3))
        let bookHost = UIView()
        bookHost.translatesAutoresizingMaskIntoConstraints = false
        previewPair.addSubview(bookHost)
        bookHost.addSubview(previewCoverView)
        let pageHost = UIView()
        pageHost.translatesAutoresizingMaskIntoConstraints = false
        previewPair.addSubview(pageHost)
        let backLeaf = UIView()
        backLeaf.translatesAutoresizingMaskIntoConstraints = false
        backLeaf.backgroundColor = BearyBookPaperPreviewMetrics.paperColor
        backLeaf.layer.cornerRadius = BearyBookPaperPreviewMetrics.leafCorner
        backLeaf.alpha = 0.84
        backLeaf.isUserInteractionEnabled = false
        pageHost.addSubview(backLeaf)
        paperSample.translatesAutoresizingMaskIntoConstraints = false
        paperSample.isUserInteractionEnabled = false
        pageHost.addSubview(paperSample)
        paperPreviewButton.translatesAutoresizingMaskIntoConstraints = false
        paperPreviewButton.accessibilityLabel = NSLocalizedString("books.paper.preview.open", comment: "")
        paperPreviewButton.addTarget(self, action: #selector(didTapPaperPreview), for: .touchUpInside)
        pageHost.addSubview(paperPreviewButton)
        let gap = pageHost.leadingAnchor.constraint(equalTo: bookHost.trailingAnchor, constant: 18)
        previewGapConstraint = gap
        let previewHeight = previewWrap.heightAnchor.constraint(equalToConstant: Self.previewWidth*4/3)
        previewHeightConstraint = previewHeight
        NSLayoutConstraint.activate([
            previewHeight,
            bookHost.leadingAnchor.constraint(equalTo: previewPair.leadingAnchor),
            pageHost.trailingAnchor.constraint(equalTo: previewPair.trailingAnchor),
            bookHost.topAnchor.constraint(equalTo: previewPair.topAnchor),
            bookHost.bottomAnchor.constraint(equalTo: previewPair.bottomAnchor),
            pageHost.topAnchor.constraint(equalTo: bookHost.topAnchor),
            pageHost.bottomAnchor.constraint(equalTo: bookHost.bottomAnchor),
            pageHost.widthAnchor.constraint(equalTo: bookHost.widthAnchor),
            gap,
            backLeaf.topAnchor.constraint(equalTo: pageHost.topAnchor,constant:2),
            backLeaf.leadingAnchor.constraint(equalTo: pageHost.leadingAnchor,constant:3),
            backLeaf.trailingAnchor.constraint(equalTo: pageHost.trailingAnchor,constant:2),
            backLeaf.bottomAnchor.constraint(equalTo: pageHost.bottomAnchor,constant:2),
            paperSample.topAnchor.constraint(equalTo: pageHost.topAnchor),
            paperSample.leadingAnchor.constraint(equalTo: pageHost.leadingAnchor),
            paperSample.trailingAnchor.constraint(equalTo: pageHost.trailingAnchor),
            paperSample.bottomAnchor.constraint(equalTo: pageHost.bottomAnchor),
            paperPreviewButton.topAnchor.constraint(equalTo: pageHost.topAnchor),
            paperPreviewButton.leadingAnchor.constraint(equalTo: pageHost.leadingAnchor),
            paperPreviewButton.trailingAnchor.constraint(equalTo: pageHost.trailingAnchor),
            paperPreviewButton.bottomAnchor.constraint(equalTo: pageHost.bottomAnchor),
        ])
        BearyShadow.applyL1(to: pageHost, cornerRadius: BearyBookPaperPreviewMetrics.leafCorner)
        previewCoverView.layer.cornerRadius = BearyCorners.single
        BearyShadow.applyL1(to: bookHost, cornerRadius: BearyCorners.single)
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
        stackView.addArrangedSubview(makePaperSection())
        stackView.setCustomSpacing(BearySpace.sm, after: photoHeading)
        stackView.setCustomSpacing(12, after: photoCardButton)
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

    private func updatePreviewGeometry(layOut: Bool) {
        guard !updatingCoverScroll, let height = previewHeightConstraint,
              let gap = previewGapConstraint, view.bounds.width > 0 else { return }
        let compact = (view.window?.bounds.height ?? view.bounds.height) <= 700
        let available = max(1,view.bounds.width-BearySpace.lg*2)
        let gapValue = max(14,min(21,view.bounds.width*0.046))
        let base = max(1,min((available-gapValue)/2,
            min(view.bounds.width*(compact ? 0.31 : 0.32),compact ? 110 : Self.previewWidth)))
        // A keyboard changes scroll insets, not the user's chosen shrink
        // progress. Still recompute geometric bounds on rotation/resize.
        if !nameField.isFirstResponder {
            let progress = min(1,max(0,(scrollView.contentOffset.y+scrollView.adjustedContentInset.top)/Self.previewTravel))
            previewScrollScale = 1-0.26*progress
        }
        let fullHeight = base*4/3
        let naturalSize = CGSize(width: base*2+gapValue, height: fullHeight)
        let nextHeight = fullHeight*previewScrollScale
        let reclaimed = fullHeight-nextHeight
        guard previewWrap.naturalSize != naturalSize || abs(height.constant-nextHeight)>0.25 ||
              abs(gap.constant-gapValue)>0.25 else { return }
        updatingCoverScroll = true
        height.constant = nextHeight
        gap.constant = gapValue
        previewWrap.setNaturalSize(naturalSize)
        // One scroll displacement: restore the height reclaimed by the pair to
        // the scroll content, instead of moving name/options twice.
        scrollCompensation?.constant = BearySpace.sm+reclaimed
        UIView.performWithoutAnimation {
            if layOut { view.layoutIfNeeded() }
            previewWrap.layoutIfNeeded()
        }
        updatingCoverScroll = false
    }

    private func makePaperSection() -> UIView {
        let section = UIStackView()
        section.axis = .vertical
        section.spacing = BearyBookPaperPreviewMetrics.gridGap
        let title = optionLabel(NSLocalizedString("books.paper.title",comment:""),
                                font: BearyDynamicType.secondaryFont())
        let header = UIStackView(arrangedSubviews:[title,paperThemeButton])
        header.axis = .horizontal
        header.alignment = .center
        title.setContentHuggingPriority(.defaultLow,for:.horizontal)
        paperThemeButton.widthAnchor.constraint(equalToConstant:44).isActive = true
        paperThemeButton.heightAnchor.constraint(equalToConstant:44).isActive = true
        paperThemeButton.tintColor = BearyColors.gray
        paperThemeButton.accessibilityLabel = NSLocalizedString("books.paper.preview.theme",comment:"")
        paperThemeButton.addTarget(self,action:#selector(didTapPaperTheme),for:.touchUpInside)
        paperThemeButton.bearyAddPressFeedback()
        section.addArrangedSubview(header)
        section.setCustomSpacing(BearyBookPaperPreviewMetrics.captionGap,after:header)
        let compact = (view.window?.bounds.height ?? view.bounds.height) <= 700 && view.bounds.height>0
        for start in stride(from:0,to:8,by:4) {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.spacing = BearyBookPaperPreviewMetrics.gridGap
            for raw in start..<(start+4) {
                guard let style = BearyBookPaperStyle(rawValue:raw) else { continue }
                let choice = BearyBookPaperChoiceButton(style:style,height:compact ? 44 : 52)
                choice.tag = raw
                choice.addTarget(self,action:#selector(didTapPaperChoice(_:)),for:.touchUpInside)
                row.addArrangedSubview(choice)
                paperChoices.append(choice)
            }
            section.addArrangedSubview(row)
        }
        refreshPaperSelection(pulse:false)
        return section
    }

    private func refreshPaperThemeIcon() {
        let dark = view.traitCollection.userInterfaceStyle == .dark
        let name = dark ? "icon_sun" : "icon_moon"
        paperThemeButton.setImage((BearyIconImages.image(named:name,pointSize:18) ?? UIImage(systemName:dark ? "sun.max" : "moon"))?.withRenderingMode(.alwaysTemplate),
                                  for:.normal)
        paperThemeButton.accessibilityValue = NSLocalizedString(dark ? "books.paper.preview.dark" : "books.paper.preview.light",comment:"")
    }
    @objc private func didTapPaperTheme() {
        // This is only the draft preview, never a global appearance setting.
        view.overrideUserInterfaceStyle = view.traitCollection.userInterfaceStyle == .dark ? .light : .dark
        refreshPaperThemeIcon()
        paperSample.setNeedsLayout()
        paperChoices.forEach { $0.setNeedsLayout() }
    }
    private func refreshPaperSelection(pulse: Bool) {
        paperSample.set(style:selectedPaperStyle)
        for choice in paperChoices { choice.applySelection(choice.tag == selectedPaperStyle.rawValue) }
        if pulse && BearyMotion.animated(true) && !UIAccessibility.isReduceMotionEnabled {
            paperSample.layer.removeAnimation(forKey:"paperPrintIn")
            let animation = CABasicAnimation(keyPath:"opacity")
            animation.fromValue = 0.52; animation.toValue = 1
            animation.duration = 0.19
            animation.timingFunction = CAMediaTimingFunction(name:.easeOut)
            paperSample.layer.add(animation,forKey:"paperPrintIn")
        }
    }
    @objc private func didTapPaperChoice(_ sender: UIButton) {
        guard editorOwnerIsCurrent, !didCommitSave,
              let next = BearyBookPaperStyle(rawValue:sender.tag), next != selectedPaperStyle else { return }
        selectedPaperStyle = next
        refreshPaperSelection(pulse:true)
    }
    @objc private func didTapPaperPreview() {
        guard editorOwnerIsCurrent, !didCommitSave, presentedViewController == nil,
              let window = paperPreviewButton.window else { return }
        nameField.resignFirstResponder()
        let origin = { [weak self,weak window] () -> CGRect? in
            guard let self, let window, self.paperSample.window === window else { return nil }
            return self.paperSample.convert(self.paperSample.bounds,to:window)
        }
        guard let initial = origin() else { return }
        let title = (nameField.text ?? "").trimmed
        let reader = BearyBookPaperReaderViewController(
            style:selectedPaperStyle,
            title:title.isEmpty ? NSLocalizedString("books.name_placeholder",comment:"") : title,
            appearance:view.traitCollection.userInterfaceStyle,
            sourceFrame:initial,returnFrame:origin,
            onClosed:{ [weak self] in
                guard let self, self.editorOwnerIsCurrent else { return }
                UIAccessibility.post(notification:.screenChanged,argument:self.paperPreviewButton)
            })
        reader.modalPresentationStyle = .overFullScreen
        present(reader,animated:false)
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
        if photoRequest != nil {
            saveButton.accessibilityHint = NSLocalizedString("books.cover_loading", comment: "")
        } else {
            saveButton.accessibilityHint = (nameField.text ?? "").trimmed.isEmpty
                ? NSLocalizedString("books.name_placeholder", comment: "") : nil
        }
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
            } else if coverIntent == .original, editingBook != nil {
                // Merely previewing a projected legacy colour, renaming or
                // changing paper style must not rewrite the original cover.
                cover = .preserve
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
            font: selectedCoverFont, cover: cover, paperStyle: selectedPaperStyle, ownerIsCurrent: {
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
        // Budget the full cover and paper pair once. Shrinking it during scroll changes
        // only the local header layout, never the whole sheet's detent.
        let size = BearySystemSheet.composedContentSize(
            for: self,
            fittingHeights: BearySystemSheet.fittingHeights(
                for: [BearySystemSheet.FittingSegment(stackView, widthInset: BearySpace.lg * 2, maxWidth: 432)],
                sheetWidth: BearySystemSheet.sheetWidth(for: self)
            ),
            bottomPadding: BearySpace.lg + BearySpace.sm * 3 + BearySheetChrome.listRowMinHeight + Self.previewWidth*4/3,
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
        } else if coverIntent == .original, let hex = editingBook?.bearyDisplaySolidHex,
                  let color = BearyDiaryBookCoverView.color(fromHex:hex) {
            // The missing-photo placeholder uses the same colour projection as
            // the actual book view; its original photo pointer remains intact.
            previewCoverView.configure(color:color)
            previewStyle = .onSolid(color)
        } else {
            // Non-depth wallpaper and default themes keep their established
            // preview. No remote read or data mutation is introduced.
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
        refreshPaperSelection(pulse: false)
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

// MARK: - Approved Beary-Book-Paper sample; entirely synthetic content.
private final class BearyBookPaperChoiceButton: UIButton {
    private let paper = BearyBookPaperView(frame:.zero)
    private let outline = UIView()
    private let check = UIImageView(image:BearyIconImages.image(named:"icon_check",pointSize:12))
    private let card = UIView()
    private var lastShadowSize = CGSize.zero
    override func layoutSubviews() {
        super.layoutSubviews()
        if lastShadowSize != card.bounds.size {
            lastShadowSize = card.bounds.size
            BearyShadow.updateLayeredShadow(on:card)
        }
    }
    private let style: BearyBookPaperStyle
    private var cardHeight: NSLayoutConstraint?

    init(style: BearyBookPaperStyle, height: CGFloat) {
        self.style = style
        super.init(frame:.zero)
        translatesAutoresizingMaskIntoConstraints = false
        let keys = ["none","dots","lines","grid","letter","cross","cotton","ripple"]
        let name = NSLocalizedString("books.paper."+keys[style.rawValue],comment:"")
        accessibilityLabel = name
        let caption = UILabel()
        caption.text = name
        caption.font = BearyDynamicType.captionFont()
        caption.adjustsFontForContentSizeCategory = true
        caption.textColor = BearyColors.gray
        caption.textAlignment = .center
        caption.numberOfLines = 2
        card.backgroundColor = BearyBookPaperPreviewMetrics.paperColor
        card.layer.cornerRadius = BearyBookPaperPreviewMetrics.swatchCorner
        card.layer.borderWidth = 0.5
        card.layer.bearyDynamicBorderColor = BearyColors.alpha(BearyColors.ink,0.12)
        card.clipsToBounds = false
        BearyShadow.applyL1(to:card,cornerRadius:BearyBookPaperPreviewMetrics.swatchCorner)
        paper.translatesAutoresizingMaskIntoConstraints = false
        paper.layer.cornerRadius = BearyBookPaperPreviewMetrics.swatchCorner
        paper.clipsToBounds = true
        card.addSubview(paper)
        let stack = UIStackView(arrangedSubviews:[card,caption])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearyBookPaperPreviewMetrics.captionGap
        stack.isUserInteractionEnabled = false
        addSubview(stack)
        outline.translatesAutoresizingMaskIntoConstraints = false
        outline.layer.cornerRadius = BearyBookPaperPreviewMetrics.selectionCorner
        outline.layer.borderWidth = 2
        outline.layer.bearyDynamicBorderColor = BearyColors.orange
        outline.isUserInteractionEnabled = false
        card.addSubview(outline)
        let circle = UIView()
        circle.translatesAutoresizingMaskIntoConstraints = false
        circle.backgroundColor = BearyColors.orange
        circle.layer.cornerRadius = BearyBookPaperPreviewMetrics.badgeRadius
        circle.isUserInteractionEnabled = false
        circle.addSubview(check)
        check.translatesAutoresizingMaskIntoConstraints = false
        check.tintColor = .white
        check.contentMode = .scaleAspectFit
        check.isUserInteractionEnabled = false
        card.addSubview(circle)
        circle.tag = 9001
        let paperHeight = card.heightAnchor.constraint(equalToConstant:height)
        cardHeight = paperHeight
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo:topAnchor),
            stack.leadingAnchor.constraint(equalTo:leadingAnchor),
            stack.trailingAnchor.constraint(equalTo:trailingAnchor),
            stack.bottomAnchor.constraint(equalTo:bottomAnchor),
            paperHeight,
            paper.topAnchor.constraint(equalTo:card.topAnchor),
            paper.leadingAnchor.constraint(equalTo:card.leadingAnchor),
            paper.trailingAnchor.constraint(equalTo:card.trailingAnchor),
            paper.bottomAnchor.constraint(equalTo:card.bottomAnchor),
            outline.topAnchor.constraint(equalTo:card.topAnchor,constant:-2),
            outline.leadingAnchor.constraint(equalTo:card.leadingAnchor,constant:-2),
            outline.trailingAnchor.constraint(equalTo:card.trailingAnchor,constant:2),
            outline.bottomAnchor.constraint(equalTo:card.bottomAnchor,constant:2),
            circle.bottomAnchor.constraint(equalTo:card.bottomAnchor,constant:-4),
            circle.trailingAnchor.constraint(equalTo:card.trailingAnchor,constant:-4),
            circle.widthAnchor.constraint(equalToConstant:BearyBookPaperPreviewMetrics.badgeDiameter),
            circle.heightAnchor.constraint(equalToConstant:BearyBookPaperPreviewMetrics.badgeDiameter),
            check.centerXAnchor.constraint(equalTo:circle.centerXAnchor),
            check.centerYAnchor.constraint(equalTo:circle.centerYAnchor),
            check.widthAnchor.constraint(equalToConstant:12),
            check.heightAnchor.constraint(equalToConstant:12),
        ])
        stack.accessibilityElementsHidden = true
        heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        paper.apply(style:style,lineHeight:15,firstBaseline:8,miniature:true)
        bearyAddPressFeedback()
        applySelection(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func updateCompact(_ compact: Bool) {
        let next: CGFloat = compact ? 44 : 52
        if cardHeight?.constant != next { cardHeight?.constant = next }
    }
    func applySelection(_ selected: Bool) {
        outline.isHidden = !selected
        viewWithTag(9001)?.isHidden = !selected
        if selected { accessibilityTraits.insert(.selected) }
        else { accessibilityTraits.remove(.selected) }
    }
}

private final class BearyBookPaperSampleView: UIView, UITextViewDelegate {
    // These two rasters are converted from the exact synthetic SVGs in the
    // approved Book-Paper HTML. They are not a user's photos or diary content.
    private static let orangeAsset = Data(base64Encoded:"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").flatMap { UIImage(data:$0,scale:3) }
    private static let sunAsset = Data(base64Encoded:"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").flatMap { UIImage(data:$0,scale:3) }
    private static let paperColor = BearyBookPaperPreviewMetrics.paperColor
    private let miniature: Bool
    private let paper = BearyBookPaperView(frame:.zero)
    private let date = UILabel()
    private let sun = UIImageView(image:BearyBookPaperSampleView.sunAsset)
    private let title = UILabel()
    private let writing = UITextView()
    private let orange = UIImageView(image:BearyBookPaperSampleView.orangeAsset)
    private var style: BearyBookPaperStyle = .none
    private var lastFontSize: CGFloat = 0
    private var lastLineHeight: CGFloat = 0
    var onTextChanged: (() -> Void)?

    init(miniature: Bool) {
        self.miniature = miniature
        super.init(frame:.zero)
        backgroundColor = Self.paperColor
        layer.cornerRadius = miniature ? BearyBookPaperPreviewMetrics.leafCorner : 0
        clipsToBounds = true
        paper.isUserInteractionEnabled = false
        date.text = NSLocalizedString("books.paper.preview.date",comment:"")
        date.textColor = BearyColors.gray
        date.font = .systemFont(ofSize:BearyBookPaperPreviewMetrics.fullDateSize,weight:.medium)
        date.backgroundColor = miniature ? .clear : Self.paperColor
        date.isUserInteractionEnabled = false
        title.text = NSLocalizedString("books.paper.preview.title",comment:"")
        title.textColor = BearyColors.ink
        let bold = UIFont.systemFont(ofSize:BearyBookPaperPreviewMetrics.fullTitleSize,weight:.bold)
        title.font = UIFont(descriptor:bold.fontDescriptor.withDesign(.serif) ?? bold.fontDescriptor,size:BearyBookPaperPreviewMetrics.fullTitleSize)
        title.numberOfLines = 0
        title.isHidden = miniature
        sun.contentMode = .scaleAspectFit
        orange.contentMode = .scaleAspectFit
        writing.backgroundColor = .clear
        writing.textColor = BearyColors.ink
        writing.textContainerInset = .zero
        writing.textContainer.lineFragmentPadding = 0
        writing.textContainer.lineBreakMode = miniature ? .byClipping : .byWordWrapping
        writing.isScrollEnabled = false
        writing.isEditable = false
        writing.isSelectable = false
        writing.isUserInteractionEnabled = !miniature
        writing.delegate = self
        writing.text = NSLocalizedString(miniature ? "books.paper.preview.short" : "books.paper.preview.full",comment:"")
        for subview in [paper,date,sun,title,writing,orange] { addSubview(subview) }
        orange.isUserInteractionEnabled = false
        sun.isUserInteractionEnabled = false
        if miniature { accessibilityElementsHidden = true }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(style: BearyBookPaperStyle) {
        self.style = style
        setNeedsLayout()
        if bounds.width>0 { layoutIfNeeded() }
    }
    func setEditing(_ active: Bool) {
        guard !miniature else { return }
        writing.isEditable = active
        writing.isSelectable = active
        if active { writing.becomeFirstResponder() }
        else { writing.resignFirstResponder() }
    }
    func textViewDidChange(_ textView: UITextView) {
        onTextChanged?()
    }

    private func updateTypography(fontSize: CGFloat,lineHeight: CGFloat) {
        guard lastFontSize != fontSize || lastLineHeight != lineHeight else { return }
        lastFontSize = fontSize; lastLineHeight = lineHeight
        let font = UIFont.systemFont(ofSize:fontSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = miniature ? .byClipping : .byWordWrapping
        let attributes: [NSAttributedString.Key:Any] = [.font:font,.foregroundColor:BearyColors.ink,.paragraphStyle:paragraph]
        writing.attributedText = NSAttributedString(string:writing.text ?? "",attributes:attributes)
        writing.typingAttributes = attributes
    }

    func requiredHeight(width: CGFloat) -> CGFloat {
        guard !miniature else { return width*4/3 }
        updateTypography(fontSize:15,lineHeight:30)
        let inner = max(1,width-50)
        let titleHeight = max(30,title.sizeThatFits(CGSize(width:inner,height:100)).height)
        let bodyHeight = max(105,writing.sizeThatFits(CGSize(width:inner,height:CGFloat.greatestFiniteMagnitude)).height)
        return 23+21+14+titleHeight+9+bodyHeight+4+58+24
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        guard w>0,h>0 else { return }
        paper.frame = bounds
        let left: CGFloat = miniature ? w*0.13 : 26
        let right: CGFloat = miniature ? w*0.07 : 24
        let top: CGFloat = miniature ? h*0.13 : 23
        let lineHeight: CGFloat = miniature ? (w<=110 ? 17 : 19) : 30
        let bodySize: CGFloat = miniature ? (w<=110 ? 10 : 11.0) : 15
        updateTypography(fontSize:bodySize,lineHeight:lineHeight)
        date.font = UIFont.systemFont(ofSize:miniature ? (w<=110 ? 8 : 9) : BearyBookPaperPreviewMetrics.fullDateSize,weight:.medium)
        let dateHeight: CGFloat = miniature ? 14 : 21
        let stampWidth = min(w-left-right-(miniature ? 18 : 30),date.sizeThatFits(CGSize(width:w,height:dateHeight)).width)
        date.frame = CGRect(x:left,y:top,width:max(0,stampWidth),height:dateHeight)
        let sunSize: CGFloat = miniature ? 13 : 21
        sun.frame = CGRect(x:date.frame.maxX+(miniature ? 5 : 8),y:top+(dateHeight-sunSize)/2,width:sunSize,height:sunSize)
        var bodyTop = date.frame.maxY+10
        let inner = max(1,w-left-right)
        if !miniature {
            let titleHeight = max(30,title.sizeThatFits(CGSize(width:inner,height:100)).height)
            title.frame = CGRect(x:left,y:date.frame.maxY+14,width:inner,height:titleHeight)
            bodyTop = title.frame.maxY+9
        }
        let bodyHeight = miniature ? lineHeight*3+1 : max(105,writing.sizeThatFits(CGSize(width:inner,height:CGFloat.greatestFiniteMagnitude)).height)
        writing.frame = CGRect(x:left,y:bodyTop,width:inner,height:bodyHeight)
        let font = UIFont.systemFont(ofSize:bodySize)
        let baseline = bodyTop+(lineHeight-font.lineHeight)/2+font.ascender
        paper.apply(style:style,lineHeight:lineHeight,firstBaseline:baseline,miniature:false)
        let orangeW = miniature ? w*(w<=110 ? 0.27 : 0.32) : 63
        let orangeH = orangeW*87/96
        orange.transform = .identity
        orange.frame = CGRect(x:w-orangeW-(miniature ? w*0.09 : 27),
                              y:miniature ? h-orangeH-h*0.07 : writing.frame.maxY+4,
                              width:orangeW,height:orangeH)
        orange.transform = CGAffineTransform(rotationAngle:miniature ? 4 * .pi/180 : 10 * .pi/180)
    }
}

private final class BearyBookPaperReaderViewController: UIViewController {
    private let sample = BearyBookPaperSampleView(miniature:false)
    private let scroll = UIScrollView()
    private let nav = UIView()
    private let back = UIButton(type:.system)
    private let more = UIButton(type:.system)
    private let name = UILabel()
    private let sourceFrame: CGRect
    private let returnFrame: () -> CGRect?
    private let onClosed: () -> Void
    private var entered = false
    private var transitioningPaper = false
    private var editingSample = false

    init(style: BearyBookPaperStyle,title: String,appearance: UIUserInterfaceStyle,
         sourceFrame: CGRect,returnFrame: @escaping () -> CGRect?,onClosed: @escaping () -> Void) {
        self.sourceFrame = sourceFrame; self.returnFrame = returnFrame; self.onClosed = onClosed
        super.init(nibName:nil,bundle:nil)
        overrideUserInterfaceStyle = appearance
        sample.set(style:style)
        name.text = title
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        nav.alpha = 0; scroll.alpha = 0
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        scroll.addSubview(sample)
        view.addSubview(nav)
        back.setImage(UIImage(systemName:"chevron.left"),for:.normal)
        back.tintColor = BearyColors.ink
        back.accessibilityLabel = NSLocalizedString("books.paper.preview.back",comment:"")
        back.addTarget(self,action:#selector(close),for:.touchUpInside)
        more.tintColor = BearyColors.ink
        more.addTarget(self,action:#selector(finishEditingSample),for:.touchUpInside)
        name.textAlignment = .center
        name.font = BearyDynamicType.secondaryFont()
        name.adjustsFontForContentSizeCategory = true
        name.textColor = BearyColors.gray
        name.lineBreakMode = .byTruncatingTail
        nav.addSubview(back);nav.addSubview(name);nav.addSubview(more)
        configureMore()
        sample.onTextChanged = { [weak self] in self?.view.setNeedsLayout() }
    }
    private func configureMore() {
        if editingSample {
            more.menu = nil
            more.showsMenuAsPrimaryAction = false
            more.setImage(nil,for:.normal)
            more.setTitle(NSLocalizedString("common.done",comment:""),for:.normal)
            more.accessibilityLabel = NSLocalizedString("common.done",comment:"")
        } else {
            more.setTitle(nil,for:.normal)
            more.setImage(UIImage(systemName:"ellipsis"),for:.normal)
            more.accessibilityLabel = NSLocalizedString("books.paper.preview.more",comment:"")
            more.menu = UIMenu(children:[UIAction(title:NSLocalizedString("books.paper.preview.edit",comment:"")) {
                [weak self] _ in
                guard let self, !self.transitioningPaper else { return }
                self.editingSample = true
                self.sample.setEditing(true)
                self.configureMore()
            }])
            more.showsMenuAsPrimaryAction = true
        }
    }
    @objc private func finishEditingSample() {
        guard editingSample else { return }
        editingSample = false
        sample.setEditing(false)
        configureMore()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, h = view.bounds.height, safe = view.safeAreaInsets
        let top = safe.top, navH:CGFloat = 56
        nav.frame = CGRect(x:0,y:top,width:w,height:navH)
        back.frame = CGRect(x:12,y:6,width:44,height:44)
        more.frame = CGRect(x:w-72,y:6,width:60,height:44)
        name.frame = CGRect(x:76,y:0,width:max(0,w-152),height:56)
        scroll.frame = CGRect(x:0,y:top+navH,width:w,height:max(0,h-top-navH))
        let height = max(scroll.bounds.height,sample.requiredHeight(width:w))
        sample.frame = CGRect(x:0,y:0,width:w,height:height)
        scroll.contentSize = sample.bounds.size
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !entered else { return }
        entered = true
        travel(opening:true)
    }
    override func accessibilityPerformEscape() -> Bool { close(); return true }
    @objc private func close() {
        guard !transitioningPaper else { return }
        sample.setEditing(false)
        scroll.setContentOffset(.zero,animated:false)
        view.layoutIfNeeded()
        travel(opening:false)
    }
    private func travel(opening: Bool) {
        guard !transitioningPaper else { return }
        let paperColor = sample.backgroundColor
        let external = opening ? sourceFrame : returnFrame()
        func finish() {
            if opening {
                self.view.backgroundColor = paperColor
                self.nav.alpha = 1; self.scroll.alpha = 1
                UIAccessibility.post(notification:.screenChanged,argument:self.back)
            } else {
                self.dismiss(animated:false,completion:self.onClosed)
            }
            self.transitioningPaper = false
        }
        guard BearyMotion.animated(true), !UIAccessibility.isReduceMotionEnabled,
              let external, let window = view.window else { finish(); return }
        let origin = view.convert(external,from:window)
        let target = view.bounds
        guard origin.width>0,origin.height>0,target.width>0,target.height>0 else { finish(); return }
        transitioningPaper = true
        // Render only the synthetic expanded sample and its header at full
        // size. No view is shown at full size before the clip is installed.
        // The captured content never scales: the HTML reveals it by moving
        // the clipping frame and translating past the header's paper inset.
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        format.opaque = false
        nav.alpha = 1; scroll.alpha = 1
        let image = UIGraphicsImageRenderer(size:target.size,format:format).image { output in
            let context = output.cgContext
            (paperColor ?? BearyBookPaperPreviewMetrics.paperColor).setFill()
            context.fill(target)
            context.saveGState()
            context.translateBy(x:nav.frame.minX,y:nav.frame.minY)
            nav.layer.render(in:context)
            context.restoreGState()
            context.saveGState()
            context.clip(to:scroll.frame)
            context.translateBy(x:scroll.frame.minX,y:scroll.frame.minY)
            sample.layer.render(in:context)
            context.restoreGState()
        }
        nav.alpha = 0; scroll.alpha = 0; view.backgroundColor = .clear
        let clip = UIView(frame:opening ? origin : target)
        clip.clipsToBounds = true
        clip.layer.cornerRadius = opening ? BearyBookPaperPreviewMetrics.leafCorner : 0
        let snapshot = UIImageView(image:image)
        snapshot.contentMode = .topLeft
        snapshot.frame = CGRect(x:0,y:opening ? -scroll.frame.minY : 0,width:target.width,height:target.height)
        clip.addSubview(snapshot)
        view.addSubview(clip)
        let motion = UIViewPropertyAnimator(duration:BearyBookPaperPreviewMetrics.readerDuration,
                                            controlPoint1:CGPoint(x:0.2,y:0.72),controlPoint2:CGPoint(x:0.2,y:1)) {
            clip.frame = opening ? target : origin
            snapshot.frame.origin.y = opening ? 0 : -self.scroll.frame.minY
            clip.layer.cornerRadius = opening ? 0 : BearyBookPaperPreviewMetrics.leafCorner
        }
        motion.addCompletion { _ in clip.removeFromSuperview(); finish() }
        motion.startAnimation()
    }
}

extension BearyDiaryBookEditViewController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView, !updatingCoverScroll,
              !nameField.isFirstResponder else { return }
        updatePreviewGeometry(layOut: true)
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
            BearyToast.show(in: view, message: NSLocalizedString("books.cover_unsupported", comment: ""))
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
