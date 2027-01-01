import UIKit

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
        guard let button, button.isEnabled, button.isDescendant(of: toolbarTools),
              canBeginEdgeCancel(), !editOriginFrozen, !editDocumentRetiredByClear, editDocumentClearIsCurrent,
              !isPublishOriginMismatch(), !isBeingDismissed, !isMovingFromParent, view.window != nil,
              let editor = BearyToolbarOrganizer(inline: true) else { return nil }
        editor.returnFocus = button
        toolbarEditor = editor
        addChild(editor)
        let cover = editor.view!
        cover.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(cover)
        NSLayoutConstraint.activate([
            cover.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cover.topAnchor.constraint(equalTo: view.topAnchor),
            cover.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            editor.panel.bottomAnchor.constraint(equalTo: toolbarContainer.bottomAnchor),
            editor.panel.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            editor.panel.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor)
        ])
        editor.didMove(toParent: self)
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
    private let ghost = UIImageView()
    private let reset = UIButton(type: .system)
    private let done = UIButton(type: .system)
    private let header = UIStackView()
    private var inlineHeight: NSLayoutConstraint?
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
        // Transparent inline backdrop protects the original document without dimming it.
        view.backgroundColor = inline ? .clear : BearyColors.sheetBackground
        panel.backgroundColor = BearyColors.sheetBackground
        panel.layer.cornerRadius = inline ? 0 : 18 // beary-lint: allow Approved settings organizer radius (18 pt).
        panel.clipsToBounds = true
        panel.axis = .vertical
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        let safe = view.safeAreaLayoutGuide
        if inline {
            // Catch horizontal swipes only on the uncovered backdrop, never on a tool.
            let backdrop = UIView()
            backdrop.translatesAutoresizingMaskIntoConstraints = false
            view.insertSubview(backdrop, belowSubview: panel)
            NSLayoutConstraint.activate([
                backdrop.topAnchor.constraint(equalTo: view.topAnchor),
                backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                backdrop.bottomAnchor.constraint(equalTo: panel.topAnchor)
            ])
            for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
                let swipe = UISwipeGestureRecognizer(target: self, action: #selector(abort))
                swipe.direction = direction
                backdrop.addGestureRecognizer(swipe)
            }
            let height = panel.heightAnchor.constraint(equalToConstant: 176) // beary-lint: allow initial inline estimate; fitted from actual controls after layout.
            height.priority = .defaultHigh
            inlineHeight = height
            NSLayoutConstraint.activate([height, panel.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor)])
        } else {
            NSLayoutConstraint.activate([
                panel.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
                panel.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
                panel.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
                panel.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
            ])
        }
        let cancel = UIButton(type: .system)
        configure(cancel, NSLocalizedString("common.cancel", comment: ""), #selector(abort))
        configure(done, NSLocalizedString("common.done", comment: ""), #selector(commit))
        if inline { cancel.setTitleColor(BearyColors.ink, for: .normal) }
        header.axis = .horizontal
        header.alignment = .center
        header.isLayoutMarginsRelativeArrangement = true
        header.layoutMargins = UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.lg)
        header.addArrangedSubview(cancel)
        if inline {
            let title = label(NSLocalizedString("toolbar.organize_inline", comment: ""), .headline)
            title.textAlignment = .center
            title.accessibilityTraits = .header
            title.setContentHuggingPriority(.defaultLow, for: .horizontal)
            header.addArrangedSubview(title)
        } else {
            header.addArrangedSubview(UIView())
        }
        header.addArrangedSubview(done)
        if inline { cancel.widthAnchor.constraint(equalTo: done.widthAnchor).isActive = true }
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
        if !inline {
            let title = label(NSLocalizedString("toolbar.customize", comment: ""), .title2)
            title.textAlignment = .center
            title.accessibilityTraits = .header
            content.addArrangedSubview(title)
        }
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
        ghost.backgroundColor = BearyColors.sheetCard
        ghost.layer.cornerRadius = BearyCorners.single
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

    // Grow the actual toolbar stack's top margin so metadata and document
    // viewport reflow above the in-place editor, not behind an overlay.
    private func fitInlineHeight() {
        guard let composer = parent as? BearyComposerViewController,
              let inlineHeight, gridWidth > 0 else { return }
        let heading = header.systemLayoutSizeFitting(
            CGSize(width: gridWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        let body = content.systemLayoutSizeFitting(
            CGSize(width: gridWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        let bottom = composer.toolbarContainer.convert(composer.toolbarContainer.bounds, to: view).maxY
        let available = max(44, bottom - view.safeAreaLayoutGuide.layoutFrame.minY)
        let desired = min(available, ceil(heading + body + 12))
        if abs(inlineHeight.constant - desired) > 0.5 { inlineHeight.constant = desired }
        var margins = composer.toolbarTools.directionalLayoutMargins
        let baseHeight = max(0, composer.toolbarContainer.bounds.height - margins.top)
        let expansion = max(0, desired - baseHeight)
        if abs(margins.top - expansion) > 0.5 {
            margins.top = expansion
            composer.toolbarTools.directionalLayoutMargins = margins
            composer.view.setNeedsLayout()
        }
    }

    private func restoreToolbarSpace() {
        guard inline, let composer = parent as? BearyComposerViewController else { return }
        var margins = composer.toolbarTools.directionalLayoutMargins
        margins.top = 0
        composer.toolbarTools.directionalLayoutMargins = margins
        composer.view.setNeedsLayout()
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
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addTarget(self, action: selector, for: .touchUpInside)
    }

    private func tool(_ id: String) -> (UIImage?, String) {
        switch id {
        case "template": return (BearyIconImages.image(named: "icon_file_text", pointSize: 24), NSLocalizedString("template.composer.tool_label", comment: ""))
        case "image": return (BearyIconImages.image(named: "ink_form_composer_add_image", pointSize: 24), NSLocalizedString("timeline.composer.add_image", comment: ""))
        case "camera": return (BearyIconImages.image(named: "ink_form_composer_camera", pointSize: 24), NSLocalizedString("composer.camera.take_photo", comment: ""))
        case "sticker": return (UIImage(systemName: "face.smiling", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 24, weight: .medium)), NSLocalizedString("stamp.library", comment: ""))
        case "voice": return (BearyIconImages.image(named: "icon_mic", pointSize: 24), NSLocalizedString("composer.voice.add", comment: ""))
        case "file": return (BearyIconImages.image(named: "icon_attachment", pointSize: 24), NSLocalizedString("attachment.add", comment: ""))
        case "song": return (BearyIconImages.image(named: "ink_form_composer_song", pointSize: 24), NSLocalizedString("song.of_day", comment: ""))
        case "quote": return (BearyIconImages.image(named: "ink_form_composer_quote", pointSize: 24), NSLocalizedString("timeline.composer.quote", comment: ""))
        case "mention": return (BearyIconImages.image(named: "icon_at", pointSize: 24), NSLocalizedString("people.title", comment: ""))
        default: return (nil, id)
        }
    }

    private func render() {
        cells.removeAll()
        for group in [shown, hiddenGroup] {
            group.arrangedSubviews.forEach { $0.removeFromSuperview() }
            let concealed = group === hiddenGroup
            let ids = draft.list(concealed, camera)
            let layout = ToolbarGrid(width: gridWidth, count: ids.count, minimum: BearyHit44.minSize, inset: BearySpace.lg)
            let margin = inline ? layout.margin : BearySpace.lg
            group.superview?.layoutMargins = UIEdgeInsets(top: 0, left: margin, bottom: 0, right: margin)
            if ids.isEmpty {
                let empty = label(NSLocalizedString("toolbar.drop", comment: ""), .footnote)
                empty.textAlignment = .center
                empty.textColor = .secondaryLabel
                empty.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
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
        icon.widthAnchor.constraint(equalToConstant: 44).isActive = true
        let item = UIStackView()
        item.alignment = .center
        item.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let primary = UIButton(type: .custom)
        primary.showsMenuAsPrimaryAction = true
        primary.accessibilityLabel = title
        primary.accessibilityValue = "\(index + 1) / \(count)"
        let handle: UIView
        if inline {
            if !concealed {
                let tile = UIView()
                tile.backgroundColor = BearyColors.sheetCard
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
            }
            item.addArrangedSubview(UIView())
            item.addArrangedSubview(icon)
            item.addArrangedSubview(UIView())
            item.arrangedSubviews[0].widthAnchor.constraint(equalTo: item.arrangedSubviews[2].widthAnchor).isActive = true
            handle = primary
        } else {
            item.addArrangedSubview(icon)
            item.addArrangedSubview(label(title, .body))
            let grip = UIImageView(image: UIImage(systemName: "line.3.horizontal"))
            grip.tintColor = .tertiaryLabel
            grip.contentMode = .center
            grip.widthAnchor.constraint(equalToConstant: 44).isActive = true
            grip.heightAnchor.constraint(equalToConstant: 44).isActive = true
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
        item.accessibilityElements = [primary]
        handle.isUserInteractionEnabled = true
        handle.accessibilityIdentifier = id
        let pan = UIPanGestureRecognizer(target: self, action: #selector(reorder(_:)))
        pan.maximumNumberOfTouches = 1
        handle.addGestureRecognizer(pan)
        scroll.panGestureRecognizer.require(toFail: pan)
        cells[id] = item
        var actions = [UIAccessibilityCustomAction]()
        var menu = [UIAction]()
        func action(_ name: String, _ target: Bool, _ position: Int) -> UIAccessibilityCustomAction {
            menu.append(UIAction(title: name) { [weak self] _ in
                self?.move(id, target, position)
            })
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
        primary.accessibilityCustomActions = actions
        primary.menu = UIMenu(children: menu)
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
        if sender.state == .began {
            guard lifted == nil, let id, cells[id] != nil else { return }
            lifted = id
            activeGesture = sender
            if !inline { isModalInPresentation = true }
            done.isEnabled = false
            reset.isEnabled = false
            start = point
            ghost.image = tool(id).0
            ghost.bounds.size = CGSize(width: 48, height: 48)
            return
        }
        guard sender === activeGesture, let source = lifted else { return }
        switch sender.state {
        case .changed, .ended:
            let end = sender.state == .ended
            defer { if end { clearDrag() } }
            guard !ghost.isHidden || hypot(point.x - start.x, point.y - start.y) > 6 else { return }
            pointer = point
            ghost.center = point
            ghost.isHidden = false
            cells[source]?.alpha = 0.35
            if !end { updateTimer() }
            locate(source, commit: end)
        case .cancelled, .failed:
            clearDrag()
            if sender is UILongPressGestureRecognizer { abort() }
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
                                   minimum: BearyHit44.minSize, inset: BearySpace.lg)
            let width = max(0, outer.width - 2 * grid.margin)
            let rtl = group.effectiveUserInterfaceLayoutDirection == .rightToLeft
            for start in stride(from: 0, to: ids.count, by: grid.columns) {
                let count = min(grid.columns, ids.count - start)
                let slot = width / CGFloat(count)
                for col in 0..<count {
                    let visual = rtl ? count - 1 - col : col
                    frames[ids[start + col]] = CGRect(x: outer.minX + grid.margin + CGFloat(visual) * slot,
                        y: groupFrame.minY + CGFloat(start / grid.columns) * BearyHit44.minSize,
                        width: slot, height: BearyHit44.minSize)
                }
            }
        } else {
            var y = groupFrame.minY
            for id in ids {
                let height = baseFrame(id)?.height ?? BearyHit44.minSize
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
                let oldBottom = old.compactMap(baseFrame).map(\.maxY).max() ?? (origin + BearyHit44.minSize)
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
        if !inline { isModalInPresentation = false }
        done.isEnabled = true
        reset.isEnabled = true
        marker.isHidden = true
        ghost.isHidden = true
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
    @objc private func commit() { finish(true) }

    override func accessibilityPerformEscape() -> Bool {
        abort()
        return true
    }

    private func finish(_ save: Bool, dismissed: Bool = false) {
        guard !closed else { return }
        closed = true
        NotificationCenter.default.removeObserver(self)
        restoreToolbarSpace()
        if save && lifted == nil && UIApplication.shared.applicationState == .active {
            session.save(draft, replacing: initial)
        }
        clearDrag()
        if let composer = parent as? BearyComposerViewController {
            willMove(toParent: nil)
            view.removeFromSuperview()
            removeFromParent()
            composer.toolbarEditor = nil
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
