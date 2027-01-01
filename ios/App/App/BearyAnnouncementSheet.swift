import UIKit

// ===== App 公告底 sheet（2026-11-08）=====
// 走系统底部 sheet（UISheetPresentationController，见 BearySystemSheet）。
// 内容就是 admin 里写的那段原文，不自动拼 Release 说明。无 action 时单“知道了”按钮；
// 有合法 action（更新/FAQ/反馈/外链）时两行进分组卡：action 在上、“知道了”在下（柔性更新同款）。
// 滚动结构照抄 BearyInputSheet：标题＋正文走 UIScrollView＋内容容器，
// “知道了”按钮组固定在底部；内容短时 sheet 高跟内容走，内容长时容器按 0.88
// 封顶、正文在滚动区内纵向滚动、按钮组贴底不动。
// 字号走规范语义入口：标题 sheet 档 15 bold（smallActionFont），
// 正文 15 regular（secondaryFont）；按钮走 BearyButton 工厂（常规 16 semibold）。
// 部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

enum BearyAnnouncementSheet {

    /// 从 presenter 弹出公告底 sheet（presenter 即 chrome 容器）。
    /// 返回是否真的发起了 present，供中心决定要不要记已展示（B18）。
    @discardableResult
    static func show(from presenter: UIViewController, announcement: BearyAnnouncement) -> Bool {
        let sheet = BearyAnnouncementSheetViewController(announcement: announcement)
        return BearySystemSheet.present(sheet, from: presenter)
    }
}

final class BearyAnnouncementSheetViewController: UIViewController, BearySystemSheetSizing {

    private let announcement: BearyAnnouncement

    private let heightCache = BearySystemSheet.HeightCache()
    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()
    private let titleLabel = UILabel()
    private let bodyLabel = UILabel()
    private let buttonStack = UIStackView()

    init(announcement: BearyAnnouncement) {
        self.announcement = announcement
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        // 内容区滚动容器：标题→正文挂内容容器内纵向滚动，
        // 按钮组留在 view 上固定底部（BearyInputSheet 同款）。
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = announcement.title.nonBlank
        titleLabel.isHidden = announcement.title.nonBlank == nil
        // 公告标题是内容本身，保留 15 semibold 墨色小标题（去大标题例外）。
        BearySheetChrome.configureConsequenceTitle(titleLabel)
        titleLabel.numberOfLines = 0
        scrollContentView.addSubview(titleLabel)

        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.text = announcement.content.nonBlank
        bodyLabel.isHidden = announcement.content.nonBlank == nil
        bodyLabel.font = BearyDynamicType.secondaryFont()
        bodyLabel.adjustsFontForContentSizeCategory = true
        bodyLabel.textColor = BearyColors.gray
        bodyLabel.numberOfLines = 0
        scrollContentView.addSubview(bodyLabel)

        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .vertical
        buttonStack.spacing = BearySpace.sm
        if announcement.validAction != nil {
            // 有 action：两行操作进一张分组卡（2026-11-30 Li 定，柔性更新同款），
            // action 在上、「知道了」垫底；字色都走 ink。
            let card = BearySheetCardView()
            card.backgroundColor = BearyColors.sheetCard
            let actionRow = BearySheetCardView.makeActionRow(title: actionTitle(), textColor: BearyColors.ink, isSelected: false, isEnabled: true)
            actionRow.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
            actionRow.bearyAddPressFeedback()
            card.addRow(actionRow)
            let closeRow = BearySheetCardView.makeActionRow(title: NSLocalizedString("common.got_it", comment: ""), textColor: BearyColors.ink, isSelected: false, isEnabled: true)
            closeRow.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
            closeRow.bearyAddPressFeedback()
            card.addRow(closeRow)
            actionRow.setContentHuggingPriority(UILayoutPriority(rawValue: 960), for: .vertical)
            closeRow.setContentHuggingPriority(UILayoutPriority(rawValue: 960), for: .vertical)
            let equalHeight = actionRow.heightAnchor.constraint(equalTo: closeRow.heightAnchor)
            equalHeight.priority = UILayoutPriority(rawValue: 990)
            equalHeight.isActive = true
            buttonStack.addArrangedSubview(card)
        } else {
            // 单个「知道了」是底部单独主按钮（sheetPrimary），
            // 不进卡（2026-11-30 Li 定分组口径）。
            let button = BearyButton.sheetPrimary()
            button.translatesAutoresizingMaskIntoConstraints = false
            button.setTitle(NSLocalizedString("common.got_it", comment: ""), for: .normal)
            button.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
            button.bearyAddPressFeedback()
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySettingsActionSizing.single).isActive = true
            buttonStack.addArrangedSubview(button)
        }
        let actionScroll = BearySettingsActionSizing.scrollableActions(buttonStack, in: view)
        BearySettingsActionSizing.preferVisibleHeader(scrollView)

