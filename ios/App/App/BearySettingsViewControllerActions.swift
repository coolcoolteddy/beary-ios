import UIKit

// O-2 拆分：关闭/重试/登录/退出（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    // MARK: - 动作

    @objc func closeButtonTapped() {
        onClose?()
    }

    func retryButtonTapped() {
        loadAll()
    }

    @objc func editLocalProfile() {
        guard SessionManager.shared.isConfirmedLocalGuest else { return }
        identityHeader.beginEditingProfile()
    }




    /// F8：退出登录（点按先弹确认，脚注文案入弹窗；确认后按下方乐观口径执行退出）。
    /// App 现有退出逻辑 = BearyAPI.logout + 清本地 cookie + 本地退出）。
    /// 乐观更新（退出登录失败不回滚）：点按即本地退出——成功分支的本地动作
    /// （清 cookie、清态、关设置页／弹登录页）原样提前到点按时执行，登出 POST
    /// 放后台跑；设备侧退出即最终态，服务端会话自行过期，想回来就重登。
    /// 后台 POST 的成败不改本地结论、不弹提示。
    @objc func logoutButtonTapped() {
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.logout_confirm_title", comment: ""), message: NSLocalizedString("settings.logout_confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.logout_confirm_title", comment: ""), style: .default) { [weak self] in
                guard let self = self else { return }
                // 第七轮审计 03：登出回包账号绑定——发起时捕获账号 ID＋authEpoch，
                // 回包先校验；已切号时只定向清发起账号，不碰当前号、不清 cookie、
                // 不关页/弹登录（本次退出对当前会话无事可做）。
                // 乐观退出把这道校验提前到点按时同步做：点按与清态之间没有异步
                // 间隙，会话不可能在中间切走；校验失败时沿旧口径只定向清发起账号。
                let accountId = SessionManager.shared.currentUser?.id
                let epoch = BearyAPI.shared.authEpoch
                // 登出队列（数据同步审阅 #8）：清本地态之前先把当前 token 抄进
                // 持久队列（signOutLocally 会删保管库项，事后抄不到）；本地 token
                // 无论如何丢弃，本次登出请求落定成功即撤条，失败留待下次启动／
                // 回前台按退避补发，服务端会话不再因一次失败就永远活着。
                var enqueued = false
                if let accountId = accountId, let token = SessionManager.shared.currentSessionToken(), !token.isEmpty {
                    BearyLogoutQueue.enqueue(userId: accountId, token: token)
                    enqueued = true
                }
                // 登出只走一条路：入队即试发、成功撤条、失败退避补发，
                // 不再另直发一次（双发时任一成功都可能撤掉另一枚
                // token 的条目）。只有抄不到 token、没入队时，才直发
                // 一次 cookie 登出兜底；成败不回滚、不提示。
                if !enqueued {
                    BearyAPI.shared.logout { _ in } // local-first: allow explicit logout when no token was queued
                }
                guard SessionManager.shared.isCurrentAuthSession(accountId: accountId, epoch: epoch) else {
                    if let accountId = accountId {
                        SessionManager.shared.purgeLocalState(forAccountId: accountId)
                    }
                    return
                }
                SessionManager.shared.clearLocalCookies()
                SessionManager.shared.signOutLocally()
                if let handler = self.onLoggedOut {
                    handler()
                } else {
                    self.onClose?()
                }
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel, handler: nil),
        ])
    }
}

extension BearySettingsViewController: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        identityHeader.requestBack()
    }
}

