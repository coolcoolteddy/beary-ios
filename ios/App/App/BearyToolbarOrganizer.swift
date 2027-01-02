import UIKit

// In Settings the grip responds to drags, keyboard and AX activation only.
// A tap that never turns into a drag must not change the user's selection.
@MainActor
private final class BearyToolbarDragGrip: UIButton {
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool { false }
}

// The approved R2 sticker silhouette is the original folded-corner smile,
// not the generic system face. Both toolbar and organizer use this vector.
@MainActor
enum BearyToolbarArtwork {
    static let sticker: UIImage = {
        UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { _ in
            UIColor.black.setStroke()
            let path = UIBezierPath()
            path.lineWidth = 1.9
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            // SVG M20.8 13.7 A9 9 0 1 0 13.7 21 L21 14 H17 Q14 14 14 17 V21
            let first = CGPoint(x: 20.8, y: 13.7)
            let last = CGPoint(x: 13.7, y: 21)
            let dx = last.x - first.x, dy = last.y - first.y
            let distance = hypot(dx, dy)
            let h = sqrt(81 - distance * distance / 4)
            let center = CGPoint(x: (first.x + last.x) / 2 - dy * h / distance,
                                 y: (first.y + last.y) / 2 + dx * h / distance)
            path.move(to: first)
            path.addArc(withCenter: center, radius: 9,
                        startAngle: atan2(first.y - center.y, first.x - center.x),
                        endAngle: atan2(last.y - center.y, last.x - center.x), clockwise: false)
            path.addLine(to: CGPoint(x: 21, y: 14))
            path.addLine(to: CGPoint(x: 17, y: 14))
            path.addQuadCurve(to: CGPoint(x: 14, y: 17), controlPoint: CGPoint(x: 14, y: 14))
            path.addLine(to: CGPoint(x: 14, y: 21))
            path.move(to: CGPoint(x: 8, y: 9))
            path.addLine(to: CGPoint(x: 8.2, y: 9))
            path.move(to: CGPoint(x: 15, y: 9))
            path.addLine(to: CGPoint(x: 15.2, y: 9))
            path.move(to: CGPoint(x: 8, y: 13))
            path.addQuadCurve(to: CGPoint(x: 12, y: 14), controlPoint: CGPoint(x: 10, y: 15))
            path.stroke()
        }.withRenderingMode(.alwaysTemplate)
    }()

    // Original R2 right-side grip: three 19×2 bars, 5 pt between centers.
    static let grip: UIImage = {
        UIGraphicsImageRenderer(size: CGSize(width: 19, height: 12)).image { _ in
            UIColor.black.setFill()
            for y in [CGFloat(0), 5, 10] {
                UIBezierPath(roundedRect: CGRect(x: 0, y: y, width: 19, height: 2),
                             cornerRadius: 1).fill()
            }
        }.withRenderingMode(.alwaysTemplate)
    }()
}

@MainActor
private extension ToolbarSession {
    static let changed = Notification.Name("beary.toolbar.order.changed")

    init?() {
        let session = SessionManager.shared
        guard let id = session.handoffLocalOwner() else { return nil }
        let epoch = BearyAPI.shared.authEpoch // local-first: allow Read local epoch only to reject stale preference writes.
        self.init(key: ["beary", "toolbar", "v1", String(id)].joined(separator: "."),
                  generation: session.currentSessionGeneration, epoch: epoch)
    }

    func read() -> BearyToolbarOrder {
        var value = UserDefaults.standard.data(forKey: key).flatMap {
            try? JSONDecoder().decode(BearyToolbarOrder.self, from: $0)
        } ?? BearyToolbarOrder()
        value.normalize()
        return value
    }

    func save(_ value: BearyToolbarOrder, replacing initial: BearyToolbarOrder) {
        guard value != initial, accepts(ToolbarSession(), initial: initial, stored: read()),
              let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
        BearyBroadcast.post(name: Self.changed)
    }
}

extension BearyComposerViewController {
    var toolbarButtons: [String: UIButton] {
        ["template": templateToolButton,
         "image": imageToolButton,
         "camera": cameraToolButton,
         "sticker": stickerToolButton,
         "voice": voiceToolButton,
         "file": fileToolButton,
         "song": songToolButton,
         "quote": quoteToolButton,
         "mention": mentionToolButton]
    }

