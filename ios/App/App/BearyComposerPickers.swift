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
final class BearyQuoteSheetViewController: UIViewController, BearySystemSheetSizing, UIAdaptivePresentationControllerDelegate {

    /// 关闭请求：系统手势／点外关掉 sheet 或关闭路径调用，编辑器据此关面板。
    var onRequestClose: (() -> Void)?

    private let headerTitle = UILabel()
    /// 面板滚动区：编辑器把 quotePanel 挂进来，内容高由面板内在高定。
    let panelScrollView = BearyCancellableScrollView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.layer.cornerRadius = BearySheetChrome.topCornerRadius
        view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        view.layer.masksToBounds = true
        buildViews()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 系统手势／点外关掉 sheet 时经 didDismiss 回编辑器收敛（见下）。
        presentationController?.delegate = self
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    /// 按当前容器算内容高，推给系统 sheet 当 detent 高；宽/字号档变化时跟帧补齐。
    /// 通顶：高取容器高 - 安全区顶 - 8（旧通顶口径），系统 sheet 封顶 88% 后
    /// 落到 88% 容器高；面板内容在滚动区内纵向滚动。容器高取窗口高（已呈现时）、
    /// 未呈现／未布局时暂不写、等布局跟进；窗口高与 view 高在呈现前后都大于 88% 封顶，detent 不变，
    /// 不会因用 view.bounds（即 detent 高本身）量高而逐轮收窄。
    /// extraBottomInset 在此不用：高度按顶锚算，不含安全区底边。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        _ = extraBottomInset
        let width = view.bounds.width > 0 ? view.bounds.width : bearyFallbackWidth(for: view)
        // 容器高取窗口高（已呈现时）；未呈现／未布局时暂不写，等布局跟进
        // （旧回退取屏幕高只在进窗前有值，高度只影响 88% 封顶下的 detent）。
        let containerHeight = view.window?.bounds.height ?? view.bounds.height
        guard containerHeight > 0 else { return }
        let height = containerHeight - view.safeAreaInsets.top - 8
        let preferred = CGSize(width: width, height: height)
        if preferredContentSize != preferred {
            preferredContentSize = preferred
            BearySystemSheet.refreshDetentsIfNeeded(for: self)
        }
    }

    /// 系统手势下滑／点外收起关掉 sheet 后回编辑器收敛（卸载面板＋状态复位）；
    /// 编辑器编程式关闭时 quotePanelOpen 已为 false，setQuotePanelOpen(false)
    /// 直接早退，不重复卸载。
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        requestClose()
    }

    private func buildViews() {
        headerTitle.text = "选择引用"
        headerTitle.font = BearyDynamicType.scaledFont(for: UIFont.boldSystemFont(ofSize: 15))
        headerTitle.adjustsFontForContentSizeCategory = true
        headerTitle.textColor = BearyColors.ink

        panelScrollView.backgroundColor = UIColor.clear
        panelScrollView.delaysContentTouches = false

        for v in [headerTitle, panelScrollView] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        view.addSubview(headerTitle)
        view.addSubview(panelScrollView)
        NSLayoutConstraint.activate([
            // 顶部留白与旧抓手区等高（抓手顶 10＋高 4＋标题间距 14）：系统抓手占顶区，标题位置不动；一律不要 ×。
            headerTitle.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySheetChrome.grabberTop + BearySheetChrome.grabberHeight + 14),
            headerTitle.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            headerTitle.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            // 2026-12-06 本地优先收窄：tab 条已删（赞过／收藏 tab 随社交死），
            // 滚动区直接接标题下方，不留 tab 条的 36pt 空位。
            panelScrollView.topAnchor.constraint(equalTo: headerTitle.bottomAnchor, constant: 12),
            panelScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panelScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panelScrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])
    }

    private func requestClose() {
        if let onRequestClose = onRequestClose {
            onRequestClose()
        } else {
            dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }
}