        // 滚动区底边贴按钮组顶边（999：容器封顶后 sheet 帧被压短时先断这条，
        // 按钮组仍贴底可见，滚动区塌到 0 高，不动按钮高）。
        let scrollBottom = scrollView.bottomAnchor.constraint(equalTo: actionScroll.topAnchor)
        scrollBottom.priority = UILayoutPriority(rawValue: 999)
        SheetScrollPin.pin(scrollView: scrollView, contentView: scrollContentView, in: view, bottom: scrollBottom)
        NSLayoutConstraint.activate([
            BearySheetChrome.titleTop(titleLabel, in: scrollContentView, illustration: .notice),
            titleLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),

            bodyLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            bodyLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
            bodyLabel.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            bodyLabel.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor, constant: -16),

            actionScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            actionScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            actionScroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高；宽/字号档变化时跟帧补齐。
    /// extraBottomInset 只在进场前（未进窗口、安全区为 0）用调用方的安全区补齐。
    /// 滚动区无固有高，整体系 fitting 算不出高：改为滚动内容高（已含内容底
    /// 16 留白）＋按钮组高＋底边 8＋安全区底边分别相加；与改前总高一致，
    /// 封顶 0.88 仍由容器做，超高时正文在滚动区内纵向滚动、按钮组贴底不动。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        BearySystemSheet.applyCachedFittingContentSize(
            for: self, cache: heightCache, contentKey: UIFont.preferredFont(forTextStyle: .body).pointSize,
            segments: [BearySystemSheet.FittingSegment(scrollContentView),
                       BearySystemSheet.FittingSegment(buttonStack, widthInset: 32)],
            bottomPadding: BearySystemSheet.contentBottomPadding,
            extraBottomInset: extraBottomInset
        )
    }

    @objc private func closeTapped() {
        dismiss(animated: BearyMotion.animated(true))
    }

    /// action 按钮文案：服务端 action_label 优先，缺失走默认文案（xcstrings）。
    private func actionTitle() -> String {
        if let label = announcement.actionLabel?.trimmed,
           !label.isEmpty {
            return label
        }
        switch announcement.validAction {
        case "update":
            return NSLocalizedString("force_update.update_now", comment: "")
        case "faq":
            return NSLocalizedString("settings.faq.title", comment: "")
        case "feedback":
            return NSLocalizedString("feedback.title", comment: "")
        default:
            return NSLocalizedString("announcement.action.open_link", comment: "")
        }
    }

    @objc private func actionTapped() {
        guard let action = announcement.validAction else { return }
        switch action {
        case "update":
            // action_url 可覆盖，缺失/非法回落已存的更新链接（openUpdateURL 内兜底）。
            BearyForceUpdateCenter.openUpdateURL(announcement.actionUrl ?? BearyForceUpdateCenter.shared.storedUpdateURL)
            dismiss(animated: BearyMotion.animated(true))
        case "link":
            if let raw = announcement.actionUrl,
               let url = BearyForceUpdateCenter.validatedUpdateURL(raw) {
                UIApplication.shared.open(url)
            }
            dismiss(animated: BearyMotion.animated(true))
        case "faq", "feedback":
            // 先关公告再从原 presenter 打开子页，不叠 modal；
            // 呈现口径照设置页：全屏＋左缘右滑返回（UI133 N42，
            // 此前只有 fadeRise／裸 present，无边缘返回）。
            let presenter = presentingViewController
            dismiss(animated: BearyMotion.animated(true)) {
                guard let presenter = presenter else { return }
                if action == "faq" {
                    let vc = BearyFAQViewController()
                    bearyAttachFullscreenEdgeDismiss(to: vc)
                    presenter.present(vc, animated: BearyMotion.animated(true))
                } else {
                    let vc = BearyFeedbackViewController()
                    bearyAttachFullscreenEdgeDismiss(to: vc) { edgeDismiss in
                        // 与设置路同守卫：有内容时拒绝滑走，走关闭钮确认。
                        edgeDismiss.shouldAllowInteractiveDismiss = { [weak vc] in
                            guard let vc = vc else { return true }
                            guard vc.guardZipInFlightForExit() else { return false }
                            return !vc.hasFeedbackContent
                        }
                    }
                    presenter.present(vc, animated: BearyMotion.animated(true))
                }
            }
        default:
            break
        }
    }
}