final class BearySettingsIdentityHeader: UIView, UITextFieldDelegate {
    private weak var host: BearySettingsViewController?
    private let portrait = UIImageView()
    private let name = UITextField()
    private let underline = UIView()
    private lazy var portraitSize = portrait.widthAnchor.constraint(equalToConstant: 86)
    private lazy var portraitTop = portrait.topAnchor.constraint(equalTo: topAnchor, constant: 32)
    private lazy var nameGap = name.topAnchor.constraint(equalTo: portrait.bottomAnchor, constant: 3)
    private let edit = UIButton(type: .custom)
    private let back = UIButton(type: .system)
    private let done = UIButton(type: .system)
    private let picker = UIScrollView()
    private let grid = UIStackView()
    private let profileID = UISheetPresentationController.Detent.Identifier("settings.profile")
    private var profileHeight: CGFloat = 0
    private var invalidationPending = false
    private var savedOffset: CGPoint?
    private var choices = [BearySettingsAvatarChoice]()
    private var originalName = ""
    private var initialAsset: String?
    private var selectedAsset: String?
    private var valid: (() -> Bool)?
    private var commit: ((String, Data?) -> Bool)?
    private var revision = 0
    private var editing: Bool { valid != nil }
    private var draft: String { (name.text ?? "").trimmed }
    private var changed: Bool { originalName != draft || initialAsset != selectedAsset }
    private let groups = BearyWinkfoldAvatars.pickerGroups
    private lazy var packControl = BearyPillSegmentedControl(
        titles: groups.map { BearyWinkfoldAvatars.pickerTitle($0.title) }, selectedIndex: 0)
    private var assets = [String]()

    private var packRevision = 0

    private func displayPack(_ index: Int) {
        guard groups.indices.contains(index) else { return }
        packRevision &+= 1
        let binding = packRevision
        let group = groups[index]
        packControl.selectedIndex = index
        let offset = groups.prefix(index).reduce(0) { $0 + $1.slugs.count }
        assets = group.slugs.map { BearyWinkfoldAvatars.assetName(packTitle: group.title, slug: $0) }
        for (item, button) in choices.enumerated() {
            button.isHidden = !assets.indices.contains(item)
            guard !button.isHidden else { continue }
            button.accessibilityIdentifier = "settings.avatar.\(offset + item)"
            let slug = group.slugs[item]
            button.accessibilityLabel = BearyCrayonPortraits.label(slug) ?? slug
            let asset = assets[item]
            button.thumbnail.image = nil
            button.isEnabled = false
            if group.title == BearyCrayonPortraits.pack {
                // Square cell capped at 80 pt, inset to 80% by the grid.
                let side = min(80, max(44, bounds.width / 5)) * 0.8
                BearyCrayonPortraits.load(asset, points: side, scale: traitCollection.displayScale) { [weak self, weak button] image in
                    guard let self, let button, self.packRevision == binding,
                          self.valid?() == true, self.assets.indices.contains(item),
                          self.assets[item] == asset, self.choices[item] === button else { return }
                    button.thumbnail.image = image
                    button.isEnabled = image != nil
                }
            } else {
                button.thumbnail.image = UIImage(named: asset)
                button.isEnabled = button.thumbnail.image != nil
            }
        }
        updateDone()
    }

