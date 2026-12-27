import UIKit
import Photos
import ObjectiveC

// O-2 拆分：关场／底层／转场（自 BearyEntryImageViewerViewController.swift 纯搬移，零行为变化）

extension BearyEntryImageViewerViewController {

    /// 无障碍：统一关场入口——关闭钮与纵向甩关闭都走这里；dismiss 完成
    /// 后若调用方传入的原缩略图仍在窗口内，焦点回到它；未传入时不发。
    /// 失败图「图片加载失败，点按重试」本身不是问题，本支不动它。
    /// C3：有关场回当前照片的提供方时，焦点回当前照片对应的格
    ///（格不在视口内时提供方给 nil，不发焦点通知）；没有提供方时
    /// 沿用调用方传入的 focusReturnElement。
    func dismissViewer() {
        var returnElement = focusReturnElement
        // 审计 8 第 1 项：标识版提供方优先——凭 (entryId, imageKey) 问当前
        // 照片的原处；提供方给不出（格不在视口内）时焦点不回落，走淡出兜底。
        if let keyProvider = dismissOriginKeyProvider, let identity = currentPhotoIdentity {
            if let info = keyProvider(identity.entryId, identity.imageKey) {
                returnElement = info.element
            } else {
                returnElement = nil
            }
        } else if let provider = dismissOriginProvider {
            if let info = provider(currentIndex) {
                returnElement = info.element
            } else {
                returnElement = nil
            }
        }
        dismiss(animated: UIAccessibility.isReduceMotionEnabled == false) {
            if self.profileSourceIsCurrent != nil {
                guard self.profileIsCurrent, let identity = self.currentPhotoIdentity,
                      self.dismissOriginKeyProvider?(identity.entryId, identity.imageKey)?.element === returnElement else { return }
            }
            if let element = returnElement, !element.isHidden, element.window != nil {
                UIAccessibility.post(notification: .layoutChanged, argument: element)
            }
        }
    }

    @objc func closeTapped() {
        dismissViewer()
    }

    // MARK: - 关场回到原处（供 BearyImageViewerReturnAnimator 用）

    /// 关场起始图与矩形：aspectFit 显示矩形再套当前 transform（捏合缩放/
    /// 平移、下甩跟手位移都在 transform 里），用 CGRect.applying 精确算，
    /// 不估算中心点。无图时返回 nil，走淡出兜底。
    func dismissStartInfo() -> (image: UIImage, rect: CGRect)? {
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else { return nil }
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let fit = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let fitRect = CGRect(
            x: (bounds.width - image.size.width * fit) / 2,
            y: (bounds.height - image.size.height * fit) / 2,
            width: image.size.width * fit,
            height: image.size.height * fit
        )
        // 关场起点必须是图在屏上的真实显示矩形：UIView transform 是绕
        // imageView 中心（= view 中心）作用的，而 CGRect.applying 是绕坐标
        // 原点作用——纯平移时两者恰好相等，捏合缩放后起点会整体错位、
        // 临时图在动画第一帧就跳一下。convert 按图层 transform 换算，
        // 本查看器只有平移＋缩放（无旋转），换算结果即精确显示矩形。
        return (image, imageView.convert(fitRect, to: view))
    }

    /// C3 关场原处矩形：优先问调用方要当前下标那张的原处（网格格在
    /// 视口内才给得出，画面用 transform 和 opacity 缩回它）；提供方
    /// 存在但给不出（格不在视口内）时不回落旧原处，走淡出兜底。
    /// 没有提供方时沿用旧口径——只在当前图就是打开时那张时回原处。
    func dismissOriginFrame() -> CGRect? {
        // 翻页动画中途关闭：currentIndex 仍是旧图、屏上图已带滑出
        // transform，临时图起点会跳位；屏上图与当前下标图不一致
        // （旧图保留等新图／失败态）时飞回去等于旧图进新格。两种
        // 情况都降级淡出，不飞错格。
        guard !isNavigating, displayedImageKey == currentPhotoKey else { return nil }
        // 审计 8 第 1 项：标识版提供方优先，凭 (entryId, imageKey) 要当前
        // 照片的原处矩形；给不出时返回 nil、走淡出兜底，不回落旧原处。
        if let keyProvider = dismissOriginKeyProvider, let identity = currentPhotoIdentity {
            return keyProvider(identity.entryId, identity.imageKey)?.frame
        }
        if let provider = dismissOriginProvider {
            return provider(currentIndex)?.frame
        }
        guard currentIndex == initialIndex else { return nil }
        return originFrameInWindow
    }

