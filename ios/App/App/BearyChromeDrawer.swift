import UIKit

// O-2 拆分：时间线左滑抽屉（自 SceneDelegate.swift 纯搬移，零行为变化）

extension BearyChromeViewController {

    /// 装抽屉 child VC 并挂左边缘手势（buildChrome 末尾调一次）。
    /// 视图挂 Chrome 最前（见 bringChromeToFront）；关着时视图 hidden，不挡触摸。
    func installTimelineDrawerIfNeeded() {
        guard timelineDrawerVC == nil else { return }
        let drawer = BearyTimelineDrawerViewController()
        addChild(drawer)
        drawer.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(drawer.view)
        NSLayoutConstraint.activate([
            drawer.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            drawer.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            drawer.view.topAnchor.constraint(equalTo: view.topAnchor),
            drawer.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        drawer.didMove(toParent: self)
        drawer.onOpenStateChanged = { [weak self] _ in self?.updateTabSelection() }
        drawer.onOpenTrash = { [weak self] in self?.presentTrash() }
        drawer.onOpenCollections = { [weak self] in self?.presentCollections() }
        drawer.onOpenFavorites = { [weak self] in self?.presentFavorites() }
        drawer.onOpenArchived = { [weak self] in self?.presentArchived() }
        drawer.onOpenDrafts = { [weak self] in self?.presentDraftBoxFromChrome() }
        drawer.onOpenSettings = { [weak self] in self?.presentSettings() }
        timelineDrawerVC = drawer
        let edgePan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleDrawerEdgePan(_:)))
        edgePan.edges = .left
        edgePan.delegate = self
        view.addGestureRecognizer(edgePan)
        drawerEdgePan = edgePan
        updateTabSelection()
    }

    /// 顶栏菜单钮：开／关抽屉（只在时间线页显示，见 updateTabSelection）。
    @objc func didTapDrawerMenu() {
        guard let drawer = timelineDrawerVC else { return }
        if drawer.isOpen {
            drawer.close(animated: true)
        } else {
            drawer.open(animated: true)
        }
    }

    /// 左边缘右滑开抽屉（只认左缘起手：edges = .left，手指从屏外起步才触发，
    /// 卡片右滑与日历手势都在屏内起手、不抢；同时 edgeDismiss 的 present 手势
    /// 只在 modal 里起手，两边不同时生效）。打开中途：模态页已开时
    /// drawerEdgePan 仍在，但 present 覆写已在开页前收抽屉，抽屉此刻是关的；
    /// modal 盖在上面时手指碰不到 Chrome 的左缘，手势实收不到事件。
    /// 另有两层兜底：手势 delegate 只放行时间线页；打开后 open() 仍会把
    /// 未 present 完的流程挡在抽屉后面（抽屉视图在最前）。
    @objc func handleDrawerEdgePan(_ pan: UIScreenEdgePanGestureRecognizer) {
        guard let drawer = timelineDrawerVC else { return }
        switch pan.state {
        case .began:
            drawer.beginInteractiveOpen()
        case .changed:
            drawer.updateInteractiveOpen(translationX: pan.translation(in: view).x)
        case .ended, .cancelled, .failed:
            drawer.finishInteractiveOpen(velocity: pan.velocity(in: view).x)
        default:
            break
        }
    }
}