    func install(in controller: BearySettingsViewController) {
        host = controller
        translatesAutoresizingMaskIntoConstraints = false
        portrait.contentMode = .scaleAspectFit
        portrait.clipsToBounds = true
        portrait.backgroundColor = BearyColors.identityPaper
        name.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .boldSystemFont(ofSize: 23))
        underline.isUserInteractionEnabled = false
        underline.backgroundColor = .separator
        name.adjustsFontForContentSizeCategory = true
        name.textColor = BearyColors.ink
        name.textAlignment = .center
        name.placeholder = NSLocalizedString("editprofile.name_label", comment: "")
        name.accessibilityLabel = name.placeholder
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.returnKeyType = .done
        name.delegate = self
        name.addTarget(self, action: #selector(updateDone), for: .editingChanged)
        edit.accessibilityIdentifier = "settings.identity"
        name.accessibilityIdentifier = "profile.localName"
        back.accessibilityIdentifier = "settings.identity.back"
        edit.accessibilityLabel = NSLocalizedString("editprofile.title", comment: "")
        edit.addTarget(self, action: #selector(editIdentity(_:event:)), for: .touchUpInside)
        back.setImage(BearyIconImages.image(named: "icon_back", pointSize: 22), for: .normal)
        back.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        back.addTarget(self, action: #selector(requestBack), for: .touchUpInside)
        done.setTitle(NSLocalizedString("common.done", comment: ""), for: .normal)
        done.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        done.titleLabel?.adjustsFontForContentSizeCategory = true
        done.addTarget(self, action: #selector(finish), for: .touchUpInside)
        for item in [portrait, name, underline, edit, back, done] {
            item.translatesAutoresizingMaskIntoConstraints = false
            item.tintColor = item === name ? .systemBlue : BearyColors.ink
            addSubview(item)
        }
        let size = portraitSize
        size.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            portraitTop,
            underline.centerXAnchor.constraint(equalTo: name.centerXAnchor),
            underline.bottomAnchor.constraint(equalTo: name.bottomAnchor),
            underline.widthAnchor.constraint(equalTo: name.widthAnchor),
            underline.heightAnchor.constraint(equalToConstant: 1),
            portrait.centerXAnchor.constraint(equalTo: centerXAnchor),
            size, portrait.heightAnchor.constraint(equalTo: portrait.widthAnchor),
            portrait.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            nameGap,
            name.centerXAnchor.constraint(equalTo: centerXAnchor),
            name.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.8),
            name.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            name.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.sm),
            edit.topAnchor.constraint(equalTo: portrait.topAnchor),
            edit.bottomAnchor.constraint(equalTo: name.bottomAnchor),
            edit.leadingAnchor.constraint(equalTo: leadingAnchor),
            edit.trailingAnchor.constraint(equalTo: trailingAnchor),
            done.trailingAnchor.constraint(equalTo: trailingAnchor),
            done.leadingAnchor.constraint(greaterThanOrEqualTo: portrait.trailingAnchor),
            back.leadingAnchor.constraint(equalTo: leadingAnchor)
        ])
        for button in [done, back] {
            NSLayoutConstraint.activate([
                button.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.md),
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
            ])
        }
        registerForTraitChanges([UITraitVerticalSizeClass.self]) { (header: BearySettingsIdentityHeader, _: UITraitCollection) in
            header.updateIdentityMetrics()
        }
        setMode(false)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshIdentity),
            name: BearyProfileAssetsStore.changedName, object: nil)
    }

    @objc func refreshIdentity() {
        if valid?() == true { return }
        if editing {
            leave()
            return
        }
        let session = SessionManager.shared
        guard let owner = session.handoffLocalOwner(), owner == BearyAvatarLocal.accountId else {
            // A replacement credential cannot display or edit a previous owner's profile.
            edit.isEnabled = false
            name.text = nil
            edit.accessibilityValue = nil
            portrait.bearySetImage(url: nil, placeholder: BearyWinkfoldAvatars.defaultImage(accountId: -1))
            return
        }
        edit.isEnabled = true
        name.text = owner == SessionManager.localAccountId
            ? BearyLocalDisplayName.value : session.localPresentationUser?.settingsDisplayName
        edit.accessibilityValue = name.text
        portrait.bearySetImage(url: nil, placeholder: BearyWinkfoldAvatars.defaultImage(accountId: owner))
        if let asset = BearyCrayonPortraits.selectedName(accountId: owner),
           let image = BearyCrayonPortraits.image(asset) {
            portrait.image = image
        } else if let data = BearyProfileAssetsStore.avatarData(accountId: owner) {
            portrait.image = UIImage(data: data) ?? portrait.image
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        portrait.layer.cornerRadius = portrait.bounds.height / 2
    }

    @objc private func editIdentity(_ sender: UIButton, event: UIEvent) {
        let focusName = event.allTouches?.contains { name.frame.contains($0.location(in: self)) } == true
        beginEditingProfile()
        if focusName && editing { name.becomeFirstResponder() }
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        underline.backgroundColor = .systemBlue
        updateIdentityMetrics()
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        underline.backgroundColor = .separator
        updateIdentityMetrics()
    }

    private func updateIdentityMetrics() {
        let typing = editing && name.isEditing
        let compact = traitCollection.verticalSizeClass == .compact
        portraitSize.constant = typing ? 62 : (compact ? 76 : (editing ? 94 : 86))
        portraitTop.constant = typing || compact ? 24 : (editing ? 44 : 32)
        nameGap.constant = typing ? 1 : (editing ? 7 : 3)
    }

    @objc func beginEditingProfile() {
        guard let host, !editing, host.presentedViewController == nil, !host.isBeingDismissed else { return }
        let session = SessionManager.shared
        guard let owner = session.handoffLocalOwner(),
              owner == BearyAvatarLocal.accountId,
              owner == SessionManager.localAccountId || owner > 0,
              let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return }
        let generation = session.currentSessionGeneration
        let epoch = session.currentAuthEpoch
        let token = session.currentSessionToken()
        let local = owner == SessionManager.localAccountId
        let original = local ? BearyLocalDisplayName.value : (session.localPresentationUser?.settingsDisplayName ?? "")
        let originalOverride = local ? nil : BearyLocalDisplayName.accountNameOverride(owner)
        guard let record = BearyProfileAssetsStore.setStrict(accountId: owner)?.avatar else { return }
        let current = {
            session.handoffLocalOwner() == owner && BearyAvatarLocal.accountId == owner
                && session.currentSessionGeneration == generation && session.currentAuthEpoch == epoch
                && session.currentSessionToken() == token && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
        }
        guard current() else { return }
        valid = current
        commit = { value, data in
            guard current() else { return false }
            if local {
                guard BearyLocalDisplayName.value == original else { return false }
                if value != original && !BearyLocalDisplayName.save(value, ticket: ticket) { return false }
            } else {
                guard (session.localPresentationUser?.settingsDisplayName ?? "") == original,
                      BearyLocalDisplayName.accountNameOverride(owner) == originalOverride else { return false }
                if value != original && !BearyLocalDisplayName.replaceAccountNameOverride(
                    value, owner: owner, expected: originalOverride, ticket: ticket, mayCommit: current) { return false }
            }
            if let data, !BearyProfileAssetsStore.replaceLocalAvatar(data, accountId: owner, expected: record, ticket: ticket, mayCommit: current) {
                if current(), original != value {
                    if local, BearyLocalDisplayName.value == value {
                        _ = BearyLocalDisplayName.save(original, ticket: ticket)
                    } else if !local {
                        _ = BearyLocalDisplayName.replaceAccountNameOverride(
                            originalOverride, owner: owner, expected: value, ticket: ticket, mayCommit: current)
                    }
                }
                return false
            }
            return current()
        }
        originalName = original
        name.text = original
        if let hash = record.hash {
            initialAsset = BearyCrayonPortraits.name(forHash: hash)
                ?? BearyProfileAssetsStore.avatarData(accountId: owner).flatMap { BearyWinkfoldAvatars.assetName(forData: $0) }
        } else {
            initialAsset = BearyWinkfoldAvatars.defaultAssetName(accountId: owner)
        }
        selectedAsset = initialAsset
        if choices.isEmpty { buildGrid(host) }
        displayPack(groups.firstIndex { $0.slugs.contains(initialAsset ?? "") } ?? 0)
        picker.setContentOffset(.zero, animated: false)
        setMode(true)
    }

    private func buildGrid(_ controller: BearySettingsViewController) {
        picker.translatesAutoresizingMaskIntoConstraints = false
        picker.keyboardDismissMode = .interactive
        picker.contentInsetAdjustmentBehavior = .never
        controller.view.addSubview(picker)
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.axis = .vertical
        grid.spacing = BearySpace.md
        picker.addSubview(grid)
        let aboveKeyboard = picker.bottomAnchor.constraint(equalTo: controller.view.keyboardLayoutGuide.topAnchor)
        aboveKeyboard.priority = .defaultHigh
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: bottomAnchor),
            picker.centerXAnchor.constraint(equalTo: centerXAnchor),
            picker.widthAnchor.constraint(equalTo: widthAnchor),
            aboveKeyboard, picker.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
            grid.topAnchor.constraint(equalTo: picker.contentLayoutGuide.topAnchor, constant: BearySpace.md),
            grid.bottomAnchor.constraint(equalTo: picker.contentLayoutGuide.bottomAnchor, constant: -BearySpace.lg),
            grid.centerXAnchor.constraint(equalTo: picker.frameLayoutGuide.centerXAnchor),
            grid.widthAnchor.constraint(equalTo: picker.frameLayoutGuide.widthAnchor),
            picker.contentLayoutGuide.widthAnchor.constraint(equalTo: picker.frameLayoutGuide.widthAnchor)
        ])
        grid.addArrangedSubview(packControl)
        packControl.onSelect = { [weak self] index in
            guard let self, self.valid?() == true, self.packControl.selectedIndex != index else { return }
            self.name.resignFirstResponder()
            self.displayPack(index)
        }
        let capacity = groups.map { $0.slugs.count }.max() ?? 0
        for start in stride(from: 0, to: capacity, by: 5) {
            let row = UIStackView()
            row.distribution = .fillEqually
            grid.addArrangedSubview(row)
            for index in start..<min(start + 5, capacity) {
                let button = BearySettingsAvatarChoice(type: .custom)
                button.tag = index
                button.addTarget(self, action: #selector(selectPortrait(_:)), for: .touchUpInside)
                let image = button.thumbnail
                image.contentMode = .scaleAspectFit
                image.translatesAutoresizingMaskIntoConstraints = false
                button.addSubview(image)
                button.installSelection()
                row.addArrangedSubview(button)
                let square = button.heightAnchor.constraint(equalTo: button.widthAnchor)
                square.priority = UILayoutPriority(999)
                NSLayoutConstraint.activate([
                    square, button.heightAnchor.constraint(lessThanOrEqualToConstant: 80),
                    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                    image.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                    image.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                    image.widthAnchor.constraint(equalTo: button.heightAnchor, multiplier: 0.8),
                    image.heightAnchor.constraint(equalTo: image.widthAnchor)
                ])
                choices.append(button)
            }
        }
    }

    @objc private func selectPortrait(_ sender: UIButton) {
        guard valid?() == true, assets.indices.contains(sender.tag),
              let image = choices[sender.tag].thumbnail.image else { return }
        name.resignFirstResponder()
        let asset = assets[sender.tag]
        selectedAsset = asset
        portrait.image = image
        if BearyCrayonPortraits.names.contains(asset) {
            let token = revision
            BearyCrayonPortraits.load(asset, points: 94, scale: traitCollection.displayScale) { [weak self] full in
                guard let self, let full, self.revision == token, self.valid?() == true,
                      self.selectedAsset == asset else { return }
                self.portrait.image = full
            }
        }
        updateDone()
    }

    @objc private func updateDone() {
        done.isEnabled = !editing || (changed && name.markedTextRange == nil)
        for button in choices where assets.indices.contains(button.tag) {
            let selected = selectedAsset == assets[button.tag]
            button.accessibilityTraits = selected ? [.button, .selected] : .button
            button.check.isHidden = !selected
            button.ring.isHidden = !selected
        }
    }


    // Measure the actual content, independent of the current detent and keyboard.
    // UIKit adds the bottom safe area to a custom detent on edge-attached sheets.
    func updateProfileHeight() {
        guard editing, let host, grid.superview != nil, bounds.width > 0 else { return }
        picker.layoutIfNeeded()
        guard grid.bounds.height > 0 else { return }
        let height = ceil(frame.maxY + BearySpace.md + grid.bounds.height + BearySpace.lg)
        guard profileHeight != height else { return }
        profileHeight = height
        guard let sheet = host.sheetPresentationController,
              sheet.selectedDetentIdentifier == profileID, !invalidationPending else { return }
        // Avoid re-entering layout while rotating or changing Dynamic Type.
        invalidationPending = true
        DispatchQueue.main.async { [weak self, weak sheet] in
            guard let self else { return }
            self.invalidationPending = false
            guard self.editing, let sheet, sheet.selectedDetentIdentifier == self.profileID else { return }
            sheet.invalidateDetents()
        }
    }

    private func resizeSheet(_ host: BearySettingsViewController, editing active: Bool) {
        guard let sheet = host.sheetPresentationController else { return }
        if active {
            host.view.layoutIfNeeded()
            updateProfileHeight()
        }
        let apply = {
            if active {
                let fit = UISheetPresentationController.Detent.custom(identifier: self.profileID) { [weak self] context in
                    let limit = context.maximumDetentValue
                    guard let height = self?.profileHeight, height > 0 else { return limit }
                    return min(height, limit)
                }
                sheet.detents = [fit]
                sheet.selectedDetentIdentifier = self.profileID
            } else {
                sheet.detents = [.large()]
                sheet.selectedDetentIdentifier = .large
            }
        }
        if UIAccessibility.isReduceMotionEnabled {
            UIView.performWithoutAnimation(apply)
        } else {
            sheet.animateChanges(apply)
        }
    }

    private func setMode(_ active: Bool) {
        guard let host else { return }
        if active {
            savedOffset = host.scrollView.contentOffset
        }
        host.isModalInPresentation = active
        done.accessibilityIdentifier = active ? "profile.localSave" : "settings.identity.done"
        picker.isHidden = !active
        host.scrollView.isHidden = active
        if window != nil && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut]) {
                self.updateIdentityMetrics()
                host.view.layoutIfNeeded()
            }
        } else {
            updateIdentityMetrics()
        }
        underline.isHidden = !active
        edit.isHidden = active
        name.isUserInteractionEnabled = active
        name.isAccessibilityElement = active
        back.isHidden = !active
        updateDone()
        host.failureStateView.accessibilityElementsHidden = active
        host.failureStateView.isUserInteractionEnabled = !active
        host.failureStateView.alpha = active ? 0 : 1
        if window != nil {
            resizeSheet(host, editing: active)
            if !active, let savedOffset {
                host.scrollView.setContentOffset(savedOffset, animated: false)
                self.savedOffset = nil
            }
            let incoming = active ? picker : host.scrollView
            incoming.alpha = 0
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.micro,
                           delay: UIAccessibility.isReduceMotionEnabled ? 0 : 0.105, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
                incoming.alpha = 1
            }
            UIAccessibility.post(notification: .layoutChanged, argument: active ? name : edit)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    @objc func requestBack() {
        guard editing, let host, host.presentedViewController == nil else { return }
        name.resignFirstResponder()
        guard changed else { leave(); return }
        let token = revision
        BearyConfirmSheet.show(from: host, title: NSLocalizedString("editprofile.discard_changes_title", comment: ""), message: nil, actions: [
            .init(title: NSLocalizedString("composer.discard.keep_editing", comment: ""), style: .cancel),
            .init(title: NSLocalizedString("composer.recover.discard", comment: ""), style: .destructive) { [weak self] in
                guard let self, self.revision == token else { return }
                self.leave()
            }
        ])
    }

    @objc private func finish() {
        guard let host, host.presentedViewController == nil, !host.isBeingDismissed else { return }
        guard let commit else { host.closeButtonTapped(); return }
        guard changed, name.markedTextRange == nil else { return }
        guard draft.utf16.count <= 30 || draft == originalName else {
            BearyToast.show(in: host.view, message: NSLocalizedString("editprofile.name_too_long", comment: ""))
            return
        }
        let data = selectedAsset.flatMap { asset -> Data? in
            guard asset != initialAsset, let image = portrait.image else { return nil }
            return BearyWinkfoldAvatars.pickerData(asset, image: image)
        }
        guard (initialAsset == selectedAsset || data != nil), commit(draft, data) else {
            BearyToast.show(in: host.view, message: NSLocalizedString("composer.save_failed_retry", comment: ""))
            return
        }
        leave()
        host.onLocalProfileSaved?()
    }

    private func leave() {
        revision += 1
        packRevision &+= 1
        name.resignFirstResponder()
        valid = nil
        commit = nil
        setMode(false)
        host?.refreshAccountCard()
    }
}


