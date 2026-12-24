import UIKit

// MARK: - 写日记页选择引用（通顶底 sheet）

/// 选择引用底 sheet（2026-11-17 Li 定：内嵌面板改通顶底部弹窗）：
/// 内容仍是编辑器自有的 quotePanel 视图（行渲染／加载／选行逻辑全留在编辑器，
/// 不搬家）；本页只负责呈现。走系统底部 sheet
/// （UISheetPresentationController，见 BearySystemSheet）：通顶高度（系统
/// sheet 封顶 88% 容器高），点外面收起、下滑关闭均走系统，一律不要 ×。
/// 关闭一律走 onRequestClose 回编辑器（编辑器跑 setQuotePanelOpen(false)
/// 做卸载＋状态收敛），本页不直接 dismiss、不碰编辑器状态；系统手势／点外
/// 关掉 sheet 时经 presentationControllerDidDismiss 同样回编辑器收敛。
final class BearyQuoteSheetViewController: UIViewController, BearySystemSheetSizing, UIAdaptivePresentationControllerDelegate, UITextFieldDelegate, UIScrollViewDelegate {

    /// 关闭请求：系统手势／点外关掉 sheet 或关闭路径调用，编辑器据此关面板。
    var onRequestClose: (() -> Void)?
    /// 搜索关键词变化（已 trim、组词中不发）：编辑器据此过滤全部日记，
    /// 空串回最近 50 篇默认列表。
    var onSearchChanged: ((String) -> Void)?
    /// 滚动接近底部：编辑器续渲染下一批搜索结果。
    var onLoadMore: (() -> Void)?
    private var searchDebounceWorkItem: DispatchWorkItem?
    private let searchField = UITextField()
    private var searchHeightConstraint: NSLayoutConstraint?

    private let headerTitle = UILabel()
    /// 面板滚动区：编辑器把 quotePanel 挂进来，内容高由面板内在高定。
    let panelScrollView = BearyCancellableScrollView()

