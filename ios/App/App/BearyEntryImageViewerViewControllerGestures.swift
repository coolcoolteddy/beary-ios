import UIKit
import Photos
import ObjectiveC

// O-2 拆分：手势／缩放拖拽（自 BearyEntryImageViewerViewController.swift 纯搬移，零行为变化）

extension BearyEntryImageViewerViewController {

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }

    /// 捏合与滑动切图按触点数分流：双指已落下时不让 pan 起手——
    /// 捏合独占，pan 直接失败，不再先抢跑一段翻页/甩关闭再被冻住；
    /// 单指滑动时 pan 正常起手（pinch 需双指，本就认不出，不延迟跟手）。
    /// 只挡起手，不改 simultaneous：已起手的 pan 与 pinch 仍可共存，
    /// 单指滑动中途第二指落下的情况由 pinchChanged(.began) 缴械。
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGesture, let pan = gestureRecognizer as? UIPanGestureRecognizer {
            return pan.numberOfTouches < 2
        }
        return true
    }

    /// 拖拽收尾统一弹簧（规范 §6）：0.26s／damping 0.7；松手速度经
    /// springVelocityAlongReturn 归一化后由 initialSpringVelocity 传入，
    /// 慢拖（松手速度≈0）归一化结果即 0。减动效门控走 BearyMotion.animated，
    /// 与原直接判 UIAccessibility.isReduceMotionEnabled 等效，减动效开时
    /// 直切终态不播动画。additionalAnimations 与图片回弹放进同一动画块
    /// （审计残留第 10 项：灯箱下拉未过阈值回弹时，背景/chrome 复位须与
    /// 图片同块动，否则瞬间跳回、图片却随后滑回，视觉错位）；无附加
    /// 动画时默认 nil，其余调用点一律不动。
    func applyTransform(animated: Bool, initialSpringVelocity: CGFloat = 0, additionalAnimations: (() -> Void)? = nil) {
        let transform = CGAffineTransform(translationX: tx, y: ty).scaledBy(x: scale, y: scale)
        if BearyMotion.animated(animated) {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: initialSpringVelocity, options: .curveEaseOut, animations: {
                self.imageView.transform = transform
                self.tiledImageView.transform = transform
                self.liveOverlay?.transform = transform
                additionalAnimations?()
            })
        } else {
            imageView.transform = transform
            tiledImageView.transform = transform
            liveOverlay?.transform = transform
            additionalAnimations?()
        }
    }

    /// 松手速度归一化：沿回弹方向的速度分量（pt/s，正值＝朝终态走）除以
    /// 回弹距离（pt），得 initialSpringVelocity（单位：全程距离／秒）。
    /// 逆向速度（手指朝远离终态的方向甩）不传，取 0，避免弹回先反向冲出；
    /// 距离为 0 时取 0；限幅 2，避免小距离把速度放大成抖动。
    func springVelocityAlongReturn(velocityAlongReturn: CGFloat, distance: CGFloat) -> CGFloat {
        guard distance > 0 else { return 0 }
        return max(0, min(2, velocityAlongReturn / distance))
    }

    func resetZoom(animated: Bool, initialSpringVelocity: CGFloat = 0) {
        hideNeighbor()
        // 缩回 1 倍撤分块层释放原图字节，基础档同图同框接手。
        clearTiledZoom()
        scale = 1
        tx = 0
        ty = 0
        applyTransform(animated: animated, initialSpringVelocity: initialSpringVelocity)
    }

    func clampPan() {
        // 1-1：按 imageView 缩放后尺寸与视口尺寸算限幅（原 120*scale 固定值
        // 与图实际显示尺寸无关：小图放大后拖出大片黑边、大图边缘提前顶住）。
        // imageView 全屏约束 + scaleAspectFit：显示尺寸 = 图按视口等比适配；
        // 未加载出图时回退视口尺寸。transform 为平移后缩放，tx/ty 本身即
        // 屏上点数，故限幅 = 缩放后尺寸超出视口的一半；图小于视口的轴钳为 0。
        let viewport = view.bounds
        var displayed = viewport.size
        if let image = imageView.image, image.size.width > 0, image.size.height > 0, viewport.width > 0, viewport.height > 0 {
            let fit = min(viewport.width / image.size.width, viewport.height / image.size.height)
            displayed = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        }
        let limX = max(0, (displayed.width * scale - viewport.width) / 2)
        let limY = max(0, (displayed.height * scale - viewport.height) / 2)
        tx = max(-limX, min(limX, tx))
        ty = max(-limY, min(limY, ty))
    }

    @objc func stageTapped(_ sender: UITapGestureRecognizer) {
        // 实况长按抬手后的那一次误触点按：挡一次即清，后续主动点按不再受影响。
        if suppressNextStageTapAfterLive {
            suppressNextStageTapAfterLive = false
            return
        }
        let point = sender.location(in: view)
        if chromeVisible && reviewPhotoChrome?.owns(point) == true { return }
        // 重试钮自身 target/action 已处理：舞台手势在此放行，避免同一触摸
        // 再走失败分支重复调 loadCurrent（代次 +1、重复取图）；钮隐藏时
        // 该区域仍走原路径（失败分支／显隐上下栏），行为不变。
        if retryButton.isHidden == false && retryButton.frame.contains(point) {
            return
        }
        // 失败图点按重试，不切上下栏（网页 img-err 口径）；重试钮不在
        // 上下栏成员里，藏栏时失败态照常可见可点。
        if isFailed == true {
            loadCurrent()
            return
        }
        // 上下栏按钮自身点按不触发显隐：返回钮/「查看日记」钮的
        // target/action 已处理（单点手势等双击失败才认，按钮先发）。
        // 只在栏可见时放行——藏栏后按钮 alpha 为 0 不接触摸，点在
        // 原位置应把栏点回来，不能被隐形热区吞掉。
        if chromeVisible && closeButton.frame.contains(point) {
            return
        }
        if chromeVisible && hasViewEntry && viewEntryButton.isHidden == false && viewEntryButton.frame.contains(point) {
            return
        }
        if chromeVisible && onCropAtIndex != nil && cropButton.frame.contains(point) {
            return
        }
        // 动效预览⑥：单击照片上下栏淡出只剩照片，再点回来，不自动
        // 藏。放大态同样可切（原审计 P2-25「放大后单点不关闭」随
        // 点按关闭一并退役：单击不再关场，关场走返回钮/拖关）。
        // 判定窗 0.19s 自管：双击的第二下单击先到时不挂起
        // （lastDoubleTapAt 守卫），双击到达取消已挂起的单击。
        if ProcessInfo.processInfo.systemUptime - lastDoubleTapAt < 0.25 { return }
        pendingSingleTapWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.setChromeVisible(!self.chromeVisible)
        }
        pendingSingleTapWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.19, execute: work) // beary-lint: allow（单击判定窗定版 0.18-0.2s）
    }

    @objc func stageDoubleTapped(_ sender: UITapGestureRecognizer) {
        pendingSingleTapWorkItem?.cancel()
        pendingSingleTapWorkItem = nil
        lastDoubleTapAt = ProcessInfo.processInfo.systemUptime
        // 翻页动画中双击：先定格交接再缩放，不吞手势。
        finalizePendingPageTurn()
        // 双击缩放是主动操作，待挡的一次抬手误触不再生效，不留给后面的点按。
        suppressNextStageTapAfterLive = false
        hideNeighbor()
        if scale > 1 {
            resetZoom(animated: true)
        } else {
            // 审计三轮 11：双击以点击位置为中心放大——点下的内容留在
            // 手指下（旧写法 tx/ty 清零，点下的细节会被推离手指）。
            // transform = 先缩放后平移（见 applyTransform），t' = C − P；
            // 再 clampPan 限幅，点在边缘附近时尽量靠近手指。
            scale = 2
            let point = sender.location(in: view)
            tx = view.bounds.midX - point.x
            ty = view.bounds.midY - point.y
            clampPan()
            applyTransform(animated: true)
        }
        // 审计 15 项第 8 项：双击放大后按需升级清晰度（缩回时内部守卫直接返回）。
        maybeUpgradeZoomResolution()
    }

    @objc func pinchChanged(_ sender: UIPinchGestureRecognizer) {
        if sender.state == .began {
            finalizePendingPageTurn()
        }
        // 下甩关闭拖动中不接捏合：pinchScale0 会取到跟手缩小后的 scale（<1），
        // .changed 里 max(1, …) 会把图瞬间弹回 1 倍；且 pinchActive 会冻住
        // panChanged。此守卫不能嵌在 isNavigating 里——下甩拖动时
        // isNavigating 为假，嵌套等于没守。
        if dismissDragActive {
            return
        }
        if isNavigating == true {
            return
        }
        if sender.state == .began {
            pinchActive = true
            // 捏合是主动操作，清掉待挡的一次抬手误触，不留给后面的点按。
            suppressNextStageTapAfterLive = false
            hideNeighbor()
            // 捏合接管：若 pan 已先起手（单指滑动中第二指落下），冻住
            // 其翻页/甩关闭意图——panMode 与 dismissDragActive 清零、
            // 下甩进度复位（遮罩/chrome 渐隐一并恢复），translation 清零
            // 并重定平移基线，使捏合结束后 pan 续跑时不再用捏合前的
            // 累计位移翻页；tx/ty 本身不动（已是捏合锚点基线，图不跳）。
            if let pan = panGesture, pan.state == .began || pan.state == .changed {
                panMode = 0
                dismissDragActive = false
                resetDismissDragAppearance()
                pan.setTranslation(.zero, in: view)
                panTx0 = tx
                panTy0 = ty
            }
            pinchScale0 = scale
            pinchCenter0 = sender.location(in: view)
            pinchTx0 = tx
            pinchTy0 = ty
        } else if sender.state == .changed {
            pinchActive = true
            // 审计三轮 11：按双指中心同步补偿平移——以 .began 时双指
            // 中心下的内容为锚点，t' = P − C − (s'/s0)·(P0 − C − t0)；
            // 双指整体移动时图跟着走（pan 手势在捏合期早退，不冲突），
            // 再 clampPan 限幅。1～4 倍范围与旧口径一致。
            let newScale = max(1, min(4, pinchScale0 * sender.scale))
            let center = sender.location(in: view)
            let viewCenter = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            let ratio = newScale / pinchScale0
            tx = center.x - viewCenter.x - ratio * (pinchCenter0.x - viewCenter.x - pinchTx0)
            ty = center.y - viewCenter.y - ratio * (pinchCenter0.y - viewCenter.y - pinchTy0)
            scale = newScale
            clampPan()
            applyTransform(animated: false)
        } else if sender.state == .ended || sender.state == .cancelled {
            pinchActive = false
            if scale < 1.15 {
                // 捏合缩放松手：捏合速度是 scale/s（负值＝收拢、朝终态），
                // 沿回弹方向的分量除以缩放回落距离（scale − 1）归一化；
                // 慢捏／取消态速度≈0 时自然落 0。
                let springVelocity = springVelocityAlongReturn(velocityAlongReturn: -sender.velocity, distance: scale - 1)
                resetZoom(animated: true, initialSpringVelocity: springVelocity)
            } else {
                // 清单 16：捏合结束重定平移基线。捏合期间 panChanged 因
                // pinchActive 早退，pan 的 .began 仍是捏合前的旧基线；若此时
                // pan 手势仍在进行（多指未松开，不会再有 .began），下一次
                // .changed 会用旧基线 + 自 pan 开始累计的 translation 算 tx/ty，
                // 而捏合期 clampPan 已动过 tx/ty，造成位移跳变。此处把基线
                // 重定为“当前 tx/ty 减当前 translation”：重定瞬间 tx/ty 不变，
                // 后续增量连续。只在 scale > 1 的平移模式且 pan 仍在进行时做
                // （scale == 1 时 tx 直接等于 translation，无基线可言；pan 已
                // 结束时不动，下次 .began 会重设）。时序注意：本重定以
                // translation 自手势开始累计为前提（系统侧若在触点数变化时
                // 自行重置 translation，则重定本身会引入跳变，真机须验此点）。
                if let pan = panGesture, pan.state == .began || pan.state == .changed {
                    let translation = pan.translation(in: view)
                    panTx0 = tx - translation.x
                    panTy0 = ty - translation.y
                }
                clampPan()
                applyTransform(animated: true)
                // 审计 15 项第 8 项：捏合结束且仍放大时按需升级清晰度。
                maybeUpgradeZoomResolution()
            }
        }
    }

    @objc func panChanged(_ sender: UIPanGestureRecognizer) {
        if pinchActive == true {
            return
        }
        // 翻页动画中再拖：.began 按呈现值接续交接（状态已提交），
        // panTx0 记抓取偏移，随后 1:1 跟手，不瞬跳终位。
        if sender.state == .began {
            grabPendingPageTurn()
        } else if isNavigating == true {
            return
        }
        let translation = sender.translation(in: view)
        if sender.state == .began {
            panTx0 = tx
            panTy0 = ty
            // 拖动（翻页/甩关闭）是主动操作，清掉待挡的一次抬手误触。
            suppressNextStageTapAfterLive = false
            // 灯箱对子统一定位：panMode 与 dismissDragActive 同步清零
            // （0=未定，1=横向翻页，2=纵向甩关闭；dismissDragActive 即 panMode==2）。
            // 新拖动开始即递增代次，使上一轮取消后待执行的延迟清理失效。
            dismissDragGeneration += 1
            panMode = 0
            dismissDragActive = false
        } else if sender.state == .changed {
            if scale > 1 {
                // 放大后平移，限幅按缩放后图尺寸算（见 clampPan）。
                tx = panTx0 + translation.x
                ty = panTy0 + translation.y
                clampPan()
                applyTransform(animated: false)
            } else if panMode == 2 {
                // 纵向甩关闭跟手（#431 渲染口径为准：位移 + 底色/chrome 淡）：
                // 上下对称，图跟手指走，进度取位移绝对值。横向分量冻在
                // 仲裁值（≤12pt，不复位，避免仲裁瞬间横跳），松手回弹时一并归零。
                hideNeighbor()
                ty = panTy0 + translation.y
                applyTransform(animated: false)
                applyDismissDragProgress(abs(ty) / 320)
                scale = dismissDragScale(forProgress: abs(ty) / 320)
            } else if panMode == 1 {
                // 横向翻页跟手，只跟横向；相邻图同步贴在边上跟手（见 updateNeighbor）。
                // 纵向分量冻在仲裁值（≤12pt，不复位，避免仲裁瞬间纵跳），松手回弹时一并归零。
                // panTx0 为起手偏移：静止起手为 0，翻页中途抓取为呈现偏移。
                tx = panTx0 + translation.x
                updateNeighbor(forDragX: tx)
                applyTransform(animated: false)
            } else {
                // 未定：方向仲裁仍按 12pt（纵向占优进甩关闭，其余进横向
                // 翻页；定向后不再改向），但仲裁前图已按手指位移 1:1 跟手
                // （tx/ty 即累计位移），不再静止等 12pt 再跳到手指位置；
                // 仲裁瞬间不复位正交分量，锁定后只跟锁定轴——全程无跳变。
                tx = panTx0 + translation.x
                ty = panTy0 + translation.y
                if max(abs(translation.x), abs(translation.y)) > 12 {
                    if abs(translation.y) > abs(translation.x) {
                        panMode = 2
                        dismissDragActive = true
                        // 下甩渐显后面界面：定向为纵向甩关闭即把后面界面
                        // 插到本 view 下方，不等正式退场（R14 P2-13 同款）。
                        prepareUnderlyingViewForDismissDrag()
                        hideNeighbor()
                        applyTransform(animated: false)
                        applyDismissDragProgress(abs(ty) / 320)
                        scale = dismissDragScale(forProgress: abs(ty) / 320)
                    } else {
                        panMode = 1
                        updateNeighbor(forDragX: tx)
                        applyTransform(animated: false)
                    }
                } else {
                    // 翻页中途抓取时相邻槽里是旧图且已在屏上，仲裁期
                    // 也同步跟手，不等横向锁定才跳到贴边位置。
                    if neighborIndex != nil {
                        updateNeighbor(forDragX: tx)
                    }
                    applyTransform(animated: false)
                }
            }
        } else if sender.state == .ended || sender.state == .cancelled {
            if panMode == 2 {
                // 纵向甩关闭收尾（#431 关场动画器为准）：位移绝对值 >120pt
                // 统一阈值（上下一致），或纵向快甩（|vy|>900 且纵向占优）。
                // 取消态一律弹回，不关场。关场前绝不复位 tx/ty/transform：
                // ReturnAnimator 的 dismissStartInfo 直接读 imageView.transform
                // 作临时图起点，复位会让临时图先跳回中心再缩，闪一帧鬼影。
                let velocity = sender.velocity(in: view)
                let flickVertical = abs(velocity.y) > 900 && abs(velocity.y) > abs(velocity.x) * 1.5
                let shouldDismiss = sender.state == .ended && (abs(ty) > 120 || flickVertical)
                panMode = 0
                dismissDragActive = false
                if shouldDismiss {
                    dismissViewer()
                } else {
                    // 纵向弹回：纵向松手速度沿回弹方向的分量（ty > 0 时回弹
                    // 向上，分量取 −velocity.y）除以 |ty| 归一化；归一化前
                    // 先算，tx/ty 清零后距离就没了。慢拖速度≈0 即 0。
                    let returnSpeed = ty > 0 ? -velocity.y : velocity.y
                    let springVelocity = springVelocityAlongReturn(velocityAlongReturn: returnSpeed, distance: abs(ty))
                    hideNeighbor()
                    tx = 0
                    ty = 0
                    // 审计残留第 10 项：背景/chrome 复位原在动画块外同步调用，
                    scale = 1
                    // 瞬间跳回、图片却随后滑回，视觉错位；现经 additionalAnimations
                    // 与图片回弹放进同一弹簧块（0.26s／damping 0.7＋松手速度归一化，
                    // 减动效开时直切终态），阈值与弹簧参数均不动。
                    applyTransform(animated: true, initialSpringVelocity: springVelocity, additionalAnimations: { self.resetDismissDragAppearance() })
                    // 下甩渐显后面界面：未过阈值弹回后撤提前插入的后面界面
                    // （复位动画跑完再撤，见 removePreparedUnderlyingViewAfterReset）。
                    removePreparedUnderlyingViewAfterReset()
                }
                return
            }
            panMode = 0
            dismissDragActive = false
            if scale > 1 {
                // 放大态平移停在当前位置（已限幅），不翻页、不回弹。
                clampPan()
                applyTransform(animated: true)
                return
            }
            let totalDx = translation.x
            let totalDy = translation.y
            // 网页口径：横向 >60px 且横向占优才翻页，否则回弹。
            // 110：补速度口径——快甩（横向速度 >700pt/s 且横向占优）即使
            // 位移不足 60 也翻页，免得轻甩看起来“滑不动”；慢拖仍按位移
            // 阈值，不误触；每 pan 只 navigate 一次，不串页。
            let velocity = sender.velocity(in: view)
            let flickPages = abs(velocity.x) > 700 && abs(velocity.x) > abs(velocity.y) * 1.5
            // 翻页中途抓取后松手：当前偏移已过翻页阈值且手指朝偏移
            // 方向推过仲裁距离，即按偏移方向翻回/续翻，不必再拖满
            // 60pt；抓取后反向拖回中心区则落入下方回弹，目标图居中。
            let positionPages = abs(tx) > 60 && abs(totalDx) > 12
                && (tx > 0) == (totalDx > 0) && abs(totalDx) > abs(totalDy) * 1.5
            let distancePages = (abs(totalDx) > 60 && abs(totalDx) > abs(totalDy) * 1.5) || positionPages
            // 取消态不翻页：只有正常松手（.ended）才进翻页判断，距离
            // （>60）与速度（>700）阈值不变；取消态落入下方 else 回弹
            // 分支，恢复当前位置、相邻图同步退回屏外再隐藏（与纵向
            // 分支“取消态一律弹回”一致）。
            // 审计三轮 #27：单张时横滑不翻页，但向前滑且有后续页时仍进
            // navigate 请求续页（navigate 内单张分支只请求、不翻页）；
            // 向后滑或确认末页时仍走下方回弹。位移达标按位移方向，
            // 快甩达标按末速度方向。
            let direction = distancePages
                ? ((positionPages && abs(totalDx) <= 60) ? (tx < 0 ? 1 : -1) : (totalDx < 0 ? 1 : -1))
                : (velocity.x < 0 ? 1 : -1)
            // 抓取偏移未拖回中心区时，朝目标方向的拖动/快甩只代表
            // 把目标图拉向中心，不许误判成再翻一页；回弹弹簧带松手
            // 速度把目标图送居中。静止起手 panTx0 为 0，不受此限。
            let directionAllowed = panTx0 == 0 || (direction == 1 ? tx < 60 : tx > -60)
            let singlePhotoForwardRequest = imageKeys.count == 1 && direction == 1
                && (hasMorePages || isRequestingMorePages)
            if sender.state == .ended && (imageKeys.count > 1 || singlePhotoForwardRequest) && (distancePages || flickPages) && directionAllowed {
                navigate(direction: direction, velocityX: velocity.x)
            } else {
                // 横向弹回：本分支要同步驱动相邻图，不能走 applyTransform
                // 单图路径，动画块内仍用同一统一弹簧 0.26s／damping 0.7；
                // 横向松手速度沿回弹方向的分量除以 |tx| 归一化，归一化前
                // 先算，tx/ty 清零后距离就没了。减动效分支原样直切终态。
                let returnSpeed = tx > 0 ? -velocity.x : velocity.x
                let springVelocity = springVelocityAlongReturn(velocityAlongReturn: returnSpeed, distance: abs(tx))
                tx = 0
                ty = 0
                if UIAccessibility.isReduceMotionEnabled {
                    applyTransform(animated: false)
                    hideNeighbor()
                } else {
                    // 回弹时相邻图同步退回屏外再隐藏，避免回弹瞬间相邻图闪没。
                    let w = pageWidthValue()
                    let dir = neighborDirection
                    let hasNeighbor = neighborIndex != nil
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: springVelocity, options: .curveEaseOut, animations: {
                        self.applyTransform(animated: false)
                        if hasNeighbor {
                            self.neighborImageView.transform = CGAffineTransform(translationX: CGFloat(dir) * w, y: 0)
                        }
                    }, completion: { _ in self.hideNeighbor() })
                }
            }
        }
    }
}
