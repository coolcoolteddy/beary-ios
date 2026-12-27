import UIKit
import MapKit
import CoreLocation

// O-2 拆分：日记列表底部弹窗（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

/// 日记列表底部弹窗（2026-12-01 地图改版）：只承载地图页现成的
/// tableView 与 statusStackView，数据源／代理仍是地图页（BearyDiaryMapViewController），
/// 选中／重试逻辑一字不动。走 BearySystemSheet：单 custom detent＝内容高、
/// 封顶 88% 容器高、圆角 38pt、抓手下滑／点外收起、无叉叉。
/// 布局：状态行顶 6、左右 16；列表在其下 8、左右贴边、底贴 sheet 底。
/// 内容高变化后由地图页调 refreshListSheetSizing 重算 detent。
final class DiaryMapListSheetViewController: UIViewController, BearySystemSheetSizing {
    private let tableView: UITableView
    private let statusStackView: UIStackView
    private var sheetConstraints: [NSLayoutConstraint] = []
    /// sheet 被收起时的回调（下滑／点外／dismiss）：地图页据此把
    /// 地图上的「日记列表」入口钮重新显出来。
    var onDismiss: (() -> Void)?

    init(tableView: UITableView, statusStackView: UIStackView) {
        self.tableView = tableView
        self.statusStackView = statusStackView
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyReviewPaper.page
        attachContentViews()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // The shared presenter has installed its default by now. Match our reading surface.
        view.backgroundColor = BearyReviewPaper.page
        // 同一 sheet 实例可多次 present：上次 dismiss 时两个视图已交回，
        // viewDidLoad 不重跑，在这里按需重新挂载。
        if tableView.superview == nil {
            attachContentViews()
        }
    }

