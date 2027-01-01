// 内联九宫格：设置里选「九宫格」时，多图日记在时间线／卡片／详情里直接以
// 3×3 网格嵌在正文下方，不再走横向图片条。复用九宫格页同款
// BearyProfilePhotoCell（圆角 12、surface2 底、失败格可重试）与
// bearyGridSide 边长公式；点格走调用方已有的看图回调（与九宫格页点格进
// 灯箱同款，失败格点按只重试本格）。
// 单图日记不受影响（调用方只在多图时用本视图）；高度由内部约束自算，
// 调用方只负责显隐，静态行高估算走同款 height(forWidth:count:)。
// 首帧占位高（2026-12-22 UI 审计 UV-10）：configure 时自身宽还没落位
// （详情 bodyStack 首帧）先按估宽写占位高，宽落位后 layoutSubviews
// 只纠正、不从 0 长，整页不纵跳。

import UIKit

final class BearyInlineImageGridView: UIView {

    /// 点格回调：下标、在 window 下的格矩形、当前格已显示的缩略图；
    /// 与图片条 onImageTapped／onTapImages 同款签名，调用方原样转发。
    var onCellTapped: ((Int, CGRect?, UIImage?) -> Void)?

    private var imageKeys: [String] = []
    /// 实况映射（静图 key → 实况视频 key）；格子长按播实况，
    /// 与图片条同口径（2026-12-15 Li 定：实况图上长按只播实况）。
    private var liveVideos: [String: String]?