    override func viewDidLoad() {
        super.viewDidLoad()
        BearySheetChrome.applyTopCorners(to: view)
        buildViews()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 系统手势／点外关掉 sheet 时经 didDismiss 回编辑器收敛（见下）。
        presentationController?.delegate = self
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        refreshSearchCapsuleGeometry()
        updatePreferredContentSize()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if isViewLoaded, previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            view.setNeedsLayout()
        }
    }

    private func refreshSearchCapsuleGeometry() {
        guard let searchHeightConstraint, let font = searchField.font else { return }
        // Placeholder is attributed; align its font with the actual scaled field font.
        if let placeholder = searchField.attributedPlaceholder, placeholder.length > 0,
           (placeholder.attribute(.font, at: 0, effectiveRange: nil) as? UIFont) != font {
            let updated = NSMutableAttributedString(attributedString: placeholder)
            updated.addAttribute(.font, value: font, range: NSRange(location: 0, length: updated.length))
            searchField.attributedPlaceholder = updated
        }
        let height = BearySheetSizing.adaptiveRowHeight(
            lineHeights: [font.lineHeight], spacing: 0, verticalInset: BearySpace.sm,
            minimumHeight: BearyInputMetrics.inlineRowHeight)
        if searchHeightConstraint.constant != height {
            searchHeightConstraint.constant = height
            view.setNeedsLayout()
        }
        if searchField.bounds.height > 0 {
            searchField.layer.cornerRadius = searchField.bounds.height / 2
        }
    }

    /// 按当前容器算内容高，推给系统 sheet 当 detent 高；宽/字号档变化时跟帧补齐。
    /// 通顶：高取容器高 - 安全区顶 - 8（旧通顶口径），系统 sheet 封顶 88% 后
    /// 落到 88% 容器高；面板内容在滚动区内纵向滚动。容器高取窗口高（已呈现时）、
    /// 未呈现／未布局时暂不写、等布局跟进；窗口高与 view 高在呈现前后都大于 88% 封顶，detent 不变，
    /// 不会因用 view.bounds（即 detent 高本身）量高而逐轮收窄。
    /// extraBottomInset 在此不用：高度按顶锚算，不含安全区底边。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        // extra 确认不用（收口第 2 项逐个核）：高度按顶锚算
        // （容器高－安全区顶－8），不含安全区底边；协议参保留
        // 给 present() 统一传参，本页不取。
        // 容器高取窗口高（已呈现时）；未呈现／未布局时暂不写，等布局跟进
        // （旧回退取屏幕高只在进窗前有值，高度只影响 88% 封顶下的 detent）。
        let containerHeight = view.window?.bounds.height ?? view.bounds.height
        guard containerHeight > 0 else { return }
        BearySystemSheet.applyPreferredContentSize(
            CGSize(
                width: BearySystemSheet.sheetWidth(for: self),
                height: containerHeight - view.safeAreaInsets.top - BearySpace.sm
            ),
            for: self
        )
    }

    /// 系统手势下滑／点外收起关掉 sheet 后回编辑器收敛（卸载面板＋状态复位）；
    /// 编辑器编程式关闭时 quotePanelOpen 已为 false，setQuotePanelOpen(false)
    /// 直接早退，不重复卸载。
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        requestClose()
    }

    private func buildViews() {
        headerTitle.text = NSLocalizedString("composer.quote_picker_title", comment: "")
        headerTitle.font = BearyDynamicType.secondaryFont()
        headerTitle.adjustsFontForContentSizeCategory = true
        headerTitle.textColor = BearyColors.gray
        headerTitle.textAlignment = .left

        panelScrollView.backgroundColor = UIColor.clear
        panelScrollView.delaysContentTouches = false
        panelScrollView.delegate = self

        // 标题下搜索胶囊（2026-12-20 Li 点头预览）：默认最近 50 篇，
        // 输入搜全部日记，清空回默认。形制照主搜索胶囊，× 走系统清除钮。
        BearySearchField.configure(
            searchField,
            placeholder: NSLocalizedString("composer.quote.search_placeholder", comment: ""),
            pointSize: 16,
            scaling: .scaled,
            delegate: self,
            changeTarget: self,
            changeAction: #selector(searchTextChanged))
        searchField.clearButtonMode = .whileEditing
        searchField.backgroundColor = BearyColors.surface2
        searchField.layer.cornerRadius = BearyInputMetrics.inlineRowHeight / 2
        searchField.layer.masksToBounds = true
        if let icon = BearyIconImages.image(named: "icon_search", pointSize: 16) {
            let iconWrap = UIView(frame: CGRect(x: 0, y: 0, width: 40, height: 20))
            let iconView = UIImageView(image: icon)
            iconView.tintColor = BearyColors.gray
            iconView.contentMode = .scaleAspectFit
            iconView.frame = CGRect(x: 14, y: 2, width: 16, height: 16)
            iconWrap.addSubview(iconView)
            searchField.leftView = iconWrap
            searchField.leftViewMode = .always
        }

        for v in [headerTitle, searchField, panelScrollView] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        view.addSubview(headerTitle)
        view.addSubview(searchField)
        view.addSubview(panelScrollView)
        let searchHeight = searchField.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyInputMetrics.inlineRowHeight)
        searchHeightConstraint = searchHeight
        NSLayoutConstraint.activate([
            // 顶部留白与旧抓手区等高（抓手顶 10＋高 4＋标题间距 14）：系统抓手占顶区，标题位置不动；一律不要 ×。
            headerTitle.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySheetChrome.grabberTop + BearySheetChrome.grabberHeight + 14),
            headerTitle.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            headerTitle.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            searchField.topAnchor.constraint(equalTo: headerTitle.bottomAnchor, constant: 12),
            searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            searchHeight,
            panelScrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 4),
            panelScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panelScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panelScrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])
        refreshSearchCapsuleGeometry()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    @objc private func searchTextChanged() {
        // 组词中不发中间态，提交后 editingChanged 再触发。
        guard searchField.markedTextRange == nil else { return }
        let query = (searchField.text ?? "").trimmed
        // 防抖 200ms：每键全量过滤＋渲染 50 行太重（07 一般 6）；
        // 清空立即回默认列表，不等防抖。
        searchDebounceWorkItem?.cancel()
        if query.isEmpty {
            onSearchChanged?(query)
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.onSearchChanged?(query) }
        searchDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let nearBottom = scrollView.contentOffset.y + scrollView.bounds.height
            > scrollView.contentSize.height - 600
        if nearBottom { onLoadMore?() }
    }

    private func requestClose() {
        if let onRequestClose = onRequestClose {
            onRequestClose()
        } else {
            dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }
}