    func installOrganizer() {
        toolbarHold.minimumPressDuration = 0.44
        toolbarHold.allowableMovement = 7
        toolbarHold.cancelsTouchesInView = true
        toolbarHold.delaysTouchesEnded = true
        toolbarHold.addTarget(self, action: #selector(holdToolbar(_:)))
        toolbarTools.addGestureRecognizer(toolbarHold)
        for button in toolbarButtons.values {
            button.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: NSLocalizedString("toolbar.customize", comment: "")) { [weak self, weak button] _ in
                    self?.beginOrganizing(from: button) != nil
                }
            ]
        }
        if DiaryStamp.enabled {
            for id in ["image","camera","file"] {
                guard let button = toolbarButtons[id] else { continue }
                let label = NSLocalizedString(id == "file" ? "stamp.library" : "stamp.add", comment: "")
                let add = UIAccessibilityCustomAction(name: label) { [weak self] _ in
                    guard let self else { return false }
                    self.stampBoard.refresh(self)
                    self.stampBoard.open(id)
                    return true
                }
                button.accessibilityCustomActions = (button.accessibilityCustomActions ?? []) + [add]
            }
        }
        for name in [ToolbarSession.changed, .bearyUserDidChange, BearyAPI.authEpochDidChange] { // local-first: allow Observe local session invalidation only.
            NotificationCenter.default.addObserver(self, selector: #selector(refreshToolbarOrder), name: name, object: nil)
        }
        refreshToolbarOrder()
    }

    @objc func refreshToolbarOrder() {
        let value = ToolbarSession()?.read() ?? BearyToolbarOrder()
        cameraToolButton.isHidden = !UIImagePickerController.isSourceTypeAvailable(.camera)
        let order = value.list(false, !cameraToolButton.isHidden)
        guard order != toolbarOrder else { return }
        toolbarOrder = order
        lastToolLayoutWidth = nil
        updateToolbarRows(width: toolbarContainer.bounds.width > 0 ? toolbarContainer.bounds.width : view.safeAreaLayoutGuide.layoutFrame.width)
    }

    @objc private func holdToolbar(_ sender: UILongPressGestureRecognizer) {
        if sender.state == .began {
            let id = toolbarButtons.first { _, button in
                button.isEnabled && !button.isHidden && button.isDescendant(of: toolbarTools) && button.bounds.contains(sender.location(in: button))
            }?.key
            // Every toolbar icon shares the same long-press organizer.
            // Sticker creation is now reachable from its own library tool.
            guard let id, let editor = beginOrganizing(from: toolbarButtons[id]) else { return }
            editor.drag(sender, id: id)
        } else {
            toolbarEditor?.drag(sender, id: nil)
        }
    }

    private func beginOrganizing(from button: UIButton?) -> BearyToolbarOrganizer? {
        guard let button, button.isEnabled, !button.isHidden, button.isDescendant(of: toolbarTools),
              !toolbarContainer.isHidden, toolbarContainer.bounds.width > 0,
              canBeginEdgeCancel(), !stampBoard.isDraggingStamp,
              !editOriginFrozen, !editDocumentRetiredByClear, editDocumentClearIsCurrent,
              !isPublishOriginMismatch(), !isBeingDismissed, !isMovingFromParent, view.window != nil,
              let editor = BearyToolbarOrganizer(inline: true) else { return nil }
        if DiaryStamp.enabled { stampBoard.closeToolbarDock() }
        editor.returnFocus = button
        toolbarEditor = editor
        addChild(editor)
        let height = editor.prepareInline(width: toolbarContainer.bounds.width)
        guard mountToolbarOrganizer(editor.view, height: height) else {
            editor.willMove(toParent: nil)
            editor.removeFromParent()
            toolbarEditor = nil
            return nil
        }
        editor.installInlineShield(in: self)
        editor.didMove(toParent: self)
        // A dock normally stays above the keyboard. Only give up a keyboard
        // that leaves no room for its header plus one tool row.
        if toolbarDockMaximumHeight(replacingTools: true) < min(height, 2 * BearyHit44.minSize),
           currentKeyboardHeight > 0 {
            editor.suspendInput(in: self)
        }
        view.layoutIfNeeded()
        BearyHaptics.selection()
        editor.focusDone()
        return editor
    }
}

final class BearyToolbarOrganizer: UIViewController, UIAdaptivePresentationControllerDelegate {
    private let session: ToolbarSession
    private let initial: BearyToolbarOrder
    private var draft: BearyToolbarOrder
    private var undo: BearyToolbarOrder?
    private let inline: Bool
    private let camera = UIImagePickerController.isSourceTypeAvailable(.camera)
    fileprivate let panel = UIStackView()
    private let scroll = UIScrollView()
    private let content = UIStackView()
    private let shown = UIStackView()
    private let hiddenGroup = UIStackView()
    private var cells = [String: UIView]()
    weak var returnFocus: UIButton?
    private var gridWidth: CGFloat = -1
    private weak var activeGesture: UIGestureRecognizer?
    private var timer: Timer?
    private var pointer = CGPoint.zero
    private let marker = UIView()
    private var closed = false
    private var lifted: String?
    private var start = CGPoint.zero
    private var dragMoved = false
    private let ghost = UIImageView()
    private let reset = UIButton(type: .system)
    private let done = UIButton(type: .system)
    private let header = UIStackView()
    private let organizerTitle = UILabel()
    private weak var inlineShield: UIView?
    private weak var suspendedInput: UIView?
    private var previewSpaces: [ObjectIdentifier: UIView] = [:]
    private var previewHeights: [ObjectIdentifier: NSLayoutConstraint] = [:]
    private var previewKey: String?
    private var previewDestination: CGRect?