    private lazy var collectionView: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = BearySpace.sm
        layout.minimumLineSpacing = BearySpace.sm
        layout.sectionInset = .zero
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .clear
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.isScrollEnabled = false
        view.delaysContentTouches = false
        view.delegate = self
        view.dataSource = self
        view.register(BearyProfilePhotoCell.self, forCellWithReuseIdentifier: "BearyProfilePhotoCell")
        return view
    }()

    var onHeightWillChange: (() -> Void)?
    private var heightConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(collectionView)
        let height = heightAnchor.constraint(equalToConstant: 0)
        heightConstraint = height
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
            height,
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateHeight()
    }

    /// 配图（调用方已按图片条同款口径滤过内联图；此处再截断到 9 张，
    /// 与图片条／九宫格页上限一致）。
    func configure(imageKeys: [String], liveVideos: [String: String]? = nil) {
        if imageKeys.isEmpty && self.imageKeys.isEmpty && self.liveVideos == nil { return }
        // reloadData may defer recycling, including a nonempty replacement
        // or a lock change that removes liveVideos but keeps the stills.
        if imageKeys.isEmpty || self.liveVideos != nil {
            for case let cell as BearyProfilePhotoCell in collectionView.subviews {
                if imageKeys.isEmpty { cell.discardPhoto() }
                for case let live as BearyLivePhotoView in cell.livePhotoOverlayHost.subviews {
                    live.clear()
                    live.removeFromSuperview()
                }
            }
        }
        self.imageKeys = Array(imageKeys.prefix(9))
        self.liveVideos = liveVideos
        collectionView.reloadData()
        updateHeight()
    }

    /// 静态行高：与内部约束同一公式，供卡片 estimatedCardHeight 走
    /// （时间线／详情走 Auto Layout，不读这里）。
    static func height(forWidth width: CGFloat, count: Int) -> CGFloat {
        // 网格只渲染前 9 张（图片条／九宫格页同款上限），估算按渲染数算。
        let count = min(max(0, count), 9)
        guard count > 0, width > 0 else { return 0 }
        let rows = (count + 2) / 3
        let side = bearyGridSide(width: width, fallbackWidth: width, horizontalDeduction: BearySpace.sm * 2)
        guard side > 0 else { return 0 }
        return CGFloat(rows) * side + CGFloat(max(0, rows - 1)) * BearySpace.sm
    }

    private func updateHeight() {
        // 空图恒 0（cell 复用清空不残留占位高）。
        guard imageKeys.isEmpty == false else {
            setGridHeight(0)
            return
        }
        let width = bounds.width > 0 ? bounds.width : estimatedWidth()
        guard width > 0 else { return }
        let target = BearyInlineImageGridView.height(forWidth: width, count: imageKeys.count)
        setGridHeight(target)
    }

    private func setGridHeight(_ target: CGFloat) {
        guard let heightConstraint, heightConstraint.constant != target else { return }
        onHeightWillChange?()
        heightConstraint.constant = target
    }

    /// 首帧估宽：沿祖先链找最近有宽者——栈（fill 对齐）宽即网格宽；
    /// 其余按栏宽口径（iPad 栏宽够 600 列居中取 600，否则栏宽减
    /// 左右 16，与详情内容列／时间线内容列同口径）。祖先全无宽时
    /// 用 bearyFallbackWidth 同口径兜底。估值只撑首帧，真宽落位后
    /// layoutSubviews 用真实宽纠正。
    private func estimatedWidth() -> CGFloat {
        var ancestor = superview
        while let view = ancestor {
            if view.bounds.width > 0 {
                // 只认直系父栈（fill 对齐，栈宽即网格宽）；更外层栈宽
                // 是栏宽口径，不能直取。
                if view === superview, view is UIStackView {
                    return view.bounds.width
                }
                return columnWidth(forPaneWidth: view.bounds.width)
            }
            ancestor = view.superview
        }
        return columnWidth(forPaneWidth: bearyFallbackWidth(for: self))
    }

    private func columnWidth(forPaneWidth paneWidth: CGFloat) -> CGFloat {
        if BearyDesktop.shouldCenter(columnWidth: BearyDesktop.columnWidth, inPaneWidth: paneWidth) {
            return BearyDesktop.columnWidth
        }
        return max(0, paneWidth - BearySpace.lg * 2)
    }

    // Only an already-admitted timeline refresh may ask a mounted grid to
    // revisit the exact missing local still. The other slots stay untouched.
    var hasRecoveredPhotoWaiting: Bool {
        !isHidden && window != nil && collectionView.visibleCells.contains {
            ($0 as? BearyProfilePhotoCell)?.hasRecoveredLocalPhotoWaiting == true
        }
    }

    func retryRecoveredNormalPhotos(keys: [String], ownerIsCurrent: @escaping () -> Bool,
                                    eligible: @escaping () -> Bool) {
        guard imageKeys == keys, !isHidden, window != nil, ownerIsCurrent(), eligible() else { return }
        for case let cell as BearyProfilePhotoCell in collectionView.visibleCells {
            guard let path = collectionView.indexPath(for: cell), imageKeys.indices.contains(path.item) else { continue }
            let key = imageKeys[path.item]
            guard cell.configuredImageKey == key else { continue }
            cell.retryRecoveredLocalPhoto(key: key, ownerIsCurrent: { [weak self, weak cell] in
                guard let self, let cell, ownerIsCurrent(),
                      self.imageKeys == keys, self.collectionView.cellForItem(at: path) === cell,
                      cell.configuredImageKey == key else { return false }
                return true
            }, eligible: { [weak self, weak cell] in
                guard let self, let cell, let window = self.window, !self.isHidden,
                      cell.convert(cell.bounds, to: window).intersects(window.bounds),
                      cell.convert(cell.bounds, to: self.collectionView).intersects(self.collectionView.bounds)
                else { return false }
                return eligible()
            })
        }
    }

    /// 灯箱关场回当前格：与图片条 thumbOrigin／imageSlotOrigin 同款语义——
    /// 格在视口内才给矩形与焦点视图，否则 nil、走淡出兜底。
    func origin(at index: Int) -> (frame: CGRect, element: UIView?)? {
        guard index >= 0, index < imageKeys.count else { return nil }
        let path = IndexPath(item: index, section: 0)
        guard let cell = collectionView.cellForItem(at: path) else { return nil }
        let frame = cell.convert(cell.bounds, to: nil)
        let visible = convert(bounds, to: nil)
        guard frame.intersects(visible) else { return nil }
        return (frame: frame, element: cell)
    }
}