    /// 开场原位缩放用图与原处：viewDidLoad 里 loadCurrent 已把调用方传的
    /// 缩略图上屏（无缩略图时屏上无图），故读 imageView.image；
    /// 原处读 present 前调用方传入的 originFrameInWindow。任一缺失
    /// 或矩形退化时返回 nil，动画器走淡入兜底。
    func presentZoomInfo() -> (image: UIImage, origin: CGRect, cornerRadius: CGFloat)? {
        guard profileIsCurrent, let origin = originFrameInWindow, origin.width > 0, origin.height > 0,
              let image = imageView.image, image.size.width > 0, image.size.height > 0 else { return nil }
        return (image, origin, originCornerRadius)
    }

    /// 回到原处／开场缩放路径共用：原图藏起，改由 container 里的临时图做主角；
    /// 淡出兜底路径不调它，旧图随 fromView 一起淡出。
    func setDismissImageHidden(_ hidden: Bool) {
        imageView.isHidden = hidden
    }

    /// 关场时藏起全部 chrome（计数、圆点、关闭钮、重试、加载圈、相邻图），
    /// 只留图片本身做回到原处的主角；淡出兜底路径不调它，旧图随 fromView 一起淡出。
    func setDismissChromeHidden(_ hidden: Bool) {
        counterLabel.isHidden = hidden ? true : imageKeys.count <= 1
        dotsStack.isHidden = hidden || reviewPhotoChrome != nil || imageKeys.count <= 1 || imageKeys.count > 20
        if let paper = reviewPhotoChrome {
            paper.views.forEach { $0.isHidden = hidden }
            if !hidden { paper.update() }
        }
        closeButton.isHidden = hidden
        viewEntryButton.isHidden = hidden
        retryButton.isHidden = hidden ? true : !isFailed
        if hidden {
            loadingSpinner.stopSpinning()
            placeholderView.isHidden = true
            hideNeighbor()
        }
    }

    /// 上下栏成员：上栏计数＋返回钮（＋计数下的边缘加载提示），
    /// 下栏圆点＋「查看日记」钮。重试钮/加载圈是状态反馈、不是
    /// 上下栏，不在此列，藏栏时失败重试照常可见可点。无「查看
    /// 日记」入口时不碰懒加载钮，免得为藏栏把它实例化出来。
    var chromeViews: [UIView] {
        var views: [UIView] = [counterLabel, closeButton, loadMoreStack, dotsStack]
        if let paper = reviewPhotoChrome { views += paper.views }
        if hasViewEntry {
            views.append(viewEntryButton)
        }
        if onCropAtIndex != nil {
            views.append(cropButton)
        }
        return views
    }

    /// chrome alpha 唯一真相源：显隐态 × (1-拖关进度)。点按切换
    /// 与拖关跟手都只改各自的状态量再走这里合成，互不冲掉——
    /// 藏栏时拖关 chrome 保持全透、只淡遮罩；松手回弹后恢复
    /// 藏栏态，不会自己冒出来。只动 opacity。
    /// 无障碍：藏栏只藏视觉，不动无障碍树——计数/返回/查看日记
    /// 仍可被 VoiceOver 找到并激活（alpha 为 0 的元素读屏仍可达），
    /// 读屏用户不靠舞台点按也能关场；圆点本就是纯装饰无元素。
    func applyChromeAlpha() {
        let baseAlpha: CGFloat = chromeVisible ? 1 : 0
        let alpha = baseAlpha * (1 - dismissDragProgress)
        for chromeView in chromeViews {
            chromeView.alpha = alpha
        }
    }