private final class BearySettingsAvatarChoice: UIButton {
    let thumbnail = UIImageView()

    let ring = UIView()
    let check = UILabel()

    func installSelection() {
        thumbnail.clipsToBounds = true
        thumbnail.backgroundColor = .tertiarySystemFill
        ring.layer.borderWidth = 1.5
        check.text = "✓"
        check.font = BearyDynamicType.smallBoldFont()
        check.adjustsFontSizeToFitWidth = true
        check.minimumScaleFactor = 0.4
        check.textAlignment = .center
        check.backgroundColor = BearyColors.ink
        check.textColor = .systemBackground
        check.clipsToBounds = true
        for item in [ring, check] {
            item.isHidden = true
            item.isUserInteractionEnabled = false
            item.isAccessibilityElement = false
            addSubview(item)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        thumbnail.layer.cornerRadius = thumbnail.bounds.height / 2
        ring.frame = thumbnail.frame.insetBy(dx: -3, dy: -3)
        ring.layer.cornerRadius = ring.bounds.height / 2
        ring.layer.borderColor = BearyColors.ink.resolvedColor(with: traitCollection).cgColor
        check.frame = CGRect(x: ring.frame.maxX - 17, y: ring.frame.maxY - 17, width: 17, height: 17)
        check.layer.cornerRadius = check.bounds.height / 2
    }
}