extension BearyInlineImageGridView: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        imageKeys.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "BearyProfilePhotoCell", for: indexPath) as? BearyProfilePhotoCell else {
            return UICollectionViewCell()
        }
        cell.configure(imageKey: imageKeys[indexPath.item], index: indexPath.item + 1, total: imageKeys.count)
        // 实况覆盖层：复用格先摘旧覆盖层与旧长按，再按本格实况重挂。
        // 挂 photoImageView 子视图（livePhotoOverlayHost），按压 0.95
        // 缩放时覆盖层与角标同步跟随，不再钉在 contentView 兄弟层。
        for case let live as BearyLivePhotoView in cell.livePhotoOverlayHost.subviews {
            live.clear()
            live.removeFromSuperview()
        }
        for gesture in cell.gestureRecognizers ?? [] where gesture.name == "bearyGridLivePress" {
            cell.removeGestureRecognizer(gesture)
        }
        let key = imageKeys[indexPath.item]
        if let liveKey = liveVideos?[key], !liveKey.isEmpty {
            let overlay = BearyLivePhotoView(contentMode: .aspectFill)
            cell.livePhotoOverlayHost.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.topAnchor.constraint(equalTo: cell.livePhotoOverlayHost.topAnchor),
                overlay.bottomAnchor.constraint(equalTo: cell.livePhotoOverlayHost.bottomAnchor),
                overlay.leadingAnchor.constraint(equalTo: cell.livePhotoOverlayHost.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: cell.livePhotoOverlayHost.trailingAnchor),
            ])
            overlay.configure(staticKey: key, liveKey: liveKey)
            let press = UILongPressGestureRecognizer(target: self, action: #selector(gridLiveLongPressed(_:)))
            press.name = "bearyGridLivePress"
            press.minimumPressDuration = BearyLiveLongPress.minimumPressDuration
            cell.addGestureRecognizer(press)
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let side = bearyGridSide(width: collectionView.bounds.width, fallbackWidth: bounds.width, horizontalDeduction: BearySpace.sm * 2)
        return CGSize(width: side, height: side)
    }

    /// 九宫格实况长按：播实况（松手停/触感/Reduce Motion 不播）；
    /// 多选态不播，点选照常。
    @objc private func gridLiveLongPressed(_ sender: UILongPressGestureRecognizer) {
        guard !BearyBatchSelectController.isAnyActive else { return }
        guard let cell = sender.view as? BearyProfilePhotoCell,
              let overlay = cell.livePhotoOverlayHost.subviews.compactMap({ $0 as? BearyLivePhotoView }).first
        else { return }
        BearyLiveLongPress.handleLongPress(sender, overlay: overlay)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        // 多选态点格只点选；实况长按抬手压制窗内不进灯箱。
        guard !BearyBatchSelectController.isAnyActive else { return }
        if let cell = collectionView.cellForItem(at: indexPath) as? BearyProfilePhotoCell,
           let overlay = cell.livePhotoOverlayHost.subviews.compactMap({ $0 as? BearyLivePhotoView }).first,
           let until = overlay.suppressTapUntil, until > Date() {
            return
        }
        // 失败格点按只重试本格图片，不进灯箱（九宫格页同款）。
        if let photoCell = collectionView.cellForItem(at: indexPath) as? BearyProfilePhotoCell, photoCell.isFailed {
            photoCell.retryLoading()
            return
        }
        guard let cell = collectionView.cellForItem(at: indexPath) else { return }
        let frame = cell.convert(cell.bounds, to: nil)
        let thumbnail = (cell as? BearyProfilePhotoCell)?.displayedThumbnail
        onCellTapped?(indexPath.item, frame, thumbnail)
    }
}