    /// 点按显隐上下栏（动效预览⑥）：micro 档淡入淡出，只动
    /// opacity，可打断、连点以最后一次为准；减动效直接显隐。
    /// 不自动藏、不起定时器；翻页/缩放/长按实况都不改本态。
    func setChromeVisible(_ visible: Bool) {
        chromeVisible = visible
        if BearyMotion.animated(true) {
            UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                self.applyChromeAlpha()
            })
        } else {
            applyChromeAlpha()
        }
    }

    /// 下甩跟手时的 chrome/底色同步：图往下走多少，底色与 chrome 就淡多少；
    /// 取消时传 0 恢复原样。chrome 部分走 applyChromeAlpha 合成
    /// 显隐态，藏栏时拖关不把上下栏带出来。
    func applyDismissDragProgress(_ progress: CGFloat) {
        let p = max(0, min(1, progress))
        dismissDragProgress = p
        // ①-6：只改最底层遮罩的 opacity（0.92→0，与拖动进度同驱）；
        // view 背景已是透明，不再改 backgroundColor。遮罩全透后露出的
        // 即拖动开始时插好的后面界面（见 prepareUnderlyingViewForDismissDrag）。
        dismissScrimView.alpha = (reviewPhotoChrome == nil ? 0.92 : 1) * (1 - p)
        applyChromeAlpha()
    }

    /// 拖动开始即把后面界面提前放进底层（R14 P2-13 同款）：presenting
    /// 方的 view 插到本 view 下方（仅当它当前不在窗口里、且本 view 未带
    /// 位移时；上一轮复位动画未跑完就又开拖时它仍在位，守卫直接跳过，
    /// 本轮沿用已插好的那一张）。提前插入会触发 presenting 方的
    /// appearance 回调，与正式退场时同一套回调，只是时机从退场提前到
    /// 开拖，不引入新副作用。
    func prepareUnderlyingViewForDismissDrag() {
        guard let underlying = presentingViewController?.view else { return }
        guard underlying.window == nil, view.transform == .identity else { return }
        guard let superview = view.superview else { return }
        underlying.frame = view.frame
        superview.insertSubview(underlying, belowSubview: view)
        preparedUnderlyingView = underlying
        underlyingViewPrepared = true
    }

    /// 取消／未过阈值：复位动画跑完后再撤提前插入的后面界面——动画期间
    /// 仍露着它，撤早了复位过程露出的条带会变黑底。正式退场已把它接进
    /// 转场容器时不再碰（见 animationController(forDismissed:) 的交接；
    /// superview 已变的也一律不动，等转场自己收尾）。
    func removePreparedUnderlyingViewAfterReset() {
        guard underlyingViewPrepared, let underlying = preparedUnderlyingView else { return }
        // 延迟与复位动画同长（motion.normal 0.26s 弹簧复位）；减动效时复位是瞬时的，延迟取 0。
        let delay = UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal
        let generation = dismissDragGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak underlying] in
            guard let self = self, self.underlyingViewPrepared, let underlying = underlying else { return }
            // 新拖动已开始时丢弃上一轮的清理：底页仍归新拖动用，撤掉会露黑底。
            guard generation == self.dismissDragGeneration else { return }
            guard underlying.superview == self.view.superview, self.view.window != nil else { return }
            underlying.removeFromSuperview()
            self.underlyingViewPrepared = false
            self.preparedUnderlyingView = nil
        }
    }

    func resetDismissDragAppearance() {
        // ①-6：复位同步改遮罩 alpha 回 0.92（与 applyDismissDragProgress 同口径）。
        dismissScrimView.alpha = reviewPhotoChrome == nil ? 0.92 : 1
        // 拖关进度清零，chrome 回到点按显隐态（藏栏时回弹后仍藏）。
        dismissDragProgress = 0
        applyChromeAlpha()
    }

    // MARK: - E-G12 淡入转场 + 回到原处关场
    /// 下甩关闭跟手缩放：与 applyDismissDragProgress 共用同一进度 p = |ty|/320；
    /// 关场阈值 120pt 处 p=0.375、scale≈0.78；拖得越远越小，下限 0.7 兜底。
    func dismissDragScale(forProgress progress: CGFloat) -> CGFloat {
        max(0.7, 1 - 0.6 * max(0, min(1, progress)))
    }


    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        return BearyImageViewerZoomAnimator(viewer: self)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        // 下甩渐显后面界面：正式退场开始，转场容器接管提前插入的后面界面——
        // ReturnAnimator 关场分支会把它 insertSubview 进容器；此处只把
        // 所有权交出去（清旗标），让待撤的延迟清理不再碰它（R14 P2-13 同款）。
        if underlyingViewPrepared {
            underlyingViewPrepared = false
            preparedUnderlyingView = nil
        }
        return BearyImageViewerReturnAnimator(viewer: self)
    }
}
