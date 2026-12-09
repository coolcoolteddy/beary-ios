import UIKit

// O-2 拆分：照片墙脚部／灯箱／地图／登录／齿轮（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {

    /// 日记是否滑到底（内容底 ≤ 视口底，留 8pt 容差）：到底时下箭头出现。

    /// 抽屉位移落位：日记层平移；吸顶按打开进度淡出
    /// （收起时不动，收起完成回调里由滚动回调重算）。

    // ===== 模块区底部开口（2026-11-30 Li 定）=====
    /// 批 C 照片区：标题“照片”+ 右上角“更多照片 ›”（官方 icon_chevron_right），
    /// 下方 3 列 × 2 行 6 张墙（圆角 12、间距 8、边距 20，与预览同几何）。
    /// 无图时回 nil——整区不出现，不留空标题。墙点按直进大图灯箱（见
    /// presentPhotosLightbox），“更多照片”进全量照片页。
    func makePhotosFooterView() -> UIView? {
        let wall = photosWallItems
        guard !wall.isEmpty else {
            cachedPhotosFooterView = nil
            cachedPhotosFooterSignature = nil
            return nil
        }
        let footerWidth = headerWidthValue > 0 ? headerWidthValue : moduleScrollView.bounds.width
        guard footerWidth > 0 else { return cachedPhotosFooterView }
        let totalCount = photoWallPhotosValue.count
        // 112：签名须含字号档，否则字号变化后 refreshFooter() 仍命中旧缓存、
        // 旧拟合高度原样返回；宽度保持在末尾，列宽后缀守卫（viewDidLayoutSubviews）口径不动。
        let signature = wall.map { $0.imageKey }.joined(separator: ",") + "|n\(totalCount)|c\(traitCollection.preferredContentSizeCategory.rawValue)|w\(Int(footerWidth))"
        if let cachedView = cachedPhotosFooterView, cachedPhotosFooterSignature == signature {
            return cachedView
        }
        let container = UIView()
        container.backgroundColor = BearyColors.bg
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.titleBoldFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.text = "照片"
        let moreButton = BearyHit44Button(type: .custom)
        moreButton.translatesAutoresizingMaskIntoConstraints = false
        moreButton.setTitle("更多", for: .normal)
        moreButton.setTitleColor(BearyColors.gray, for: .normal)
        moreButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        moreButton.titleLabel?.adjustsFontForContentSizeCategory = true
        moreButton.setImage(BearyIconImages.image(named: "icon_chevron_right", pointSize: 14), for: .normal)
        moreButton.tintColor = BearyColors.gray
        moreButton.semanticContentAttribute = .forceRightToLeft
        moreButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 2) // beary-lint: allow
        moreButton.addTarget(self, action: #selector(morePhotosButtonTapped), for: .touchUpInside)
        moreButton.bearyAddPressFeedback()
        // 展示审计 G2-07：照片总数 ≤6 时墙已展示全部，「更多」钮隐藏
        //（点进全量页看到的与墙上完全一致）；超过 6 张才显示。
        moreButton.isHidden = totalCount <= 6
        container.addSubview(titleLabel)
        container.addSubview(moreButton)
        // 40 + 16 = 56：左右各 20 边距＋两道 8 间距；footerWidth 已回退且守卫 > 0，备用宽不触发。
        let cellSide = bearyGridSide(width: footerWidth, fallbackWidth: moduleScrollView.bounds.width, horizontalDeduction: 40 + 16)
        var gridRows: [UIStackView] = []
        for rowIndex in 0..<2 {
            let rowStack = UIStackView()
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            rowStack.axis = .horizontal
            rowStack.spacing = BearySpace.sm
            // 不用 fillEqually：墙不足 6 张时末行隐藏格会被拉伸成整行宽；
            // .fill + 每格固定宽，末行缺格处自然留空、左对齐。
            rowStack.distribution = .fill
            for colIndex in 0..<3 {
                let photoIndex = rowIndex * 3 + colIndex
                let photoButton = UIButton(type: .custom)
                photoButton.translatesAutoresizingMaskIntoConstraints = false
                photoButton.backgroundColor = BearyColors.surface2
                photoButton.layer.cornerRadius = BearyCorners.single
                photoButton.clipsToBounds = true
                photoButton.imageView?.contentMode = .scaleAspectFill
                photoButton.imageView?.clipsToBounds = true
                photoButton.tag = photoIndex
                // 第三轮第 7 项：失败格文案字号（成功格标题恒为空，不受影响）。
                photoButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
                photoButton.titleLabel?.adjustsFontForContentSizeCategory = true
                photoButton.setTitleColor(BearyColors.gray, for: .normal)
                photoButton.addTarget(self, action: #selector(photosWallButtonTapped(_:)), for: .touchUpInside)
                // 个人页照片墙：长按不给按压效果、不变暗。长按即按住不放的
                // touchDown，与点按走同一条按压路径（bearyAddPressFeedback 的
                // touchDown 缩 .84 + 系统 highlighted 压暗），无法只在长按时
                // 单独关掉；故墙上照片钮不挂按压反馈，只关掉系统高亮压暗。
                // 点按进灯箱的 touchUpInside 不动。（2026-11-19 震动精简：
                // 点按轻震去掉）
                photoButton.adjustsImageWhenHighlighted = false
                if photoIndex < wall.count {
                    let imageKey = wall[photoIndex].imageKey
                    if let url = BearyImageURLs.imageURL(key: imageKey, thumb: true) {
                        // 缓存优先：同桶内存／磁盘里已有最新缩略图时先同步画出，
                        // 仍走下面异步加载做后台刷新。
                        if let cached = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: cellSide * UIScreen.main.scale) {
                            photoButton.setImage(cached, for: .normal)
                            photoButton.setTitle(nil, for: .normal)
                            photosWallFailedKeys.remove(imageKey)
                        }
                        // 第三轮第 7 项：加载失败不再只剩底色——格内显“重试”文案，
                        // 点按只重拉该格（见 photosWallButtonTapped 失败分支）。
                        BearyImageLoader.shared.load(url: url, downsampleToWidth: cellSide * UIScreen.main.scale) { [weak self, weak photoButton] imageValue in
                            if let imageValue = imageValue {
                                photoButton?.setImage(imageValue, for: .normal)
                                photoButton?.setTitle(nil, for: .normal)
                                self?.photosWallFailedKeys.remove(imageKey)
                            } else if photoButton?.image(for: .normal) == nil {
                                // 刷新失败只在无图时亮重试：已画出缓存图的不再
                                // 被一次刷新失败打回重试态（取消不回调，见 load）。
                                photoButton?.setTitle("重试", for: .normal)
                                self?.photosWallFailedKeys.insert(imageKey)
                            }
                        }
                    }
                } else {
                    photoButton.isHidden = true
                }
                NSLayoutConstraint.activate([
                    photoButton.widthAnchor.constraint(equalToConstant: cellSide),
                    photoButton.heightAnchor.constraint(equalToConstant: cellSide),
                ])
                rowStack.addArrangedSubview(photoButton)
            }
            gridRows.append(rowStack)
            container.addSubview(rowStack)
        }
        var constraints: [NSLayoutConstraint] = [
            titleLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 24),
            titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            moreButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            moreButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            gridRows[0].topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            gridRows[0].leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
        ]
        if wall.count > 3 {
            constraints += [
                gridRows[1].topAnchor.constraint(equalTo: gridRows[0].bottomAnchor, constant: 8),
                gridRows[1].leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
                gridRows[1].bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
            ]
        } else {
            // 第 6 轮第 5 项：1～3 张时第二行无可见照片，整行收起、行间间距归零，
            // 第一行底直接贴容器底 −8，不留 8 + 8 = 16pt 空白；4～6 张时原样。
            gridRows[1].isHidden = true
            constraints += [
                gridRows[1].topAnchor.constraint(equalTo: gridRows[0].bottomAnchor, constant: 0),
                gridRows[1].leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
                gridRows[0].bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
            ]
        }
        NSLayoutConstraint.activate(constraints)
        container.frame = CGRect(x: 0, y: 0, width: footerWidth, height: 0)
        let fitted = container.systemLayoutSizeFitting(
            CGSize(width: footerWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        container.frame = CGRect(x: 0, y: 0, width: footerWidth, height: fitted.height)
        cachedPhotosFooterView = container
        cachedPhotosFooterSignature = signature
        return container
    }


    @objc func morePhotosButtonTapped() {
        guard presentedViewController == nil else { return }
        let photosVC = BearyProfilePhotosViewController(
            authorIdValue: viewerUserIdValue,
            isOwnProfileValue: isOwnProfile,
            initialEntries: BearyProfileViewController.sortedDisplayableDiaryEntries(from: photoWallSourceEntries, isOwnProfile: isOwnProfile, isMutualFriend: isMutualFriend),
            diaryHasMoreValue: !modulesCorpusComplete,
            onOpenEntryValue: { [weak self] entryValue in
                if let openFromPhotos = self?.onOpenEntryFromPhotos {
                    openFromPhotos(entryValue)
                } else {
                    self?.onOpenEntry?(entryValue)
                }
            },
            isMutualFriendValue: isMutualFriend,
            isMutualFriendProvider: { [weak self] in self?.isMutualFriend ?? false }
        )
        photosVC.modalPresentationStyle = .fullScreen
        presentedPhotosVC = photosVC
        // r17-C6：返回本页时按日记 ID 重算照片索引（删图/换图后不再显示已删的图）。
        photosVC.onRefreshEntries = { [weak self] in
            guard let self = self else { return (entries: [], hasMore: false) }
            return (
                entries: BearyProfileViewController.sortedDisplayableDiaryEntries(from: self.photoWallSourceEntries, isOwnProfile: self.isOwnProfile, isMutualFriend: self.isMutualFriend),
                hasMore: !self.modulesCorpusComplete
            )
        }
        // 全站返回手势补齐：照片页此前只有返回钮、没有左边缘右滑；改走 EdgeDismiss。
        let photosEdgeDismiss = BearyEdgeDismissController()
        photosEdgeDismiss.attach(to: photosVC)
        photosVC.transitioningDelegate = photosEdgeDismiss
        self.profileSubpageEdgeDismiss = photosEdgeDismiss
        present(photosVC, animated: BearyMotion.animated(true), completion: nil)
    }

    @objc func photosWallButtonTapped(_ sender: UIButton) {
        // 第三轮第 7 项：失败格点按 = 只重拉该格，不进灯箱；在途格（未失败）
        // 仍走灯箱（灯箱用条目源，不依赖缩略图是否到）。
        let wall = photosWallItems
        if sender.tag < wall.count {
            let imageKey = wall[sender.tag].imageKey
            if photosWallFailedKeys.contains(imageKey),
               let url = BearyImageURLs.imageURL(key: imageKey, thumb: true) {
                let side = sender.bounds.width > 0 ? sender.bounds.width : 100
                // 缓存优先：同桶内存／磁盘里已有最新缩略图时先同步画出，
                // 仍走下面异步加载做后台刷新。
                if let cached = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: side * UIScreen.main.scale) {
                    sender.setImage(cached, for: .normal)
                    sender.setTitle(nil, for: .normal)
                    photosWallFailedKeys.remove(imageKey)
                }
                BearyImageLoader.shared.load(url: url, downsampleToWidth: side * UIScreen.main.scale) { [weak self, weak sender] imageValue in
                    if let imageValue = imageValue {
                        sender?.setImage(imageValue, for: .normal)
                        sender?.setTitle(nil, for: .normal)
                        self?.photosWallFailedKeys.remove(imageKey)
                    } else if sender?.image(for: .normal) == nil {
                        // 刷新失败只在无图时亮重试：已画出缓存图的不再
                        // 被一次刷新失败打回重试态（取消不回调，见 load）。
                        sender?.setTitle("重试", for: .normal)
                    }
                }
                return
            }
        }
        presentPhotosLightbox(startIndex: sender.tag, originFrame: sender.convert(sender.bounds, to: nil), thumbnail: sender.currentImage)
    }

    /// 批 C：照片墙点按直进大图灯箱（全量照片、左右滑动；灯箱内“查看日记”进详情）。
    func presentPhotosLightbox(startIndex: Int, originFrame: CGRect? = nil, thumbnail: UIImage? = nil) {
        let allPhotos = photoWallPhotosValue
        guard !allPhotos.isEmpty, startIndex >= 0, startIndex < allPhotos.count else { return }
        guard presentedViewController == nil else { return }

        var wallLiveVideos: [String: String] = [:]
        for photo in allPhotos {
            if let liveKey = photo.entry.liveVideos?[photo.imageKey] {
                wallLiveVideos[photo.imageKey] = liveKey
            }
        }
        presentImageViewer(imageKeys: allPhotos.map { $0.imageKey }, liveVideos: wallLiveVideos.isEmpty ? nil : wallLiveVideos, startIndex: startIndex, thumbnail: thumbnail, originFrame: originFrame) { [weak self] viewer in
            // 展示审计 G7-07：关场回当前照片——凭 imageKey 在实时墙里定位（后台回包重排后下标会串到别篇）；
            // 只墙上前 6 张有格，格在缓存脚部里才给矩形与焦点视图，否则返回 nil、走淡出兜底。
            // 「更多」钮是 BearyHit44Button、与照片格同级且默认 tag 0，须按类排除，免得撞上第 0 张。
            viewer.dismissOriginKeyProvider = { [weak self] _, imageKey in
                guard let self = self,
                      let flatIndex = self.photoWallPhotosValue.firstIndex(where: { $0.imageKey == imageKey }),
                      flatIndex < self.photosWallItems.count,
                      let footer = self.cachedPhotosFooterView else { return nil }
                var stack: [UIView] = [footer]
                var target: UIButton?
                while let view = stack.popLast() {
                    if let button = view as? UIButton, type(of: button) == UIButton.self,
                       button.tag == flatIndex, !button.isHidden {
                        target = button
                        break
                    }
                    stack.append(contentsOf: view.subviews)
                }
                guard let button = target else { return nil }
                return (frame: button.convert(button.bounds, to: nil), element: button)
            }
            viewer.onViewEntryAtIndex = { [weak self, weak viewer] tappedIndex in
                guard let strongSelf = self, let viewerValue = viewer else { return }
                guard tappedIndex >= 0, tappedIndex < allPhotos.count else { return }
                // 灯箱按打开时的快照建图：跳转凭快照里该图的 key 在实时墙里定位日记，
                // 不用下标读实时列表——打开期间墙重排/删图，下标会错位到别篇。
                let tappedKey = allPhotos[tappedIndex].imageKey
                let targetEntry = strongSelf.photoWallPhotosValue
                    .first(where: { $0.imageKey == tappedKey })?.entry
                    ?? allPhotos[tappedIndex].entry
                viewerValue.dismiss(animated: BearyMotion.animated(true)) {
                    strongSelf.onOpenEntry?(targetEntry)
                }
            }
        }
    }

    @objc func openDiaryMap() {
        guard viewerUserIdValue != nil else {
            BearyToast.show(in: view, message: "主页信息还在加载，请稍后再试")
            return
        }
        let mapVC = BearyDiaryMapViewController(
            initialEntries: modulesCorpus,
            onOpenEntry: { [weak self] entry in self?.onOpenEntry?(entry) }
        )
        // 审查 G16：地图空态 CTA 经本页 onCompose 转发到容器开编辑器。
        mapVC.onCompose = { [weak self] in self?.onCompose?() }
        // C4：记下子页，详情编辑/删除/可见性变化扇到本页时再按 id 转发。
        presentedMapVC = mapVC
        if let nav = navigationController {
            // 已在导航栈内时 push 自带系统左边缘返回手势，不另接 EdgeDismiss。
            nav.pushViewController(mapVC, animated: BearyMotion.animated(true))
        } else {
            // 全站返回手势补齐：tab 个人页无导航栈时新起导航栈当根页，此前
            // 没有左边缘返回；改走 EdgeDismiss（与他人主页 modal 同款）。
            self.profileSubpageEdgeDismiss = presentFullscreenNav(root: mapVC, from: self, hidesNavigationBar: false).edgeDismiss
        }
    }

    /// 加载三件套·底部脚部：加载中 3 个跳动小圆点（0.45s 错峰 0.15s）。

    /// 未登录引导态：走统一 BearyStateView（无图标行，标题 + 动作钮），装进
    /// 模块层（原 tableFooterView 版改装进 moduleContentView，登录交给
    /// “去登录”按钮 loginButtonTapped → onRequireLogin）。
    func showLoginRequired() {
        let container = UIView()
        let stateView = BearyStateView()
        stateView.translatesAutoresizingMaskIntoConstraints = false
        stateView.configure(kind: .login, title: BearyRepeatedCopy.loginRequired, subtitle: nil, iconName: nil, actionTitle: NSLocalizedString("common.login_action", comment: ""), onAction: { [weak self] in
            self?.loginButtonTapped()
        })
        container.addSubview(stateView)
        NSLayoutConstraint.activate([
            stateView.topAnchor.constraint(equalTo: container.topAnchor, constant: 40),
            stateView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            stateView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
        ])
        let width = headerWidthValue > 0 ? headerWidthValue : view.bounds.width
        container.frame = CGRect(x: 0, y: 0, width: width, height: 320)
        moduleContentView.subviews.forEach { $0.removeFromSuperview() }
        moduleContentView.addSubview(container)
        moduleContentView.frame = CGRect(x: 0, y: 0, width: width, height: 320)
        moduleScrollView.contentSize = CGSize(width: width, height: 320)
    }


    /// 自定义下拉指示器跟随（消息页同款）：手指行程 ×0.48 阻尼、上限 116。


    @objc func loginButtonTapped() {
        onRequireLogin?()
    }


    /// C2：齿轮不再弹 ActionSheet，直接打开设置页（BearySettingsViewController，
    /// 容器经 onOpenAccountSettings 接线）。使用指南 / 外观切换 / 退出登录
    /// 改由设置页内入口承载，不再经本页菜单中转。
    // MARK: - 页眉动作

    @objc func gearButtonTapped() {
        onOpenAccountSettings?()
    }
}