    init?(inline: Bool) {
        guard let owner = ToolbarSession() else { return nil }
        session = owner
        self.inline = inline
        let value = owner.read()
        initial = value
        draft = value
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityViewIsModal = true
        view.backgroundColor = BearyColors.sheetBackground
        panel.backgroundColor = BearyColors.sheetBackground
        panel.layer.cornerRadius = inline ? 0 : 18 // beary-lint: allow Approved settings organizer radius (18 pt).
        panel.clipsToBounds = true
        panel.axis = .vertical
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        let safe = view.safeAreaLayoutGuide
        if inline {
            NSLayoutConstraint.activate([
                panel.topAnchor.constraint(equalTo: view.topAnchor),
                panel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                panel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                panel.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
        } else {
            NSLayoutConstraint.activate([
                panel.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
                panel.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
                panel.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
                panel.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
            ])
        }
        let cancel = UIButton(type: .system)
        configure(cancel, NSLocalizedString("common.cancel", comment: ""), #selector(cancelTapped))
        configure(done, NSLocalizedString("common.done", comment: ""), #selector(commit))
        if inline { cancel.setTitleColor(BearyColors.ink, for: .normal) }
        header.axis = .horizontal
        header.alignment = .center
        header.isLayoutMarginsRelativeArrangement = true
        header.layoutMargins = UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.lg)
        header.addArrangedSubview(cancel)
        organizerTitle.text = NSLocalizedString(inline ? "toolbar.organize_inline" : "toolbar.customize", comment: "")
        organizerTitle.font = .preferredFont(forTextStyle: .headline)
        organizerTitle.adjustsFontForContentSizeCategory = true
        organizerTitle.numberOfLines = 0
        organizerTitle.textAlignment = .center
        organizerTitle.accessibilityTraits = .header
        organizerTitle.setContentHuggingPriority(.defaultLow, for: .horizontal)
        header.addArrangedSubview(organizerTitle)
        header.addArrangedSubview(done)
        cancel.widthAnchor.constraint(equalTo: done.widthAnchor).isActive = true
        panel.addArrangedSubview(header)
        panel.addArrangedSubview(scroll)
        content.axis = .vertical
        content.spacing = BearySpace.sm
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        let guide = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: guide.topAnchor),
            content.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12),
            content.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        for group in [shown, hiddenGroup] {
            if !inline || group === hiddenGroup {
                let key = group === shown ? "toolbar.shown" : (inline ? "toolbar.hidden_inline" : "toolbar.hidden")
                let heading = label(NSLocalizedString(key, comment: ""), inline ? .footnote : .subheadline)
                heading.textColor = .secondaryLabel
                heading.accessibilityTraits = .header
                let caption = UIStackView(arrangedSubviews: [heading])
                caption.isLayoutMarginsRelativeArrangement = true
                caption.layoutMargins = UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.lg)
                content.addArrangedSubview(caption)
            }
            group.axis = .vertical
            group.backgroundColor = inline && group === shown ? .clear : BearyColors.sheetCard
            group.layer.cornerRadius = 14 // beary-lint: allow Approved R2 nested tool group radius (14 pt).
            let wrapper = UIStackView(arrangedSubviews: [group])
            wrapper.isLayoutMarginsRelativeArrangement = true
            wrapper.insetsLayoutMarginsFromSafeArea = false
            content.addArrangedSubview(wrapper)
        }
        if !inline {
            configure(reset, NSLocalizedString("toolbar.reset", comment: ""), #selector(restore))
            content.addArrangedSubview(reset)
        }
        ghost.backgroundColor = BearyColors.sheetBackground
        ghost.layer.cornerRadius = 14 // beary-lint: allow approved R2 floating tool radius
        ghost.layer.shadowColor = UIColor.black.cgColor
        ghost.layer.shadowOpacity = 0.2
        ghost.layer.shadowOffset = CGSize(width: 0, height: 5)
        ghost.layer.shadowRadius = 9
        ghost.tintColor = BearyColors.ink
        ghost.contentMode = .center
        ghost.isHidden = true
        ghost.isUserInteractionEnabled = false
        marker.backgroundColor = view.tintColor
        marker.isUserInteractionEnabled = false
        marker.isHidden = true
        scroll.addSubview(marker)
        view.addSubview(ghost)
        for name in [UIApplication.willResignActiveNotification, ToolbarSession.changed] {
            NotificationCenter.default.addObserver(self, selector: #selector(abort), name: name, object: nil)
        }
        for name in [Notification.Name.bearyUserDidChange, BearyAPI.authEpochDidChange] { // local-first: allow Observe local session invalidation only.
            NotificationCenter.default.addObserver(self, selector: #selector(checkOwner), name: name, object: nil)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = scroll.bounds.width
        if width > 0 && width != gridWidth {
            clearDrag()
            gridWidth = width
            render()
        }
        if inline { fitInlineHeight() }
    }

    // Render the true grid against the existing visible toolbar width before
    // exposing it. It must not depend on the child scroll view's first layout.
    fileprivate func prepareInline(width: CGFloat) -> CGFloat {
        loadViewIfNeeded()
        gridWidth = width
        render()
        view.frame.size = CGSize(width: width, height: max(view.bounds.height, BearyHit44.minSize))
        view.layoutIfNeeded()
        return fittedInlineHeight()
    }

    private func fittedInlineHeight() -> CGFloat {
        let size = CGSize(width: gridWidth, height: UIView.layoutFittingCompressedSize.height)
        let heading = header.systemLayoutSizeFitting(size, withHorizontalFittingPriority: .required,
                                                       verticalFittingPriority: .fittingSizeLevel).height
        let body = content.systemLayoutSizeFitting(size, withHorizontalFittingPriority: .required,
                                                      verticalFittingPriority: .fittingSizeLevel).height
        return ceil(heading + body + BearySpace.md)
    }

    private func fitInlineHeight() {
        guard let composer = parent as? BearyComposerViewController, gridWidth > 0 else { return }
        composer.setToolbarOrganizerDockHeight(fittedInlineHeight())
    }

    // Keep the old modal interaction boundary, without using it for panel
    // geometry. The document and metadata remain in their own real layout.
    fileprivate func installInlineShield(in composer: BearyComposerViewController) {
        let shield = UIView()
        shield.translatesAutoresizingMaskIntoConstraints = false
        composer.view.addSubview(shield)
        NSLayoutConstraint.activate([
            shield.topAnchor.constraint(equalTo: composer.view.topAnchor),
            shield.leadingAnchor.constraint(equalTo: composer.view.leadingAnchor),
            shield.trailingAnchor.constraint(equalTo: composer.view.trailingAnchor),
            shield.bottomAnchor.constraint(equalTo: composer.toolbarDockContainer.topAnchor)
        ])
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(abort))
            swipe.direction = direction
            shield.addGestureRecognizer(swipe)
        }
        inlineShield = shield
    }

    fileprivate func suspendInput(in composer: BearyComposerViewController) {
        if composer.textView.isFirstResponder { suspendedInput = composer.textView }
        else if composer.headlineField.isFirstResponder { suspendedInput = composer.headlineField }
        composer.view.endEditing(true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !inline { presentationController?.delegate = self }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !inline { focusDone() }
    }

    fileprivate func focusDone() {
        UIAccessibility.post(notification: .screenChanged, argument: done)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finish(false, dismissed: true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !inline && (isBeingDismissed || presentingViewController == nil) {
            finish(false, dismissed: true)
        }
    }

    private func label(_ text: String, _ style: UIFont.TextStyle) -> UILabel {
        let result = UILabel()
        result.font = .preferredFont(forTextStyle: style)
        result.adjustsFontForContentSizeCategory = true
        result.numberOfLines = 0
        result.text = text
        return result
    }

    private func configure(_ button: UIButton, _ title: String, _ selector: Selector) {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .preferredFont(forTextStyle: .body)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 0
        let minimumHeight = button.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize)
        if inline { minimumHeight.priority = UILayoutPriority(999) }
        minimumHeight.isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize).isActive = true
        button.addTarget(self, action: selector, for: .touchUpInside)
    }

    private func tool(_ id: String) -> (UIImage?, String) {
        switch id {
        case "template": return (BearyIconImages.image(named: "icon_file_text", pointSize: 24), NSLocalizedString("template.composer.tool_label", comment: ""))
        case "image": return (BearyIconImages.image(named: "ink_form_composer_add_image", pointSize: 24), NSLocalizedString("timeline.composer.add_image", comment: ""))
        case "camera": return (BearyIconImages.image(named: "ink_form_composer_camera", pointSize: 24), NSLocalizedString("composer.camera.take_photo", comment: ""))
        case "sticker": return (BearyToolbarArtwork.sticker, NSLocalizedString("stamp.library", comment: ""))
        case "voice": return (BearyIconImages.image(named: "icon_mic", pointSize: 24), NSLocalizedString("composer.voice.add", comment: ""))
        case "file": return (BearyIconImages.image(named: "icon_attachment", pointSize: 24), NSLocalizedString("attachment.add", comment: ""))
        case "song": return (BearyIconImages.image(named: "ink_form_composer_song", pointSize: 24), NSLocalizedString("song.of_day", comment: ""))
        case "quote": return (BearyIconImages.image(named: "ink_form_composer_quote", pointSize: 24), NSLocalizedString("timeline.composer.quote", comment: ""))
        case "mention": return (BearyIconImages.image(named: "icon_at", pointSize: 24), NSLocalizedString("people.title", comment: ""))
        default: return (nil, id)
        }
    }

    private func inlineRowHeight(_ concealed: Bool) -> CGFloat {
        BearyHit44.minSize + (concealed ? BearySpace.xs : 2 * BearySpace.xs)
    }

    private var inlineMinimumWidth: CGFloat { BearyHit44.minSize + BearySpace.xs }

    private func render() {
        cells.removeAll()
        for group in [shown, hiddenGroup] {
            group.arrangedSubviews.forEach { $0.removeFromSuperview() }
            let concealed = group === hiddenGroup
            let ids = draft.list(concealed, camera)
            let layout = ToolbarGrid(width: gridWidth, count: ids.count,
                                     minimum: inline ? inlineMinimumWidth : BearyHit44.minSize, inset: BearySpace.lg)
            let margin = inline ? layout.margin : BearySpace.lg
            group.superview?.layoutMargins = UIEdgeInsets(top: 0, left: margin, bottom: 0, right: margin)
            if ids.isEmpty {
                let empty = label(NSLocalizedString("toolbar.drop", comment: ""), .footnote)
                empty.textAlignment = .center
                empty.textColor = .secondaryLabel
                empty.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true // beary-lint: allow approved R2 empty shelf height
                group.addArrangedSubview(empty)
                continue
            }
            let width = inline ? layout.columns : 1
            for offset in stride(from: 0, to: ids.count, by: width) {
                let row = UIStackView()
                row.distribution = .fillEqually
                group.addArrangedSubview(row)
                for index in offset..<min(ids.count, offset + width) {
                    row.addArrangedSubview(cell(ids[index], index, ids.count, concealed))
                }
                // CSS grid retains its column width for a short final row.
                if inline {
                    for _ in min(width, ids.count - offset)..<width {
                        let spacer = UIView()
                        spacer.isUserInteractionEnabled = false
                        spacer.isAccessibilityElement = false
                        row.addArrangedSubview(spacer)
                    }
                }
                if !inline && offset < ids.count - 1 {
                    let line = UIView()
                    line.backgroundColor = .separator
                    line.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                    group.addArrangedSubview(line)
                }
            }
        }
        reset.setTitle(undo == nil ? NSLocalizedString("toolbar.reset", comment: "") :
                        NSLocalizedString("common.undo", comment: ""), for: .normal)
        view.setNeedsLayout()
    }

    private func cell(_ id: String, _ index: Int, _ count: Int, _ concealed: Bool) -> UIView {
        let (image, title) = tool(id)
        let icon = UIImageView(image: image)
        icon.contentMode = .center
        icon.tintColor = BearyColors.ink
        icon.widthAnchor.constraint(equalToConstant: inline ? 44 : 24).isActive = true
        let item = UIStackView()
        item.alignment = .center
        item.heightAnchor.constraint(greaterThanOrEqualToConstant: inline ? inlineRowHeight(concealed) : 46).isActive = true // beary-lint: allow approved R2 list row
        if !inline {
            item.spacing = 13 // beary-lint: allow approved R2 icon-to-title gap
            item.isLayoutMarginsRelativeArrangement = true
            item.layoutMargins = UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.xs)
        }
        let primary = UIButton(type: .custom)
        // R2 inline tiles toggle directly; settings uses only the trailing grip.
        primary.showsMenuAsPrimaryAction = false
        primary.isUserInteractionEnabled = inline
        if inline {
            primary.accessibilityValue = nil
            primary.addAction(UIAction { [weak self] _ in
                _ = self?.move(id, !concealed, Int.max)
            }, for: .touchUpInside)
        }
        primary.accessibilityLabel = title
        primary.accessibilityValue = "\(index + 1) / \(count)"
        let handle: UIView
        if inline {
            let tile = UIView()
            tile.backgroundColor = concealed ? BearyColors.sheetBackground : BearyColors.sheetCard
            tile.layer.cornerRadius = BearyCorners.single
            tile.isUserInteractionEnabled = false
            tile.translatesAutoresizingMaskIntoConstraints = false
            item.insertSubview(tile, at: 0)
            NSLayoutConstraint.activate([
                tile.leadingAnchor.constraint(equalTo: item.leadingAnchor, constant: 2),
                tile.trailingAnchor.constraint(equalTo: item.trailingAnchor, constant: -2),
                tile.topAnchor.constraint(equalTo: item.topAnchor, constant: 2),
                tile.bottomAnchor.constraint(equalTo: item.bottomAnchor, constant: -2)
            ])
            item.addArrangedSubview(UIView())
            item.addArrangedSubview(icon)
            item.addArrangedSubview(UIView())
            item.arrangedSubviews[0].widthAnchor.constraint(equalTo: item.arrangedSubviews[2].widthAnchor).isActive = true
            handle = primary
        } else {
            item.addArrangedSubview(icon)
            item.addArrangedSubview(label(title, .body))
            let grip = BearyToolbarDragGrip(type: .custom)
            grip.setImage(BearyToolbarArtwork.grip, for: .normal)
            grip.tintColor = .secondaryLabel
            grip.imageView?.contentMode = .center
            grip.widthAnchor.constraint(equalToConstant: 44).isActive = true
            grip.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            grip.accessibilityLabel = title
            grip.accessibilityHint = NSLocalizedString(concealed ? "toolbar.show" : "toolbar.hide", comment: "")
            grip.addAction(UIAction { [weak self] _ in
                _ = self?.move(id, !concealed, Int.max)
            }, for: .primaryActionTriggered)
            item.addArrangedSubview(grip)
            handle = grip
        }
        // A transparent button over the content exposes the same choices to
        // keyboard and switch users. The list grip remains a separate hit area.
        primary.translatesAutoresizingMaskIntoConstraints = false
        item.addSubview(primary)
        NSLayoutConstraint.activate([
            primary.topAnchor.constraint(equalTo: item.topAnchor),
            primary.bottomAnchor.constraint(equalTo: item.bottomAnchor),
            primary.leadingAnchor.constraint(equalTo: item.leadingAnchor),
            primary.trailingAnchor.constraint(equalTo: inline ? item.trailingAnchor : handle.leadingAnchor)
        ])
        // Settings exposes the actual, trailing interactive grip to AX.
        // The invisible row surface does not masquerade as a second button.
        primary.isAccessibilityElement = inline
        item.accessibilityElements = [inline ? primary : handle]
        handle.isUserInteractionEnabled = true
        handle.accessibilityIdentifier = id
        let pan = UIPanGestureRecognizer(target: self, action: #selector(reorder(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        handle.addGestureRecognizer(pan)
        scroll.panGestureRecognizer.require(toFail: pan)
        cells[id] = item
        var actions = [UIAccessibilityCustomAction]()
        func action(_ name: String, _ target: Bool, _ position: Int) -> UIAccessibilityCustomAction {
            return UIAccessibilityCustomAction(name: name) { [weak self] _ in
                self?.move(id, target, position) ?? false
            }
        }
        if index > 0 { actions.append(action(NSLocalizedString("toolbar.earlier", comment: ""), concealed, index - 1)) }
        if index + 1 < count { actions.append(action(NSLocalizedString("toolbar.later", comment: ""), concealed, index + 1)) }
        if concealed || count > 1 {
            actions.append(action(concealed ? NSLocalizedString("toolbar.show", comment: "") :
                NSLocalizedString("toolbar.hide", comment: ""), !concealed, Int.max))
        }
        (inline ? primary : handle).accessibilityCustomActions = actions
        if inline {
            primary.accessibilityHint = NSLocalizedString(concealed ? "toolbar.show" : "toolbar.hide", comment: "")
        }
        // The settings row does not pop a second control surface. AX actions remain.
        return item
    }

    @discardableResult private func move(_ id: String, _ concealed: Bool, _ index: Int) -> Bool {
        guard !closed else { return false }
        let before = draft
        draft.move(id, hidden: concealed, index: index, camera: camera)
        guard draft != before else { return false }
        undo = nil
        render()
        BearyHaptics.selection()
        UIAccessibility.post(notification: .layoutChanged, argument: cells[id]?.accessibilityElements?.first)
        return true
    }

    @objc private func reorder(_ pan: UIPanGestureRecognizer) {
        drag(pan, id: pan.view?.accessibilityIdentifier)
    }

    fileprivate func drag(_ sender: UIGestureRecognizer, id: String?) {
        guard !closed else { return }
        let point = sender.location(in: view)
        // Keep inline movement measured in the window, which does not move
        // with a resizing dock or the keyboard. Hit testing stays in the dock.
        let finger = inline ? sender.location(in: view.window) : point
        if sender.state == .began {
            guard lifted == nil, let id, cells[id] != nil else { return }
            lifted = id
            activeGesture = sender
            if !inline { isModalInPresentation = true }
            done.isEnabled = false
            reset.isEnabled = false
            start = finger
            dragMoved = false
            ghost.image = tool(id).0
            ghost.bounds.size = CGSize(width: 50, height: 50)
            if inline {
                ghost.center = CGPoint(x: point.x, y: point.y - 8)
                ghost.transform = CGAffineTransform(scaleX: 1.1, y: 1.1)
                ghost.isHidden = false
                cells[id]?.alpha = 0.19
            }
            return
        }
        guard sender === activeGesture, let source = lifted else { return }
        switch sender.state {
        case .changed, .ended:
            let end = sender.state == .ended
            defer { if end { clearDrag() } }
            guard dragMoved || hypot(finger.x - start.x, finger.y - start.y) >= 7 else { return }
            dragMoved = true
            pointer = point
            ghost.center = CGPoint(x: point.x, y: point.y - 8)
            ghost.transform = CGAffineTransform(scaleX: 1.1, y: 1.1)
            ghost.isHidden = false
            cells[source]?.alpha = 0.19
            if !end { updateTimer() }
            locate(source, commit: end)
        case .cancelled, .failed:
            // Opening the dock can retire the original toolbar touch. Leave
            // the organizer open and let the next real drag start in its grid.
            clearDrag()
        default: break
        }
    }

    private var scrollStep: CGFloat {
        let viewport = scroll.convert(scroll.bounds, to: view)
        return ToolbarDrop.step(pointer, viewport: viewport, offset: scroll.contentOffset.y,
                                height: scroll.contentSize.height, band: BearySpace.xxl)
    }

    private func updateTimer() {
        guard scrollStep != 0 else { stopTimer(); return }
        guard timer == nil else { return }
        let driver = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] tick in
            MainActor.assumeIsolated {
                guard let self, self.timer === tick, let source = self.lifted,
                      self.activeGesture?.state == .changed, self.view.window != nil else {
                    tick.invalidate()
                    return
                }
                let step = self.scrollStep
                guard step != 0 else { self.stopTimer(); return }
                self.scroll.contentOffset.y += step
                self.locate(source, commit: false)
            }
        }
        timer = driver
        RunLoop.main.add(driver, forMode: .common)
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func baseFrame(_ id: String) -> CGRect? {
        guard let cell = cells[id] else { return nil }
        // Only translations preview the rearrangement. Use the original
        // geometric frame, not the animated presentation, for hit decisions.
        return cell.convert(cell.bounds, to: scroll)
            .offsetBy(dx: -cell.transform.tx, dy: -cell.transform.ty)
    }

    private func projectedFrames(_ group: UIStackView, ids: [String]) -> [String: CGRect] {
        guard let wrapper = group.superview, !ids.isEmpty else { return [:] }
        let groupFrame = group.convert(group.bounds, to: scroll)
        let outer = wrapper.convert(wrapper.bounds, to: scroll)
        var frames: [String: CGRect] = [:]
        if inline {
            let grid = ToolbarGrid(width: outer.width, count: ids.count,
                                   minimum: inlineMinimumWidth, inset: BearySpace.lg)
            let rowHeight = inlineRowHeight(group === hiddenGroup)
            let width = max(0, outer.width - 2 * grid.margin)
            let rtl = group.effectiveUserInterfaceLayoutDirection == .rightToLeft
            for start in stride(from: 0, to: ids.count, by: grid.columns) {
                let count = min(grid.columns, ids.count - start)
                let slot = width / CGFloat(grid.columns)
                for col in 0..<count {
                    let visual = rtl ? grid.columns - 1 - col : col
                    frames[ids[start + col]] = CGRect(x: outer.minX + grid.margin + CGFloat(visual) * slot,
                        y: groupFrame.minY + CGFloat(start / grid.columns) * rowHeight,
                        width: slot, height: rowHeight)
                }
            }
        } else {
            var y = groupFrame.minY
            for id in ids {
                let height = baseFrame(id)?.height ?? 46
                frames[id] = CGRect(x: groupFrame.minX, y: y, width: groupFrame.width, height: height)
                y += height + 0.5
            }
        }
        return frames
    }

    private func setPreviewSpace(_ group: UIStackView, extra: CGFloat) {
        let key = ObjectIdentifier(group)
        if extra <= 0.5 {
            previewSpaces.removeValue(forKey: key)?.removeFromSuperview()
            previewHeights.removeValue(forKey: key)
            return
        }
        if let height = previewHeights[key], previewSpaces[key]?.superview === group {
            height.constant = extra
            return
        }
        let space = UIView()
        space.isUserInteractionEnabled = false
        space.isAccessibilityElement = false
        let height = space.heightAnchor.constraint(equalToConstant: extra)
        height.isActive = true
        group.addArrangedSubview(space)
        previewSpaces[key] = space
        previewHeights[key] = height
    }

    private func restorePreview(animated: Bool) {
        guard previewKey != nil || !previewSpaces.isEmpty || cells.values.contains(where: { $0.transform != .identity }) else { return }
        previewKey = nil
        previewDestination = nil
        for space in previewSpaces.values { space.removeFromSuperview() }
        previewSpaces.removeAll()
        previewHeights.removeAll()
        let resetFrames = { self.cells.values.forEach { $0.transform = .identity } }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: BearyMotion.fast, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut],
                           animations: resetFrames)
        } else { UIView.performWithoutAnimation(resetFrames) }
        view.setNeedsLayout()
    }

    private func previewMove(_ source: String, concealed: Bool, index: Int) -> CGRect? {
        let key = "\(source):\(concealed):\(index)"
        if previewKey == key { return previewDestination }
        var proposed = draft
        proposed.move(source, hidden: concealed, index: index, camera: camera)
        guard proposed != draft else { restorePreview(animated: true); return nil }
        previewKey = key

        // Allow a new wrapped row (or new list row) to occupy real space
        // without tearing down any active gesture's source view.
        UIView.performWithoutAnimation {
            for group in [shown, hiddenGroup] {
                let hidden = group === hiddenGroup
                let old = draft.list(hidden, camera)
                let next = proposed.list(hidden, camera)
                let origin = group.convert(group.bounds, to: scroll).minY
                let oldBottom = old.compactMap(baseFrame).map(\.maxY).max() ?? (origin + group.bounds.height)
                let nextBottom = projectedFrames(group, ids: next).values.map(\.maxY).max() ?? (origin + BearyHit44.minSize)
                setPreviewSpace(group, extra: max(0, nextBottom - oldBottom))
            }
            view.layoutIfNeeded()
        }
        guard !closed, lifted == source else { restorePreview(animated: false); return nil }
        var destination = projectedFrames(shown, ids: proposed.list(false, camera))
        destination.merge(projectedFrames(hiddenGroup, ids: proposed.list(true, camera))) { _, new in new }
        previewDestination = destination[source]
        var translations: [String: CGAffineTransform] = [:]
        for id in cells.keys where id != source {
            guard let from = baseFrame(id), let to = destination[id] else {
                translations[id] = .identity
                continue
            }
            translations[id] = CGAffineTransform(translationX: to.midX - from.midX,
                                                 y: to.midY - from.midY)
        }
        let animate = {
            for (id, transform) in translations { self.cells[id]?.transform = transform }
        }
        if UIAccessibility.isReduceMotionEnabled { UIView.performWithoutAnimation(animate) }
        else {
            UIView.animate(withDuration: BearyMotion.fast, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut],
                           animations: animate)
        }
        return previewDestination
    }

    private func locate(_ source: String, commit: Bool) {
        let point = view.convert(pointer, to: scroll)
        let target = [shown, hiddenGroup].first {
            scroll.bounds.contains(point) && $0.convert($0.bounds, to: scroll)
                .insetBy(dx: -BearySpace.md, dy: -BearySpace.xs).contains(point)
        }
        for group in [shown, hiddenGroup] {
            group.layer.borderColor = view.tintColor.cgColor
            group.layer.borderWidth = group === target ? 1 : 0
        }
        marker.isHidden = true
        guard let target else { restorePreview(animated: true); return }
        let concealed = target === hiddenGroup
        let ids = draft.list(concealed, camera).filter { $0 != source }
        let frames = ids.compactMap(baseFrame)
        guard frames.count == ids.count else { return }
        let rtl = target.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let index = ToolbarDrop.index(point, frames: frames, grid: inline, rtl: rtl)
        if let frame = previewMove(source, concealed: concealed, index: index) {
            if inline {
                marker.frame = CGRect(x: rtl ? frame.maxX - 2 : frame.minX, y: frame.minY, width: 2, height: frame.height)
            } else {
                marker.frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 2)
            }
            marker.isHidden = false
        }
        if commit { move(source, concealed, index) }
    }

    private func clearDrag() {
        stopTimer()
        restorePreview(animated: false)
        activeGesture = nil
        lifted = nil
        dragMoved = false
        if !inline { isModalInPresentation = false }
        done.isEnabled = true
        reset.isEnabled = true
        marker.isHidden = true
        ghost.isHidden = true
        ghost.transform = .identity
        organizerTitle.text = NSLocalizedString(inline ? "toolbar.organize_inline" : "toolbar.customize", comment: "")
        for cell in cells.values { cell.alpha = 1 }
        shown.layer.borderWidth = 0
        hiddenGroup.layer.borderWidth = 0
    }

    @objc private func restore() {
        if let previous = undo {
            draft = previous
            undo = nil
        } else {
            undo = draft
            draft.restoreDefaults()
        }
        render()
        UIAccessibility.post(notification: .layoutChanged, argument: reset)
    }

    @objc private func checkOwner() {
        if ToolbarSession() != session { abort() }
    }

    @objc func abort() { finish(false) }
    @objc private func cancelTapped() { finish(false, restoreInput: true) }
    @objc private func commit() { finish(true, restoreInput: true) }

    override func accessibilityPerformEscape() -> Bool {
        cancelTapped()
        return true
    }

    private func finish(_ save: Bool, dismissed: Bool = false, restoreInput: Bool = false) {
        guard !closed else { return }
        closed = true
        NotificationCenter.default.removeObserver(self)
        if save && lifted == nil && UIApplication.shared.applicationState == .active {
            session.save(draft, replacing: initial)
        }
        clearDrag()
        if let composer = parent as? BearyComposerViewController {
            willMove(toParent: nil)
            inlineShield?.removeFromSuperview()
            composer.unmountToolbarOrganizer(view)
            removeFromParent()
            composer.toolbarEditor = nil
            if restoreInput, ToolbarSession() == session, composer.viewIfLoaded?.window != nil,
               composer.editDocumentClearIsCurrent, !composer.isBeingDismissed,
               !composer.isMovingFromParent, !composer.editOriginFrozen {
                suspendedInput?.becomeFirstResponder()
            }
            let previous = returnFocus.flatMap { $0.isDescendant(of: composer.toolbarTools) ? $0 : nil }
            let first = composer.toolbarOrder.first.flatMap { composer.toolbarButtons[$0] }
            UIAccessibility.post(notification: .screenChanged, argument: previous ?? first)
        } else if !dismissed && presentingViewController != nil {
            dismiss(animated: BearyMotion.animated(true)) { [weak button = returnFocus] in
                UIAccessibility.post(notification: .screenChanged, argument: button)
            }
        } else {
            UIAccessibility.post(notification: .screenChanged, argument: returnFocus)
        }
    }
}
