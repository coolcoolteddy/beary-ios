import UIKit
import Photos
import ObjectiveC

// O-2 拆分：chrome／计数／圆点／查看入口（自 BearyEntryImageViewerViewController.swift 纯搬移，零行为变化）

extension BearyEntryImageViewerViewController {

    @objc func cropButtonTapped() {
        suppressNextStageTapAfterLive = false
        onCropAtIndex?(currentIndex)
    }

    @objc func viewEntryButtonTapped() {
        // B5：入口与画面同 ID 兜底——屏上图不是当前下标那张时不发
        //（按钮禁用态本已不发点按，此处防任何旁路调用）。
        guard displayedImageKey != nil, displayedImageKey == currentPhotoKey else { return }
        // 主动操作即表示抬手误触期已过，待挡的一次点按不再生效。
        suppressNextStageTapAfterLive = false
        // 审计 8 第 1 项：标识版优先——凭 (entryId, imageKey) 回传当前照片，
        // 调用方按标识在实时网格里定位，不用已分叉的下标。
        if let onViewEntryAtKey = onViewEntryAtKey, let identity = currentPhotoIdentity {
            onViewEntryAtKey(identity.entryId, identity.imageKey)
            return
        }
        onViewEntryAtIndex?(currentIndex)
    }

    /// 实况覆盖层跟随当前图：本地图模式与无实况图一律清掉；有实况时配
    /// 置（同 key 重复调用不重复加载）；翻页/切图时由 loadCurrent 与
    /// navigate 的 commit 调用，缩放平移由 applyTransform 同步。
    func updateLiveOverlay() {
        guard let overlay = liveOverlay else { return }
        if !localImages.isEmpty || imageKeys.isEmpty || currentIndex < 0 || currentIndex >= imageKeys.count {
            overlay.clear()
            return
        }
        let key = imageKeys[currentIndex]
        overlay.configure(staticKey: key, liveKey: liveVideos?[key])
    }

    @objc func liveLongPressed(_ sender: UILongPressGestureRecognizer) {
        if sender.state == .began {
            // 只有当前图确有可播实况才响应：普通图上 startPlayback 本就是空操作
            // （livePhoto 为 nil 时不播），旧代码却无条件立起 3 秒压制窗，导致
            // 普通图长按后 3 秒内舞台点按全部失灵（点按关闭无反应）。
            // 有 liveKey 但未就绪时也响应：加载中转圈可见，失败时长按重试；
            // startPlayback 返回 false（正在加载中）时不立压制窗，点按照常。
            guard liveOverlay?.hasLivePhoto == true || liveOverlay?.hasLiveKey == true else { return }
            // 震动由 startPlayback 统一给（手动才震，自动播放不震）。
            livePlaybackStarted = liveOverlay?.startPlayback() ?? false
        } else if sender.state == .ended || sender.state == .cancelled {
            // 抬手后只屏蔽一次误触，不持续屏蔽后续主动点击。旧的 3 秒窗 +
            // ended 0.35 秒缩短分支一并删除：该分支对常规长按（按住 < 2.65 秒）
            // 恒不生效（began 的 3 秒窗总比 ended 的 0.35 秒窗晚到期），等于
            // 全程跑满 3 秒；按住超 2.65 秒才走到的缩短逻辑亦随时间窗机制废止。
            // 松手即停（2026-12-15 Li 定），与时间线/详情同口径。
            liveOverlay?.stopPlayback()
            if livePlaybackStarted {
                suppressNextStageTapAfterLive = true
            }
            livePlaybackStarted = false
        }
    }

    func updateCounter() {
        // S2：总数取 max（本地图模式 imageKeys 为空时不再读成“/ 0”）。
        let totalCount = max(imageKeys.count, localImages.count)
        let newText = "\(currentIndex + 1) / \(totalCount)"
        // ①-10：切图时序号 0.18s 交叉淡变（规范 §6 局部状态动效）；
        // 文字不变时不播，减动效开时直换。
        if counterLabel.text != newText {
            if BearyMotion.animated(true) {
                UIView.transition(with: counterLabel, duration: BearyMotion.micro, options: [.transitionCrossDissolve, .allowUserInteraction], animations: {
                    self.counterLabel.text = newText
                }, completion: nil)
            } else {
                counterLabel.text = newText
            }
        }
        // 无障碍：计数视觉文案是“1 / 9”，VoiceOver 直接读会含糊；补一句
        // 完整读法“第 1 张，共 9 张”，切图时 updateCounter 重算，焦点停在
        // 计数上即可读到当前页；底部圆点是纯装饰 UIView，不另做无障碍元素。
        counterLabel.accessibilityLabel = NSLocalizedString("profile.photos.title", comment: "")
        counterLabel.accessibilityTraits = totalCount > 1 ? [.staticText, .adjustable] : .staticText
        counterLabel.accessibilityValue = String(format: NSLocalizedString("detail.image_counter_accessibility", comment: ""), currentIndex + 1, totalCount)
        // 翻页播报新序号（首开由焦点落计数朗读，不重复播）。
        if let last = lastAnnouncedCounterIndex, last != currentIndex {
            UIAccessibility.post(notification: .announcement,
                                 argument: counterLabel.accessibilityValue ?? "")
        }
        lastAnnouncedCounterIndex = currentIndex
        for (dotIndex, dot) in dotViews.enumerated() {
            dot.backgroundColor = (dotIndex == currentIndex) ? .white : UIColor(white: 1, alpha: 0.35)
        }
    }

    /// B5：「查看日记」启用门——屏上图与当前下标是同一张照片、且不在
    /// 翻页动画中途时才启用；未到图／动画中途／无此入口时禁用（文案
    /// 不变，只置灰防误点）。无入口的调用方（详情／时间线）直接返回，
    /// 不实例化懒加载按钮。
    func updateViewEntryAvailability() {
        guard hasViewEntry else { return }
        let ready = !isNavigating && displayedImageKey != nil && displayedImageKey == currentPhotoKey
        viewEntryButton.isEnabled = ready
        reviewPhotoChrome?.update()
    }

    /// C1：圆点与总数同步（打开时与追加新页后都走这里）：≤20 张画圆点，
    /// 超 20 张只留顶部计数；圆点只显隐自身，「查看日记」钮的底部锚点
    /// 固定在安全区上 46pt，不随圆点显隐切换（审计 8 第 7 项）。
    /// 第 22 轮 B5：重建时同步清计数显隐（≤1 张藏计数与圆点）。
    func rebuildDots() {
        for dot in dotViews {
            dotsStack.removeArrangedSubview(dot)
            dot.removeFromSuperview()
        }
        dotViews.removeAll()
        // S2：计数取 max（本地图模式 imageKeys 为空时，计数／圆点不再按 0 张隐藏）。
        let totalCount = max(imageKeys.count, localImages.count)
        counterLabel.isHidden = totalCount <= 1
        dotsStack.isHidden = reviewPhotoChrome != nil || totalCount <= 1 || totalCount > 20
        // 超 20 张只留顶部计数：圆点容器已隐藏，不再逐张创建隐藏圆点
        // （每追加一页都会重建全部，隐藏视图的分配与布局纯属浪费）。
        if totalCount <= 20 {
            for _ in 0..<totalCount {
                let dot = BearyDotIndicator.makeDot(color: UIColor(white: 1, alpha: 0.35), clipsToBounds: true)
                dotsStack.addArrangedSubview(dot)
                dotViews.append(dot)
            }
        }
    }
}