    /// 把地图页的两个现成视图挂进 sheet 并布好约束（每次挂载新建约束，
    /// 旧约束随上次 dismiss 一并撤掉，不复用）。
    private func attachContentViews() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.separatorStyle = .none
        // 底距由量高公式与 contentInset.bottom 一处管（见
        // updatePreferredContentSize）：automatic 会再把有效底安全区
        // 16 叠进 adjustedContentInset，滚到底多一份空白。
        tableView.contentInsetAdjustmentBehavior = .never
        statusStackView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusStackView)
        view.addSubview(tableView)
        let equalWidth = tableView.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor)
        equalWidth.priority = .defaultHigh
        sheetConstraints = [
            // unslop 26：快照 sheet 同款——状态行顶留抓手避让（顶距＝列表顶留白 6
            // ＋抓手高 4＋16），抓手不再压在状态行文字中间。
            statusStackView.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySheetChrome.listTopPadding + BearySheetChrome.grabberHeight + BearySpace.lg),
            statusStackView.leadingAnchor.constraint(equalTo: tableView.leadingAnchor, constant: BearySpace.lg),
            statusStackView.trailingAnchor.constraint(equalTo: tableView.trailingAnchor, constant: -BearySpace.lg),
            tableView.topAnchor.constraint(equalTo: statusStackView.bottomAnchor, constant: BearySpace.sm),
            tableView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            tableView.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor),
            tableView.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth),
            equalWidth,
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ]
        NSLayoutConstraint.activate(sheetConstraints)
        updatePreferredContentSize(extraBottomInset: 0)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 首帧后才有真实 contentSize：高度变了就同步一次 detent。
        // extra 只认 present 进场前传的那份（见量高公式），布局轮次
        // 传 0、读真实安全区封顶，不把安全区再当 extra 叠一份。
        updatePreferredContentSize(extraBottomInset: 0)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // sheet 被收起：把两个视图交回地图页（它仍是数据源／代理，
        // 下次弹出再由本 sheet 重新承载；视图不留野父视图）。
        if isBeingDismissed || isMovingFromParent {
            NSLayoutConstraint.deactivate(sheetConstraints)
            sheetConstraints = []
            tableView.removeFromSuperview()
            statusStackView.removeFromSuperview()
            onDismiss?()
        }
    }

    /// 内容高＝顶留白（含抓手避让 6＋4＋16）＋状态行高＋8 间距＋列表内容高
    /// ＋底边距＋底安全区（只计一次封顶，见
    /// BearySystemSheet.bottomSafeAreaInset；BearySystemSheet 单
    /// detent 取 preferredContentSize 高，封顶 88% 容器高）。
    /// 底边距分两档：无结束标记时 listBottomPadding 8＋安全区 16
    /// ＝末项卡下 24；结束标记在位时其波浪线底距脚部底已有 16，
    /// 外部底距归零（量高公式仍加安全区 16，故 bottomPadding 传
    /// 顶留白合计减 16 抵掉），波浪线到 sheet 底正好 16，与左右
    /// 边距同档，不再叠 24 成 40（2026-12-22 地图真机底空过大）。
    /// 滚动到底的留白走 contentInset.bottom 同档，短/长列表一致。
    func updatePreferredContentSize(extraBottomInset: CGFloat) {
        // 空态表尾宽跟表宽走（旋转／分屏后不留旧宽裁内容）：空态
        // 表尾高 220 与分页脚部区分，只校它的宽。
        if let footer = tableView.tableFooterView, footer.frame.height == 220,
           tableView.bounds.width > 0, footer.frame.width != tableView.bounds.width {
            footer.frame.size.width = tableView.bounds.width
            tableView.tableFooterView = footer
        }
        tableView.layoutIfNeeded()
        // 空态在表尾滚动层（高 220），contentSize 已含它，sheet
        // 量高不再特判撑高。
        let listHeight = tableView.contentSize.height
        // 状态行按实际可用宽（左右各 BearySpace.lg）拟合：compressedSize
        // 不传宽，文案换行时量出的高与实际排版对不上。
        let column = tableView.bounds.width > 0 ? tableView.bounds.width : min(view.bounds.width, BearyDesktop.columnWidth)
        let statusWidth = max(0, column - BearySpace.lg * 2)
        let statusHeight = statusWidth > 0
            ? statusStackView.systemLayoutSizeFitting(
                CGSize(width: statusWidth, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
            : statusStackView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height
        let hasEndFooter = (tableView.tableFooterView as? BearyLoadMoreFooterView)?.state == .end
        // 滚到底留白与量高底距同档：结束标记在位 0（波浪线内距
        // 16 已够），其余 24（底距 8＋安全区 16）。
        let scrollBottomInset: CGFloat = hasEndFooter
            ? 0
            : BearySheetChrome.listBottomPadding + BearySystemSheet.floatingBottomSafeArea
        if tableView.contentInset.bottom != scrollBottomInset {
            tableView.contentInset.bottom = scrollBottomInset
        }
        let newSize = BearySystemSheet.composedContentSize(
            for: self,
            fittingHeights: [statusHeight + listHeight],
            bottomPadding: BearySheetChrome.listTopPadding + BearySheetChrome.grabberHeight + BearySpace.lg
                + BearySpace.sm
                + (hasEndFooter
                    ? -BearySystemSheet.floatingBottomSafeArea
                    : BearySheetChrome.listBottomPadding),
            extraBottomInset: extraBottomInset
        )
        // r7 test26：只在尺寸真变时写 preferredContentSize——viewDidLayoutSubviews
        // 每轮布局都调本方法，无条件写回会让 custom detent 反复重算、sheet 反复
        // 布局，主线程转圈、截图查询 30s 超时（r7 实证：快照请求挂住 30 秒）。
        // 尺寸不变时不碰，断掉布局↔detent 反馈环；0.5pt 容差防浮点噪声抖动。
        if abs(newSize.height - preferredContentSize.height) > 0.5 || newSize.width != preferredContentSize.width {
            preferredContentSize = newSize
            // 布局驱动的尺寸变化（首帧 contentSize 落定、状态行换行）也要
            // 刷新 detent，只赋值不刷新 sheet 高度不会跟；尺寸不变时不进
            // 这里，布局与 detent 的反馈环仍断着。
            BearySystemSheet.refreshDetentsIfNeeded(for: self)
        }
    }
}
