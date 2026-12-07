import UIKit
import ObjectiveC
import CryptoKit
import ImageIO
import Network

// ===== 原生页共享契约（第二阶段第一项）=====
// 三个原生页（列表 / 详情 / 编辑器）共用：动态色、图片地址与加载、时间文案、
// 心情与天气名字、写接口响应模型、BearyAPI 扩展、图片压缩。
// 本地草稿 v2（文件原子写 + 图片落盘）见 BearyDraftFiles.swift。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

// MARK: - 动态色（与 SceneDelegate 原生栏、网页三色制同值）

// 动态色 token 见 BearyColors.swift（App 与 BearyCoreTests 双 target 共用，只依赖 UIKit）。

/// 间距 token（视觉清单 Grok 项 1.1）：页面只引用 token，不再写散落数字。
/// xs 组内间距 / sm 相关间距 / md 卡片内边距 / lg 页边距 / xl 基础档（规格附录第 1 项已定：20 入档，与 24／32 并列；现有页面不逐页重排）。
enum BearySpace {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let xxxl: CGFloat = 32
}

/// 个人页封面高（第二十四批第 4 项）：个人页（ProfileVC）与编辑资料页
/// 共用同一值，改一处两处同步；编辑资料页裁剪窗比例按同一高算。
/// 注意：CoverView :710 的 [180, 480, 760] 是 overlay 元素 x 坐标、
/// Timeline estimatedRowHeight 与 DraftBox chip 宽上限 180 语义不同，不走本值。
enum BearyProfileCover {
    static let height: CGFloat = 180
}

/// 圆角唯一档 BearyCorners 见 BearyColors.swift（#790 修红：本文件不在
/// BearyCoreTests target 内，BearyPastSelf.swift 单测编不过；token 须放双 target
/// 共用文件，与 #555 把 BearyColors 抽出同款处理）。

/// 底边距统一口径（视觉清单 Grok 项 1.2）：宽 ≥821 时 44（消息页口径）；
/// 窄屏时底栏占位 64（分段器 58 + 距安全区 6）+ 16 余量 = 80，含 FAB 的页
/// 保留既有 90，再叠加安全区底。只算底边距，不碰 contentInset.top。
enum BearyChrome {
    static func chromeBottomInset(includesFab: Bool, width: CGFloat, safeAreaBottom: CGFloat) -> CGFloat {
        if width >= 821 { return 44 }
        return (includesFab ? 90 : 80) + safeAreaBottom
    }
}

/// 分页 hasMore 满页判定（可复用资源 26 遍第 11 条）：回包满一页即可能还有，
/// 反之到底。页大小作参数（搜索 20／标签 pageSize／时间线 12／个人页 tabPageLimit）。
enum BearyPagination {
    static func hasMoreByPage(count: Int, pageSize: Int) -> Bool {
        return count >= pageSize
    }
}

/// 按钮内边距 token（可复用资源 26 遍第 3 条）：图标-文字间距 6、横向内边距 12、
/// chip 内边距 (7,12,7,12)、宽横向内边距 16。四簇字面量原散落 38 处，改一处全站同步。
/// 与 BearySpace（页面级档位 xs/sm/md/lg）不同：这里是按钮 content/titleEdgeInsets 专用。
enum BearySpacing {
    static let iconTextGap: CGFloat = 6
    static let pillHorizontalInset: CGFloat = 12
    static let chipInsets = UIEdgeInsets(top: 7, left: 12, bottom: 7, right: 12) // beary-lint: allow
    static let wideHorizontalInset: CGFloat = 16
}

/// 桌面式断点（第十二轮第五轮第 3 项，#1424 同款判定）：仅 iPad 且宽 ≥821 才为真；
/// iPhone 横屏 932/852/844/926pt 也 ≥821，但仍走 iPhone 式全宽，不进 600 居中桌面态。
/// 宽度阈值保留作 iPad 窄屏/分屏的补充条件。内容列各页共用此入口，不再各写宽判定。
/// 注意：底 sheet／居中卡片等浮层仍各按 ≥821 限宽（iPhone 横屏限宽居中本来就合适），不走此入口。
/// N7（2026-12-05）：不断点改走 horizontalSizeClass，保留现状——22 个调用文件只传
/// view.bounds.width，改 size class 须把 traitCollection 穿过全部调用点；且分屏
/// 影响为无：宽 ≥821 已排除 1/3 与 1/2 分屏及侧拉，唯一能过宽门槛的分屏是
/// 13 寸 2/3（约 911pt），其 size class 为 regular，与现行判定结果一致。
enum BearyDesktop {
    static func isWide(_ width: CGFloat) -> Bool {
        UIDevice.current.userInterfaceIdiom == .pad && width >= 821
    }
}

/// 未进窗口时的宽度回退（N12）：窗口宽优先；无窗口时按当前 trait 取默认列宽
/// （regular 600／compact 375），不再读 UIScreen.main.bounds。
func bearyFallbackWidth(for view: UIView) -> CGFloat {
    if let windowWidth = view.window?.bounds.width, windowWidth > 0 { return windowWidth }
    return view.traitCollection.horizontalSizeClass == .regular ? 600 : 375
}

/// 三列网格格边长（九宫格／照片墙／个人页照片脚部共用）：主宽为 0 时回退到备用宽，
/// 再扣掉横向总边距（左右 inset＋格间间距），除以列数向下取整。
/// 边距按页传，不统一数值——九宫格 48（左右各 16＋两道 8），照片墙与脚部 56
/// （脚部左右各 20；照片墙 56 与本页布局 48 对不上，疑似从脚部抄来，本支只收公式、不改数值）。
func bearyGridSide(width: CGFloat, fallbackWidth: CGFloat, horizontalDeduction: CGFloat, columns: Int = 3) -> CGFloat {
    let widthValue = width > 0 ? width : fallbackWidth
    return floor((widthValue - horizontalDeduction) / CGFloat(columns))
}

/// 导航栏左返回钮（地图／星图两页共用）：有图用 icon_back 图、无图用「返回」文字；
/// 图标 fallback 口径只定这一处，两页不再各写一份 if/else。
enum BearyNavigation {
    static func backItem(target: Any?, action: Selector) -> UIBarButtonItem {
        if let backImage = BearyIconImages.image(named: "icon_back", pointSize: 24) {
            return UIBarButtonItem(image: backImage, style: .plain, target: target, action: action)
        }
        return UIBarButtonItem(title: NSLocalizedString("topbar.back", comment: ""), style: .plain, target: target, action: action)
    }
}

/// 阴影 token（视觉清单 Grok 项 2）：hairline 用于搜索框、callout；
/// raised 用于 FAB、新内容条、居中弹层、底 sheet。只改数值一档，
/// 不新增阴影层；弹层本身的两档数值（#519 视觉不变前提）本支不动。
enum BearyShadow {
    static func applyHairline(to layer: CALayer) {
        layer.shadowColor = BearySheetChrome.shadowColor
        layer.shadowOpacity = 0.08
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 1)
    }
    static func applyRaised(to layer: CALayer) {
        layer.shadowColor = BearySheetChrome.shadowColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 2)
    }
    /// 聚焦阴影（2026-11-07 微明度定版：聚焦态不再画蓝边，改走本档外阴影，
    /// 比 raised 强一档；与 applyRaised／applyHairline 同形）。
    static func applyFocused(to layer: CALayer) {
        layer.shadowColor = BearySheetChrome.shadowColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 4)
    }
}

/// 6-10 减动效门控 helper（全修批统一口径，签名固定）：调用点把
/// `animated: true` 改成 `animated: BearyMotion.animated(true)`；开启系统
/// 减动效时一律返回 false，present/dismiss 即瞬时落终值。
enum BearyMotion {
    static func animated(_ animated: Bool) -> Bool { UIAccessibility.isReduceMotionEnabled ? false : animated }
    /// 三档动效 token（规范 §6，第十轮定版）：micro 0.18s——按压、图标切换、
    /// 选中态、局部状态、数字淡变、图片 crossfade、chip 出入、点赞／收藏爆点；
    /// normal 0.26s——卡片展开、页面内位移、入场错峰、通用转场／模态、Toast
    /// 淡入淡出、列表新行、日历切换、下拉刷新、拖拽收尾弹簧；screen 0.38s——
    /// 页面进出、sheet 出现／消失、启动揭开、下拉刷新进入／收回、拒绝摇头、
    /// 表情 chip-in。弹簧阻尼统一 0.7。
    /// Pass 9 收口（2026-12-05）：三档之外不再新增时长；入场只保留一种——短淡入＋
    /// 上移 6–12pt（BearyEntranceConfig：0.26s／8pt／步进 0.03／封顶 0.24）。
    /// 仍在三档外的数值均为已定版例外，不收：按压按下 0.1s（Li 2026-11-21 定）、
    /// 解锁皇冠 0.8s（v32 定版）、视差进页 0.35s（Threads 实测，Li 2026-11-30 定）、
    /// 键盘跟随取系统通知时长、DM 命中行高亮 0.3s 进／0.6s 出（lint 放行 0.6）、
    /// 粒子爆点随机 0.45–0.72s、骨架扫光 1.5s 与三点 0.45s 循环、切日定向滑入 ±24pt
    /// （方向本身表意，改单向等于重设计）、随机卡换篇闪烁 0.09s（遮挡式换篇 blink，
    /// 翻倍即改手感）、解锁星光 0.6s（v32 定版同款）、定位高亮回落 0.6s（lint 放行）。
    /// 已收口：Toast／灯箱 0.25→normal、引导标题 0.3→normal、九宫格与交叉溶解
    /// 0.18→micro、拖拽收尾弹簧 0.30→normal、退出闪烁 0.14→micro、新行入场 -24→+8。
    static let micro: TimeInterval = 0.18
    static let normal: TimeInterval = 0.26
    static let screen: TimeInterval = 0.38
    static let springDamping: CGFloat = 0.7
    /// 弹簧动画统一入口：与 `UIView.animate(withDuration: normal, delay: 0,
    /// usingSpringWithDamping: springDamping, initialSpringVelocity: 0,
    /// options: [], animations:)` 同形；duration／options 不同时作参数传。
    static func springAnimate(duration: TimeInterval = normal, options: UIView.AnimationOptions = [], animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: springDamping, initialSpringVelocity: 0, options: options, animations: animations, completion: completion)
    }
    /// 局部状态动效统一时长（规格附录第 3 项已定）：开关、选中等小反馈取 micro。
    /// 拒绝摇头 0.38s 是拒绝动效、不是局部状态动效，不走本值。
    static let localStateDuration: TimeInterval = micro
    /// 通知卡片动画共用缓动曲线（三次贝塞尔 0.32/0.72 → 0.35/1）：错峰入场、
    /// 卡片展开、收起快照三处共用；曲线一改三处同改，防三段手感分裂。
    static let cardCurve = UICubicTimingParameters(controlPoint1: CGPoint(x: 0.32, y: 0.72), controlPoint2: CGPoint(x: 0.35, y: 1))
}

/// 116 数据填入动效共享版（Label 文字淡入）：换文字时同值不重播 →
/// 减动效／未进窗口直设终值 → 否则 alpha 0 再淡入到 1；纯显隐淡入
/// （无换文字）走同一形状，见 fadeIn。
enum BearyLabelFade {
    /// 换文字并淡入：同值不赋值不重播。
    static func setText(_ text: String?, on label: UILabel, duration: TimeInterval) {
        guard label.text != text else { return }
        label.text = text
        fadeIn(label, duration: duration)
    }

    /// 纯显隐淡入变体（无换文字）：已可见时不重播，只直设 alpha。
    static func fadeIn(_ view: UIView, duration: TimeInterval) {
        guard !UIAccessibility.isReduceMotionEnabled, view.window != nil else {
            view.alpha = 1
            return
        }
        view.alpha = 0
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            view.alpha = 1
        })
    }
}

/// 键盘遮挡滚动区的共享口径（原 Feedback／Login 两份 keyboardWillShow 近乎逐字相同）：
/// 先判键盘帧与输入框是否相交，再算重叠 bottom（键盘顶到视图底、扣安全区底），
/// duration／curve 取通知 userInfo，动画块里同时改 contentInset.bottom 与
/// verticalScrollIndicatorInsets.bottom。ComposerPickers 的 applyKeyboardFrame 与
/// EditProfile 的 setEditKeyboardInset 是变体（各留自己的 iPad／滚动部分），不在此合。
/// 私信页已改走 keyboardLayoutGuide，不动。
enum KeyboardInset {
    /// 键盘帧与输入框是否相交（空帧不算相交；浮动键盘停在中部未碰输入框时不垫）。
    static func overlaps(keyboardFrame: CGRect, inputFrame: CGRect) -> Bool {
        keyboardFrame.isEmpty == false && keyboardFrame.intersects(inputFrame)
    }

    /// 键盘与输入框重叠时应垫的 bottom inset；不重叠为 0。
    /// keyboardFrame／inputFrame 须已转到同一视图坐标（调用方 view.convert）。
    static func bottom(forKeyboardFrame keyboardFrame: CGRect, inputFrame: CGRect, in view: UIView) -> CGFloat {
        guard overlaps(keyboardFrame: keyboardFrame, inputFrame: inputFrame) else { return 0 }
        return max(0, view.bounds.maxY - view.safeAreaInsets.bottom - keyboardFrame.minY)
    }

    /// 按通知的系统时长／曲线，把 scrollView 两处 bottom inset 改到重叠量；
    /// inputFrame 为 nil（无当前输入框）时垫 0。additionalAnimations 在同一动画块内跑
    ///（如登录页把输入框滚到键盘上方 12pt）。
    static func apply(to scrollView: UIScrollView, keyboardFrame: CGRect, inputFrame: CGRect?, in view: UIView, note: Notification, additionalAnimations: (() -> Void)? = nil) {
        let bottom = inputFrame.map { Self.bottom(forKeyboardFrame: keyboardFrame, inputFrame: $0, in: view) } ?? 0
        animate(note: note) {
            scrollView.contentInset.bottom = bottom
            scrollView.verticalScrollIndicatorInsets.bottom = bottom
            additionalAnimations?()
        }
    }

    /// 带系统动画的复位（反馈页 keyboardWillHide 同款：时长／曲线取通知）。
    static func reset(_ scrollView: UIScrollView, note: Notification) {
        animate(note: note) {
            scrollView.contentInset.bottom = 0
            scrollView.verticalScrollIndicatorInsets.bottom = 0
        }
    }

    private static func animate(note: Notification, animations: @escaping () -> Void) {
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let curveRaw = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 0
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, UIView.AnimationOptions(rawValue: curveRaw << 16)], animations: animations)
    }
}

// MARK: - 登录成功／取消收尾共享

/// 登录成功／取消收尾共享（可复用资源第十六批第 5 项）：
/// 登录页 onLoggedIn 原在四处各写一套同一组收尾——解 arm → 关登录页 →
/// refreshMe 立新态 → 主线程跑各页后续动作；onCancelled 原在五处各写同一两行
/// （恢复原会话 → 关登录页）。各页差异只在三处，本 helper 不动它们：
/// - refreshMe 是否等 dismiss 完成再发：设置页／主登录路等，盲盒／许愿墙与 dismiss 并行；
/// - 邀请绑定 toast 的落点与时机：各页自己的 view／showToast／拼串／暂存；
/// - 后续动作（loadInitial／补投／意图消费／引导）作闭包传入。
/// 引导页上的登录变体（presentLoginOverOnboarding）时序不同——dismiss 不播动画、
/// 先写引导 seen、toast 暂存——不走本 helper 的成功收尾，只取消回调走 cancel(loginVC:)。
enum BearyLoginFinish {
    /// 登录成功收尾。followUp 在 refreshMe 回包后主线程跑，两入参为登录页带来的
    /// 邀请绑定原文与拼好的 toast 文案（无邀请绑定时两入参均为 nil；toast 文案
    /// 的 Plus 到期日补全在 refreshMe 回包后、currentUser 已立新态时算）。
    /// loginVC 已释放时只跳过 dismiss，其余三步照走（与原各页 `self?.dismiss` 为
    /// 空操作时 refreshMe 仍跑一致）。
    static func finish(
        loginVC: UIViewController?,
        referralText: String?,
        refreshAfterDismiss: Bool = false,
        followUp: @escaping (_ referralText: String?, _ toastText: String?) -> Void
    ) {
        SessionManager.shared.completeAccountAddSession()
        let refresh = {
            SessionManager.shared.refreshMe { _ in
                DispatchQueue.main.async {
                    let toastText: String?
                    if let text = referralText, !text.isEmpty {
                        toastText = BearyReferralFeedback.toastText(base: text, plusUntil: SessionManager.shared.currentUser?.plusUntil)
                    } else {
                        toastText = nil
                    }
                    followUp(referralText, toastText)
                }
            }
        }
        guard let loginVC = loginVC else {
            refresh()
            return
        }
        if refreshAfterDismiss {
            loginVC.dismiss(animated: BearyMotion.animated(true), completion: refresh)
        } else {
            loginVC.dismiss(animated: BearyMotion.animated(true), completion: nil)
            refresh()
        }
    }

    /// 登录取消收尾：恢复原会话（未 arm 时空操作）→ 关登录页。
    /// loginVC 已释放时只跳过 dismiss，恢复照走。
    static func cancel(loginVC: UIViewController?) {
        SessionManager.shared.cancelAccountAddSession()
        loginVC?.dismiss(animated: BearyMotion.animated(true), completion: nil)
    }
}

/// 新卡片入场统一配置（审计 r16 第 10 项，Li 定版 2026-11-06，规范 §6）：
/// 首屏／筛子切换 60ms 步进、8pt 上移；分页追加 30ms 步进、8pt 上移；
/// motion.normal 0.26s、封顶 0.24s、可交互。广场（BearyFeedViewController.
/// staggerFadeCells）与时间线（BearyTimelineViewController willDisplay
/// M2 块）两处共用；减动效时调用方不播。
/// 分页档 30ms／8pt（2026-11-11 定版）；切日 N3 行仍走
/// 旧 0.03s／6pt（见时间线 N3 注释），不在本配置内。
/// 骨架交接：数据到达后骨架 0.26s 交叉溶解淡出，内容随即按首屏档错峰进入。
enum BearyEntranceConfig {
    enum Kind {
        case firstLoad
        case pagination
    }
    static let duration: TimeInterval = BearyMotion.normal
    static let maxDelay: TimeInterval = 0.24
    static func delayStep(for kind: Kind) -> TimeInterval {
        switch kind {
        case .firstLoad: return 0.06
        case .pagination: return 0.03
        }
    }
    static func yOffset(for kind: Kind) -> CGFloat {
        switch kind {
        case .firstLoad: return 8
        case .pagination: return 8
        }
    }
    static func delay(for kind: Kind, order: Int) -> TimeInterval {
        min(Double(order) * delayStep(for: kind), maxDelay)
    }
}

/// 视口锚点恢复共用数学（可复用资源第十六批第 1 项）：
/// 详情返回五处（广场／搜索／照片墙／标签／时间线）与重渲染恢复两处
/// （标签整表 reload、许愿墙）原先各写一套相同的钳制——行顶减视口偏移、
/// ±1pt 守卫、钳到 [-topInset, max(…, contentSize - bounds + bottomInset)]。
/// 锚点捕获（首可见行／首可见愿望）与已删回落各留自己的，不进本 helper。
enum BearyScrollAnchor {
    /// 行顶放到视口偏移处后的钳制偏移 y。
    /// - Parameters:
    ///   - scrollView: 要恢复滚动位置的滚动视图。
    ///   - rowTop: 行顶在内容坐标系里的 y（tableView rectForRow origin.y／
    ///     行视图 convert 后 frame.minY／collectionView layoutAttributes frame.minY）。
    ///   - viewportOffset: 行顶相对视口顶的目标偏移（详情打开时记下的值）。
    ///   - contentInset: 钳制用的内边距——详情返回传 scrollView.contentInset，
    ///     重渲染恢复传 scrollView.adjustedContentInset（与原地行为一致）。
    static func clampedOffsetY(in scrollView: UIScrollView, rowTop: CGFloat, viewportOffset: CGFloat, contentInset: UIEdgeInsets) -> CGFloat {
        let targetY = rowTop - viewportOffset
        let minY = -contentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + contentInset.bottom)
        return min(max(targetY, minY), maxY)
    }

    /// 详情关闭时把该行放回打开时的视口位置；已在原位（±1pt）时不动（x 置 0）。
    static func restoreDetailReturn(in scrollView: UIScrollView, rowTop: CGFloat, viewportOffset: CGFloat) {
        let targetY = rowTop - viewportOffset
        guard abs(targetY - scrollView.contentOffset.y) >= 1 else { return }
        scrollView.contentOffset = CGPoint(x: 0, y: clampedOffsetY(in: scrollView, rowTop: rowTop, viewportOffset: viewportOffset, contentInset: scrollView.contentInset))
    }
}

// MARK: - Sheet/居中模态统一口径（B 批）

/// 底 sheet 与居中模态的共享 chrome：顶部圆角固定 38pt（2026-11-30 Li 定，Threads 实测值）、抓手 40×4（顶距 10、圆角 2）、
/// 遮罩 scrim 0.45。B 批前四处各写各的数值（恰好同值），改一处即全跟走，防再分裂。
/// 2026-10-28 Li 令：回应 Sheet 与草稿箱 Sheet 统一走本 chrome（此前草稿箱遮罩全透明、
/// 回应 Sheet 圆角 22 / 抓手 38×4 的例外一律撤销）；遮罩出现时 0.26s 淡入。
/// 注意：CenteredModal 旧值 UIColor(white: 0, alpha: 0.45) 与 scrimColor 等值
/// （scrim 本就是 white 0，withAlphaComponent 只换 alpha），改写后视觉不变。
/// 面板阴影（2026-11-01 清理批：此前各面板自写两组数值，现统一于此，视觉不变）：
/// 底 sheet（手机布局、Composer 底 sheet、草稿箱 sheet）0.22 / radius 16 / offset (0, -12)。
/// CALayer radius 取 CSS blur 一半（网页 32 → 16），不要照 CSS 值直写。
/// 注意（2026-11-02 样式定版第 2 组，Li 定）：旧 0.30 / radius 30 / offset (0, 24) 档
/// 已废弃并删除——@ 选人 iPad 卡片改走 raised（BearyShadow.applyRaised），
/// 草稿箱 sheet 改走底 sheet 档；居中卡片此前已走 raised（见 BearyCenteredModal），不变。
enum BearySheetChrome {
    /// 底 sheet 顶圆角固定 38pt（2026-11-30 Li 定，Threads 发帖 sheet 实测 38.1pt；
    /// 2026-11-27“跟屏幕圆角一致、iPhone 17 Pro 62pt”口径作废——Threads 用的就是
    /// iOS 26 系统 sheet 默认圆角 38pt，不是屏幕圆角）。
    /// 45pt 是整像素阈值法的测量偏差（亚像素边缘拟合 R=114.3px=38.1pt，RMS 1.26px；
    /// 45pt 拟合 RMS 9.89px）。机型查表与 _displayCornerRadius 探针口径随 62pt 一并作废，
    /// 不再机型查表，全机型固定 38pt（iOS 26 以下 20pt 分支随查表作废）。
    static var topCornerRadius: CGFloat { 38 }

    static let grabberWidth: CGFloat = 40
    static let grabberHeight: CGFloat = 4
    static let grabberTop: CGFloat = 10
    static let grabberCornerRadius: CGFloat = 2
    /// 列表式底部 sheet 统一间距（2026-11-18 定，时间线筛选 sheet 起，见规范 §1）：
    /// 行上下内边距 8、顶留白 6、底留白 10、行内元素间距 8、无分隔线。
    /// 只适用于纯选项列表型 sheet（时间线筛选、标签、快照、上传方式、@ 选人）；
    /// 抓手本身仍走 grabberTop 10 的通用 chrome——列表 sheet 的顶留白 6
    /// 指抓手到 sheet 顶边的距离，调用方按本值约束抓手顶，不改 grabberTop。
    static let listRowVerticalPadding: CGFloat = 8
    static let listTopPadding: CGFloat = 6
    static let listBottomPadding: CGFloat = 10
    static let listRowElementSpacing: CGFloat = 8
    static let scrimAlpha: CGFloat = 0.45
    static var scrimColor: UIColor { BearyColors.scrim.withAlphaComponent(scrimAlpha) }
    static var shadowColor: CGColor { UIColor.black.cgColor }
}

// MARK: - sheet 内滚动视图钉位（第九遍扫查第 3 条）

/// sheet 内滚动视图的标准钉位（原 Input／Location／Tag／Announcement 四份逐字相同）：
/// scrollView 上／左／右钉容器 view、底边取调用方传入的约束；内容列上／下／左／右钉
/// scrollView 的 contentLayoutGuide、宽钉 frameLayoutGuide。
/// 底边由调用方传入——贴按钮组顶边的三处（Input／Tag／Announcement）带 999 优先级
/// （容器封顶压短时先断底边、保按钮可见），LocationPicker 直钉 view.bottom。
/// 只收钉位，不动各页抓手／标题等其余约束。
enum SheetScrollPin {
    static func pin(scrollView: UIScrollView, contentView: UIView, in container: UIView, bottom: NSLayoutConstraint) {
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bottom,

            contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
        ])
    }
}

// MARK: - 抓手拖动统一口径（2026-10-30 抓手批）

/// 抓手热区透传视图：透明覆盖在抓手行上方时，只把 passthroughView
/// （如右上角关闭钮）那一块的触摸放过去，其余触摸归自己（挂在其上的
/// pan 手势接管）。视觉不动：本视图自身不画任何东西。
final class BearyGrabHitView: UIView {
    weak var passthroughView: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let target = passthroughView, let parent = superview {
            let pointInParent = convert(point, to: parent)
            if target.frame.contains(pointInParent) { return nil }
        }
        return super.hitTest(point, with: event)
    }
}

/// 审计第 9 项：滚动取消共享类——抽取首页（BearyFeedTableView）、个人页
/// （BearyProfileTableView）已有的滚动取消策略。背景：滚动容器 delaysContentTouches=false 时，UIKit 默认
/// touchesShouldCancel 对 UIControl 返回 false，从按钮上起滑时按钮会一直占住
/// 触摸、滚动视图抢不到 pan；返回 true 则拖动时按钮收到 touchCancel（各页已有的
/// touchCancel 回弹/复位照常走），点按不动仍走 touchUpInside。
/// 普通按钮一律取消；输入框（UITextField/UITextView）保留各自处理（不取消，
/// 避免打断光标/选区/键盘交互——搜索页与选人页的输入框本就不在滚动区内，
/// 此处是防御性口径，防以后移入滚动区时行为突变）；其余控件走系统默认。
final class BearyCancellableScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        if view is UITextField || view is UITextView { return false }
        if view is UIButton { return true }
        return super.touchesShouldCancel(in: view)
    }
}

/// 抓手跟手位移统一口径：下滑 80pt 以内原样跟手，超过 80pt 后阻尼渐增
///（橡皮筋：多拖的距离按渐减比例跟进，拖得越远、单位距离跟进越少，
/// 额外跟进量封顶约 120pt；2026-11-17 Li 定，弹窗拒绝手感统一——
/// 拉抓手要有阻力感）；上滑不动（不扩高、不关闭、也不上浮，弹窗始终贴底，
/// 往上拉底部不再空出来）。
/// 2026-11-19 改：此前上滑按 0.25 阻尼跟手微移、上限 24pt，弹窗上浮脱底、
/// 底部露出一截遮罩后页面，Li 截图报“往上拉时底部会空出来”。
enum BearySheetDrag {
    /// 下滑关闭阈值（规范 §6：拖动关闭统一位移 ＞80pt，与
    /// BearyBottomSheet.dismissDistance 同值）。
    static let dismissDistance: CGFloat = 80
    /// 超阈值橡皮筋常数：超过 80pt 后额外跟进量 = 120x／(120＋x)，
    /// x 为超阈值多拖的距离；x 越大、单位距离跟进越少，额外跟进渐近 120pt。
    static let overshootRubberBand: CGFloat = 120

    static func offset(for translationY: CGFloat) -> CGFloat {
        if translationY >= 0 {
            if translationY <= dismissDistance { return translationY }
            let extra = translationY - dismissDistance
            return dismissDistance + overshootRubberBand * extra / (overshootRubberBand + extra)
        }
        return 0
    }

    /// 审计第 14 项：拖动进度到遮罩透明度的统一映射——与登录弹窗
    /// （BearyLoginSheet 抓手拖动）原口径一致：下滑位移占
    /// 面板高比例线性变淡，上滑/未拖动时保持 1；面板高 ≤0 时返回 1，
    /// 避免除零。拖动面板的各处 .changed 与取消恢复均走此函数。
    static func scrimAlpha(forDragOffset offset: CGFloat, sheetHeight: CGFloat) -> CGFloat {
        guard sheetHeight > 0 else { return 1 }
        return max(0, 1 - max(0, offset) / sheetHeight)
    }

    /// 拖拽收尾统一弹簧初速度（规格 §6：快甩松手把手势结束速度归一化后传
    /// initialSpringVelocity，慢拖为 0）：回弹从 offset 回 0，动画方向与拖动
    /// 方向相反，故沿动画方向的速度为 -velocity，再按行程归一化（UIKit 口径：
    /// 1.0 = 一秒走完全部行程）；慢拖速度小、算出值自然接近 0；行程 ≤1pt
    /// 时归 0；行程极小而速度大时封顶 ±2，防弹簧冲过头。取消/失败无有效
    /// 松手速度，调用方传 0。
    static func restoreSpringVelocity(velocity: CGFloat, offset: CGFloat) -> CGFloat {
        guard abs(offset) > 1 else { return 0 }
        return max(-2, min(2, -velocity / offset))
    }
}

// MARK: - 液态玻璃（与 SceneDelegate.makeGlassView 同配方，勿另起 tint）

/// 玻璃适用范围 Token（视觉清单第 12 项）：系统材质（UIGlassEffect /
/// systemMaterial 降级）只允许在栏与菜单区域使用——顶栏、底栏衬底、顶栏内
/// 登录 pill、菜单卡（BearyGlass.effectView）、私信聊天页输入条＋输入框盒子
/// （Li 2026-11-30 定：跟 Muse 输入栏一样的系统液态玻璃；条整条玻璃、
/// 盒子另落一块玻璃，列表从条底伸上来透出来）——以及底部弹窗（Li 2026-11-25 新定：
/// 底部弹窗要不带颜色的液态玻璃效果，覆盖本条对弹窗的限制；2026-11-27 修：
/// 弹窗背板改走 .systemUltraThinMaterial（无色、无亮面），盖住系统液态玻璃
/// 自带的颜色与上下亮边，见 BearySystemSheet.installGlassBackdrop）。
/// 其余窗口 / 弹窗 / Toast / 浮动按钮
/// 一律不用系统材质，改走实色底（见各调用点注释）。
/// 注意：本令推翻 Li 2026-10-26“所有窗口弹窗与全 App 按钮都用官方玻璃”
/// 的旧令，可逆——恢复旧令 = 把本支删掉的玻璃背板原样贴回（见 PR 描述清单）。
/// 本 Token 为口径声明 + 调用点收敛，不拦编译；新增玻璃调用点须先对上本表。
/// 玻璃配方唯一口径：iOS 26+ 为 UIGlassEffect，低版本降级系统毛玻璃；
/// tint 只用两档：中性 bg 52%（与顶栏/底栏同款）、主操作橙（顶栏登录 pill 同款）。
/// SceneDelegate.makeGlassView 与本 helper 同配方，调用点按需任选其一，不新增配方。
/// 部署目标 iOS 15.0：分支内 #available 兜底，不抬部署目标，不引新依赖。
/// 例外（Li 2026-11-02 批准）：登录底 sheet 弹窗（BearyLoginSheet）是最早一例，
/// 用本配方中性玻璃（顶栏同款）；2026-11-25 起该口径扩至全部底部弹窗。
/// 不要把底部弹窗的玻璃“统一”回实色底，其余窗口/弹窗仍走实色底。
enum BearyGlass {
    static func effectView(tint: UIColor? = nil) -> UIVisualEffectView {
        // M1+M8 减弱透明度：回退实色——有 tint 时取 tint 的不透明版
        //（栏＝实色 bg＝surface0；登录 pill＝实色 ink），无 tint 时取 surface1；
        // UIVisualEffectView(effect: nil) 只剩 contentView 实色底，不再模糊。
        if UIAccessibility.isReduceTransparencyEnabled {
            let view = UIVisualEffectView(effect: nil)
            if let tint = tint {
                view.contentView.backgroundColor = UIColor { t in tint.resolvedColor(with: t).withAlphaComponent(1) }
            } else {
                view.contentView.backgroundColor = BearyColors.surface1
            }
            view.isUserInteractionEnabled = false
            return view
        }
        let view: UIVisualEffectView
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect()
            effect.tintColor = tint
            view = UIVisualEffectView(effect: effect)
        } else {
            view = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
            view.contentView.backgroundColor = tint
        }
        // 撤回批（2026-10-27，76 包死钮根因）：UIVisualEffectView 默认可交互，命中测试
        // 落在玻璃层上即吞掉触摸；经此 helper 出来的玻璃一律只做视觉（栏衬底与栏内按钮玻璃），
        // 触摸由上层内容/按钮本体接管，故永不参与触摸。
        view.isUserInteractionEnabled = false
        return view
    }

    /// 中性玻璃 tint：bg 52%（顶栏/底栏同款）。
    static var neutralTint: UIColor { BearyColors.alpha(BearyColors.bg, 0.52) }
}

/// 渐进模糊（规范 §6 滚动交界）：毛玻璃＋渐变遮罩，模糊从贴体处最强、向内容方向渐弱至透明。
/// 强度取轻量（超薄材质，内容隐约可见、不断层；2026-11-19 起不用液态玻璃——
/// 无 tint 的 UIGlassEffect 在深色下自带亮面、整条垫片泛白，见本类 init 注释）。
/// 现行只剩底栏一处垫片（.up）：自屏幕底缘向上整高平滑渐变，底部满强度、顶端完全透明
/// （2026-11-14 Li 定；此前满强度保持到距顶边 12pt 处再淡，整块均匀厚模糊，见 #903）。
/// 其余 10 处垫片已随 125 移除，不再新增。
/// 垫片永不拦截触摸（与 BearyGlass 同口径）；遮罩只用白／透明，不缓存主题色；
/// 尺寸变化（转屏／大字号）时 layoutSubviews 重算遮罩，不依赖调用点手动刷新。
/// 124 实证（iOS 27 真机）：渐变遮罩绝不能直接挂毛玻璃自己身上——layer.mask 不裁
/// UIVisualEffectView 的 backdrop 模糊，垫片整块硬边显示（顶栏条／底栏条／FAB 方块）；
/// 本类改普通容器包毛玻璃、遮罩挂容器层上，容器遮罩裁的是合成后的整棵子树，渐变才生效。
enum BearyProgressiveBlur {
    /// 垫片顶缘在衬底顶沿上方的距离（规范 8–20pt，统一取 12）；不再是渐变带宽——
    /// 渐变现为整高平滑过渡（2026-11-14 Li 定）。
    static let band: CGFloat = 12

    enum Fade {
        /// 贴体边在下、向上方内容渐弱（底栏的上沿）。现行唯一方向。
        case up
    }

    static func pad(fade: Fade) -> BearyProgressiveBlurView {
        BearyProgressiveBlurView(fade: fade)
    }
}

/// 渐进模糊垫片：普通容器 UIView 包一层毛玻璃，渐变遮罩挂容器层上。
/// 结构不可改回毛玻璃子类（见上方 124 实证：遮罩挂毛玻璃身上不生效）。
final class BearyProgressiveBlurView: UIView {
    let fade: BearyProgressiveBlur.Fade
    private let maskLayer = CAGradientLayer()
    private let effectView: UIVisualEffectView

    init(fade: BearyProgressiveBlur.Fade) {
        self.fade = fade
        // 2026-11-19 Li 定：垫片只要纯渐变模糊、不带任何颜色。
        // 无 tint 的 UIGlassEffect 在深色下自带亮面、整条垫片泛白（iOS 27 实机），
        // 故全版本统一用 .systemUltraThinMaterial（随深浅自适应、无 tint、无亮面），
        // 与低版本分支及 init(coder:) 同口径；渐变遮罩与强度口径不动。
        let effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        effectView.isUserInteractionEnabled = false
        self.effectView = effectView
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        pinEffectView()
        layer.mask = maskLayer
    }

    required init?(coder: NSCoder) {
        self.fade = .up
        let effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        effectView.isUserInteractionEnabled = false
        self.effectView = effectView
        super.init(coder: coder)
        isUserInteractionEnabled = false
        pinEffectView()
        layer.mask = maskLayer
    }

    private func pinEffectView() {
        addSubview(effectView)
        effectView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        maskLayer.frame = bounds
        // 2026-11-14 Li 定：整高平滑渐变——底部满强度、向上渐弱、顶端完全透明；
        // 不再满强度保持到顶边 12pt 处再淡（那版整块均匀厚模糊，见 #903）。
        maskLayer.colors = [UIColor.white.cgColor, UIColor.clear.cgColor]
        maskLayer.locations = [0, 1]
        switch fade {
        case .up:
            maskLayer.type = .axial
            maskLayer.startPoint = CGPoint(x: 0.5, y: 1)
            maskLayer.endPoint = CGPoint(x: 0.5, y: 0)
        }
    }
}

/// 玻璃按钮：BearyHit44Button + 背部玻璃底。只换按钮底质，不动图标/文字/尺寸/44pt 热区；
/// 点亮色、描边、边框等上层样式一律不动。圆角取半高（44×44 图标钮为圆、宽钮为 pill 形，与预览一致）。
/// 玻璃视图插在 index 0，位于 imageView/titleLabel 之下；backgroundColor 必须保持 clear，
/// 否则实色底会盖住玻璃——转换点须同步把原实色底改 clear（边框/描边不动）。
/// 范围（视觉清单第 12 项）：本类只允许用在栏内按钮，唯一调用点是顶栏登录 pill；
/// 页内按钮一律不用本类（不用系统材质），不要再把它推广到全 App 按钮。
/// UIButton(type:) 在子类上调用仍走本类实例，现有 BearyHit44Button(type:) 调用点只改类名即可。
final class BearyGlassButton: BearyHit44Button {
    private var glassView: UIVisualEffectView?

    /// 玻璃 tint：默认中性 bg 52%；顶栏登录 pill 置 BearyColors.ink（2026-11-04 黑白灰，橙玻璃已删）。
    var glassTint: UIColor? = BearyGlass.neutralTint {
        didSet { rebuildGlass() }
    }

    private func rebuildGlass() {
        glassView?.removeFromSuperview()
        let gv = BearyGlass.effectView(tint: glassTint)
        gv.translatesAutoresizingMaskIntoConstraints = false
        insertSubview(gv, at: 0)
        NSLayoutConstraint.activate([
            gv.topAnchor.constraint(equalTo: topAnchor),
            gv.bottomAnchor.constraint(equalTo: bottomAnchor),
            gv.leadingAnchor.constraint(equalTo: leadingAnchor),
            gv.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        glassView = gv
        setNeedsLayout()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        rebuildGlass()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .clear
        rebuildGlass()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glassView?.layer.cornerRadius = bounds.height / 2
        glassView?.clipsToBounds = true
    }
}

// MARK: - 44pt 热区（B 组：只扩触摸帧，视觉帧一律不动）
// 口径（规格附录第 7 项已定）：默认优先扩到 44；排得很密的场景可例外不扩，
// 但默认仍扩到 44。扩热区逻辑本身不动。
// BearyHit44Button / BearyHit44SegmentedControl：point(inside:) 向外扩到至少 44x44，
// 小于 44 的轴按 (44-边长)/2 向两侧扩，已达 44 的轴不扩；不改约束、不改图标、不改布局。
// 先例：SceneDelegate 的 BearyHitExpandingButton（32 视觉扩 4pt 至 40）；本类是其通用版。
// final 已摘：BearyGlassButton 继承此类（玻璃批 CI 报错 inheritance from a final class 的修法；除继承外无其他影响）。
class BearyHit44Button: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx: CGFloat = bounds.width < 44 ? (44 - bounds.width) / 2 : 0
        let dy: CGFloat = bounds.height < 44 ? (44 - bounds.height) / 2 : 0
        if dx == 0 && dy == 0 { return super.point(inside: point, with: event) }
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }
}

final class BearyHit44SegmentedControl: UISegmentedControl {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx: CGFloat = bounds.width < 44 ? (44 - bounds.width) / 2 : 0
        let dy: CGFloat = bounds.height < 44 ? (44 - bounds.height) / 2 : 0
        if dx == 0 && dy == 0 { return super.point(inside: point, with: event) }
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }

    /// 底栏填色跟滑块（Li 2026-11-28 定）：手指在栏上拖动时的实时 x（控件坐标），
    /// 供 SceneDelegate 让填色跟着滑块走；手指离开／取消时回 nil（滑块回到已选段）。
    /// 只上报位置，不改控件自身的触摸与选中行为（super 照常调）；默认 nil，别的
    /// 调用点（如首页“广场／正在关注”分段器）不受影响。
    var trackingXChanged: ((CGFloat?) -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        if let x = touches.first?.location(in: self).x { trackingXChanged?(x) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        if let x = touches.first?.location(in: self).x { trackingXChanged?(x) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        trackingXChanged?(nil)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        trackingXChanged?(nil)
    }

    /// 重拍回调：点按已选段抬起时触发，传抬起落点的段号。
    /// 底栏重拍走这条——与 valueChanged 同一条 UIControl 触摸管线
    ///（beginTracking/endTracking），不依赖分段器上的 UITapGestureRecognizer
    /// 与 .touchDown 事件：分段器默认点按动作会抢手势识别、且不发 .touchDown
    ///（见 SceneDelegate bottomSegmentChanged 的 W6 注释），#457 起挂在分段器
    /// 上的那只重拍手势在真机上从不触发，touchDown 快照恒为 -1、守卫恒失败，
    /// 重拍自上线起就没通过。未设回调时（首页顶栏分段器）行为与原来完全一致。
    var onRetapCurrentSegment: ((Int) -> Void)?
    private var retapTouchDownIndex: Int = -1
    private var retapTouchDownLocation: CGPoint = .zero

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        retapTouchDownIndex = selectedSegmentIndex
        retapTouchDownLocation = touch.location(in: self)
        return super.beginTracking(touch, with: event)
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        super.endTracking(touch, with: event)
        guard let touch = touch else { return }
        let location = touch.location(in: self)
        guard bounds.width > 0, bounds.contains(location) else { return }
        // 只认点按：抬起位置离按下位置超过 10pt 视为拖动，不算重拍
        //（与 UITapGestureRecognizer 的位移容差同口径）。
        guard abs(location.x - retapTouchDownLocation.x) <= 10,
              abs(location.y - retapTouchDownLocation.y) <= 10 else { return }
        let count = max(1, numberOfSegments)
        let segmentWidth = bounds.width / CGFloat(count)
        let tapped = min(count - 1, max(0, Int(location.x / segmentWidth)))
        guard tapped == retapTouchDownIndex else { return }
        onRetapCurrentSegment?(tapped)
    }

    override func cancelTracking(with event: UIEvent?) {
        super.cancelTracking(with: event)
        retapTouchDownIndex = -1
    }
}

// MARK: - 离线连接状态与离线 outbox（数据同步审阅 #3）
// 幂等开关类（赞／藏／关注／置顶）在无网时落盘排队、联网后只发最后一次；
// 非幂等（删除／改资料）不进队，调用点直接 toast「无网络」且不改界面。
// 预检（isOffline）只是快路：监控首报到达前、或在途中断网时，
// 仍由各写点失败分支的 .network 分流兜底进队。

/// NWPathMonitor 驱动的在线状态：只在主线程读写；首次 path 回调前按在线算
/// （监控通常立即回第一次 path；误判由在途 .network 分流兜底）。
enum BearyConnectivity {
    private static let monitor = NWPathMonitor()
    private static var started = false
    private static var offline = false
    /// 首报是否已到；未到前按弱网保守处理（只拉缩略图），
    /// 与图片预热口径一致：绝不在 monitor 首报前按 Wi-Fi 放量。
    private static var pathKnown = false
    private static var onWiFi = false
    /// 低数据模式（isConstrained）：系统级省流信号，Wi-Fi 下也按弱网算。
    private static var constrained = false
    /// 离线→在线时回调一次（供 outbox 补发）；在线→离线不回调。
    static var onBecameOnline: (() -> Void)?

    static var isOffline: Bool {
        startIfNeeded()
        return offline
    }

    /// 弱网档：蜂窝、低数据模式、离线，或首报未到。只按系统信号分档，
    /// 不自己测速；只影响列表/详情的图片档位，点开大图仍拉原图。
    static var isWeakNetwork: Bool {
        startIfNeeded()
        return offline || !pathKnown || !onWiFi || constrained
    }

    /// 列表/详情是否只拉缩略图：流量节省程序开，或当前网络是弱网档，
    /// 或高画质图片设置不允许在当前网络拉原图。弱网档优先于该设置。
    static var shouldLoadThumbnailOnly: Bool {
        BearyDataSaver.isEnabled || isWeakNetwork || !BearyHiResImagePolicy.allowsOriginalOnCurrentNetwork
    }

    static func startIfNeeded() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { path in
            DispatchQueue.main.async {
                let nowOffline = path.status != .satisfied
                let wasOffline = offline
                offline = nowOffline
                pathKnown = true
                onWiFi = path.usesInterfaceType(.wifi)
                constrained = path.isConstrained
                if wasOffline && !nowOffline {
                    onBecameOnline?()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "beary.connectivity"))
    }
}

/// 离线 outbox：幂等开关类写意图的持久队列。
/// 文件 beary_offline_outbox_<accountId>.json，Application Support 目录，
/// DM 待发同款落盘口径（整文件 JSON、原子写）；同键只留最后一次
/// （key = kind + entryId／userId）。文件损坏时丢弃旧队、不阻塞。
/// 补发：在线变化或回前台时触发；逐条串行；收到任何服务端回包（成功或
/// HTTP／业务失败）即删条、继续下一条——服务端已裁决，重试无意义，
/// 界面以下次拉取为准对齐；只有传输层失败（.network）才保留并停链等下次。
enum BearyOfflineOutbox {
    struct QueuedWrite: Codable {
        var kind: String // like / bookmark / follow / pin
        var entryId: String?
        var userId: Int?
        var liked: Bool?
        var bookmarked: Bool?
        var followTarget: String? // following / mutual / followedBy / none
        var pinned: Bool?
        var enqueuedAtMs: Int
    }

    private enum FlushOutcome {
        case drop // 删条，继续下一条
        case keepStop // 保留，停链
    }

    private static var flushing = false

    /// 冷启动接线（SceneDelegate willConnectTo 调一次）：起监控，
    /// 离线→在线时自动补发。
    static func start() {
        BearyConnectivity.onBecameOnline = { BearyOfflineOutbox.flush() }
        BearyConnectivity.startIfNeeded()
    }

    static func enqueueLike(entryId: String, liked: Bool) {
        enqueue(QueuedWrite(kind: "like", entryId: entryId, userId: nil, liked: liked, bookmarked: nil, followTarget: nil, pinned: nil, enqueuedAtMs: nowMs()))
    }

    static func enqueueBookmark(entryId: String, bookmarked: Bool) {
        enqueue(QueuedWrite(kind: "bookmark", entryId: entryId, userId: nil, liked: nil, bookmarked: bookmarked, followTarget: nil, pinned: nil, enqueuedAtMs: nowMs()))
    }

    static func enqueueFollow(userId: Int, target: BearyFollowState) {
        let raw: String
        switch target {
        case .following: raw = "following"
        case .mutual: raw = "mutual"
        case .followedBy: raw = "followedBy"
        case .none: raw = "none"
        }
        enqueue(QueuedWrite(kind: "follow", entryId: nil, userId: userId, liked: nil, bookmarked: nil, followTarget: raw, pinned: nil, enqueuedAtMs: nowMs()))
    }

    static func enqueuePin(entryId: String, pinned: Bool) {
        enqueue(QueuedWrite(kind: "pin", entryId: entryId, userId: nil, liked: nil, bookmarked: nil, followTarget: nil, pinned: pinned, enqueuedAtMs: nowMs()))
    }

    static func flush() {
        guard !flushing else { return }
        guard !BearyConnectivity.isOffline,
              let accountId = SessionManager.shared.currentUser?.id else { return }
        let list = load(accountId: accountId)
        guard !list.isEmpty else { return }
        flushing = true
        flushNext(list, accountId: accountId)
    }

    // MARK: - 内部

    private static func nowMs() -> Int {
        Int(Date().timeIntervalSince1970 * 1000)
    }

    private static func key(of write: QueuedWrite) -> String {
        if let entryId = write.entryId { return write.kind + ":" + entryId }
        if let userId = write.userId { return write.kind + ":u\(userId)" }
        return write.kind
    }

    private static func fileURL(accountId: Int) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        }
        return base.appendingPathComponent("beary_offline_outbox_\(accountId).json")
    }

    private static func load(accountId: Int) -> [QueuedWrite] {
        guard let url = fileURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([QueuedWrite].self, from: data) else { return [] }
        return list
    }

    private static func save(_ list: [QueuedWrite], accountId: Int) {
        guard let url = fileURL(accountId: accountId),
              let data = try? JSONEncoder().encode(list) else { return }
        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    private static func enqueue(_ write: QueuedWrite) {
        guard let accountId = SessionManager.shared.currentUser?.id else { return }
        var list = load(accountId: accountId)
        list.removeAll(where: { key(of: $0) == key(of: write) })
        list.append(write)
        save(list, accountId: accountId)
    }

    private static func remove(_ write: QueuedWrite, accountId: Int) {
        var list = load(accountId: accountId)
        list.removeAll(where: { key(of: $0) == key(of: write) })
        save(list, accountId: accountId)
    }

    /// 逐条串行补发：remain 按入队时间排序。
    private static func flushNext(_ remain: [QueuedWrite], accountId: Int) {
        guard let first = remain.first else {
            flushing = false
            return
        }
        let rest = Array(remain.dropFirst())
        send(first) { outcome in
            DispatchQueue.main.async {
                switch outcome {
                case .drop:
                    remove(first, accountId: accountId)
                    flushNext(rest, accountId: accountId)
                case .keepStop:
                    flushing = false
                }
            }
        }
    }

    /// 发一条：任何服务端回包（成功或 HTTP／业务失败）都算已裁决→删条；
    /// 只有传输层失败（.network）保留→停链等下次。
    private static func send(_ write: QueuedWrite, completion: @escaping (FlushOutcome) -> Void) {
        switch write.kind {
        case "like":
            guard let entryId = write.entryId, let liked = write.liked else { completion(.drop); return }
            BearyAPI.shared.toggleLike(id: entryId, liked: liked) { result in
                completion(outcome(of: result))
            }
        case "bookmark":
            guard let entryId = write.entryId, let target = write.bookmarked else { completion(.drop); return }
            // 收藏是盲 toggle：先拉一次当前态，已是目标态即不用发。
            BearyAPI.shared.fetchEntry(id: entryId) { fetch in
                switch fetch {
                case .success(let entry):
                    if entry.bookmarkedByMe == target { completion(.drop); return }
                    BearyAPI.shared.toggleBookmark(id: entryId) { result in
                        completion(outcome(of: result))
                    }
                case .failure(let err):
                    completion(outcome(of: Result<Entry, APIError>.failure(err)))
                }
            }
        case "follow":
            guard let userId = write.userId, let raw = write.followTarget else { completion(.drop); return }
            if raw == "following" || raw == "mutual" {
                BearyAPI.shared.followFriend(userId: userId) { result in completion(outcome(of: result)) }
            } else {
                BearyAPI.shared.unfollowFriend(userId: userId) { result in completion(outcome(of: result)) }
            }
        case "pin":
            guard let entryId = write.entryId, let pinned = write.pinned else { completion(.drop); return }
            if pinned {
                BearyAPI.shared.pinEntry(id: entryId) { result in completion(outcome(of: result)) }
            } else {
                BearyAPI.shared.unpinEntry(id: entryId) { result in completion(outcome(of: result)) }
            }
        default:
            completion(.drop)
        }
    }

    private static func outcome<T>(of result: Result<T, APIError>) -> FlushOutcome {
        switch result {
        case .success: return .drop
        case .failure(let err):
            if case .network = err { return .keepStop }
            return .drop
        }
    }
}


// MARK: - 回滚前复核（数据同步审阅 #6）
// 乐观写失败后、回滚前拉一次实体：若服务端态等于用户意图，说明写操作
// 其实已落地（回包丢了、或另一设备已按同一意图写过），静默保留成功态，
// 不回滚、不提示；否则按原样回滚＋失败反馈。只用于非 401 失败；
// 401 走登录门，不复核。复核本身失败（拉取失败、或服务端态不等于意图）
// 一律走回滚分支，不多弹提示。
enum BearyRollbackRefetch {
    /// fetch 拉实体；matches 判断服务端态是否等于用户意图。
    /// 相等时 completion 带服务端值（调用点静默保留成功态）；
    /// 否则 completion 带 nil（调用点按原样回滚＋失败反馈）。
    static func refetch<T>(fetch: @escaping (@escaping (Result<T, APIError>) -> Void) -> Void,
                           matches: @escaping (T) -> Bool,
                           completion: @escaping (T?) -> Void) {
        fetch { result in
            DispatchQueue.main.async {
                if case .success(let value) = result, matches(value) {
                    completion(value)
                } else {
                    completion(nil)
                }
            }
        }
    }
}

// MARK: - 标签 chip 小工厂（卡片与编辑器共用）

/// 标签 chip 基础样式：13pt、gray 字色、无底；
/// 圆角／内边距／标题后缀／动作为参数，按钮类型由调用方给
/// （卡片 UIButton、编辑器 BearyHit44Button）。
/// 卡片 28 高内联尺寸与编辑器按下标移除各留自己的。
enum BearyTagChip {
    static func make(
        tag: String,
        cornerRadius: CGFloat,
        contentInsets: UIEdgeInsets,
        titleSuffix: String = "",
        target: Any?,
        action: Selector,
        makeButton: () -> UIButton = { UIButton(type: .system) }
    ) -> UIButton {
        let chip = makeButton()
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.setTitle("#" + tag + titleSuffix, for: .normal)
        chip.titleLabel?.font = BearyDynamicType.secondaryFont()
        chip.setTitleColor(BearyColors.gray, for: .normal)
        chip.backgroundColor = .clear
        chip.layer.cornerRadius = cornerRadius
        chip.contentEdgeInsets = contentInsets
        chip.addTarget(target, action: action, for: .touchUpInside)
        return chip
    }
}

// MARK: - 图片地址

// MARK: - 乐观写点超时待定态（数据同步审阅 #2）
// 口径（Li 2026-11-28 定，取代 2026-10-28“先行期间不半透明”）：写请求
// 800ms 内无待定态——点按瞬间仍是最终态；超 800ms 未确认才把目标控件
// 轻微变淡（alpha 0.55），不加 spinner、不禁用按钮、不拦点按；确认后恢复。
// 引用计数：同一控件多路写点并发时只在全部结束时恢复。只在主线程调用。
// 恢复只碰自己变淡的态：期间被置成禁用态（alpha 0.4）等不恢复、不覆盖。
enum BearyPendingVisual {
    private final class State {
        var count = 0
        var workItem: DispatchWorkItem?
        deinit { workItem?.cancel() }
    }

    private static var stateKey: UInt8 = 0

    private static func state(for view: UIView) -> State {
        if let existing = objc_getAssociatedObject(view, &stateKey) as? State { return existing }
        let created = State()
        objc_setAssociatedObject(view, &stateKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }

    /// 开始一次待定：800ms 后仍未结束，把 view 变淡到 0.55。
    static func begin(for view: UIView) {
        let state = state(for: view)
        state.count += 1
        guard state.count == 1 else { return }
        let item = DispatchWorkItem { [weak view] in
            guard let view = view else { return }
            // 只在仍为全不透明时变淡；已是禁用态（0.4）等不覆盖。
            if view.alpha == 1.0 { view.alpha = 0.55 }
        }
        state.workItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    /// 结束一次待定：计数归零时取消未触发的延迟，恢复 alpha。
    /// 结算与代次守卫丢弃两条路都要调；控件已释放时状态随之释放，无需调。
    static func end(for view: UIView) {
        guard let state = objc_getAssociatedObject(view, &stateKey) as? State else { return }
        state.count = max(0, state.count - 1)
        guard state.count == 0 else { return }
        state.workItem?.cancel()
        state.workItem = nil
        // 只恢复自己变淡的态；期间被置成禁用态（0.4）等不碰。
        if view.alpha == 0.55 { view.alpha = 1.0 }
    }
}

enum BearyImageURLs {
    static let base = "https://teddyhn.com"

    /// D4-App 头像/封面 URL 白名单（纵深防御；服务端现行只下发站内路径
    /// /beary/api/users/:id/avatar|cover，资料更新接口也只接受 data: 图片、
    /// 已拒绝外链 URL，本白名单不改变任何正常路径）。
    /// 放行口径 = teddyhn.com 系：主域 teddyhn.com（含头像/封面/日记图）
    /// 与全部 *.teddyhn.com 子域（含图片 CDN img.teddyhn.com、www）。
    /// 严格后缀匹配，绝不用 contains：evilteddyhn.com、teddyhn.com.evil.com、
    /// teddyhn.com@evil.com（URL.host 解析后为 evil.com）一律拒绝。
    /// host 比对前统一小写，URL.host 本身已做大小写规范化，此处再兜底一次。
    static func isAllowedImageHost(_ host: String?) -> Bool {
        guard let h = host?.lowercased(), !h.isEmpty else { return false }
        return h == "teddyhn.com" || h.hasSuffix(".teddyhn.com")
    }

    /// 日记图：key 是 R2 key（含 /）；thumb=true 取 key+'_t' 缩略图。
    static func imageURL(key: String, thumb: Bool) -> URL? {
        let full = thumb ? (key + "_t") : key
        let encoded = full.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? full
        return URL(string: base + "/beary/api/images/" + encoded)
    }

    /// 头像/封面：服务端给的是 /beary/api/users/:id/avatar?v=N 这样的路径，拼域名；
    /// 已是完整 URL 时只放行白名单 https 地址，非白名单一律返回 nil，
    /// 调用方随即走占位（首字母/空图），不发起请求、不进缓存、不亮失败态。
    /// 其他 scheme（data:/javascript:/file:/blob: 等）一律拒绝：data: 头像
    /// 由上传接口处理，不走本函数；旧版把 data: 拼成站内 URL 的旁路就此堵住。
    /// 审计 A 批：入口只接受 https://，http:// 明文直接拒绝（ATS 兜底之外
    /// 再加代码层约束；站内相对路径与本域拼接路径不受影响）。
    static func avatarURL(_ path: String?) -> URL? {
        guard let p = path, !p.isEmpty else { return nil }
        let lower = p.lowercased()
        if lower.hasPrefix("https://") {
            guard let url = URL(string: p), isAllowedImageHost(url.host) else { return nil }
            return url
        }
        if let colon = p.firstIndex(of: ":") {
            let schemePart = p[..<colon]
            if !schemePart.contains("/") {
                return nil
            }
        }
        if p.hasPrefix("/") { return URL(string: base + p) }
        return URL(string: base + "/" + p)
    }
}

// MARK: - 图片加载（内存缓存 + 取消旧任务）

/// 图片加载失败原因（F10：透传给各页放重试 UI；.cancelled 是复用/换图
/// 时的正常取消，调用方不得当成失败出重试 UI）。
enum BearyImageLoadError: Error {
    case network(Error)
    case invalidData
    case cancelled
}

/// D4-App 图片重定向守门：BearyImageLoader 默认会话的 task delegate。
/// URLSession 默认自动跟随重定向，入口白名单（avatarURL）拦不住
/// teddyhn.com → 站外 的 302 跳转，故最终落地 host 也必须在白名单内。
/// 不跟随白名单外重定向时先 task.cancel() 再 completionHandler(nil)：
/// 只调 completionHandler(nil) 会把 3xx 响应当最终响应交付，调用方按
/// invalidData 亮重试；cancel 后走 .cancelled 分支，调用方按复用取消处理、
/// 静默保留占位图，与入口拒绝的占位行为一致。
/// 单独成类而不让 BearyImageLoader 自己当 delegate：init 内 self 尚未
/// 完成初始化，不能把 self 传给 URLSession；单例守门无状态，不改缓存与解码。
/// 注意：注入自定义 session 的 BearyImageLoader 不走本守门（仓内现无注入
/// 调用点，唯一入口是 shared 默认会话）。
final class BearyImageRedirectGuard: NSObject, URLSessionTaskDelegate {
    static let shared = BearyImageRedirectGuard()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // 审计 A 批：重定向守卫补 scheme 校验——落地必须是 https，白名单 host +
        // 明文 http 一律不跟随（host 白名单本身不动）。
        guard let url = request.url, url.scheme?.lowercased() == "https",
              let host = url.host, BearyImageURLs.isAllowedImageHost(host) else {
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// 私密图片会话工厂（可复用第 10 项）：图片加载器（BearyImageLoader）与
/// 实况照片加载器（BearyLivePhotoLoader）共用的会话口径，两处原来各写一份。
/// 口径：URLSessionConfiguration.default + urlCache = nil + 重定向守门
/// BearyImageRedirectGuard.shared；只关 URLCache，不改 ephemeral——ephemeral
/// 会丢共享 cookie 存储，私密实况视频将 401。urlCache = nil 的原因：
/// URLCache 按 URL 裸键、不分账号，私密字节一旦进共享缓存，换号／退出后
/// 仍可能被直接命中而不走服务端可见性判定；两加载器自有按账号分桶的磁盘
/// 缓存，URLCache 层纯属多余且有跨账号漏读风险。
/// 每 host 并发数由调用方传（两处现行均为 6）。
/// BearyAPI 的专用会话（上传、dedicated）另有 cookie／delegate 配置，不走这里。
enum BearyPrivateImageSession {
    static func makeSession(maxConnectionsPerHost: Int) -> URLSession {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = maxConnectionsPerHost
        config.urlCache = nil
        // delegateQueue = nil 走系统串行队列，不改 dataTask 完成回调语义。
        return URLSession(configuration: config, delegate: BearyImageRedirectGuard.shared, delegateQueue: nil)
    }
}

/// 图片与实况两路磁盘缓存的单账号总盘点（第二批体验检查第 6 项）：
/// 此前图片桶（BearyImageCache）与实况桶（BearyLiveCache）各有自己的
/// 200MB 上限，单账号合计可占 400MB；现合并为单账号合计 200MB——
/// 两桶共用一个上限，超了按修改时间删最旧文件直至回落，不分桶删别人的文件。
/// 两加载器各自的触发逻辑（累计值、首写校准）不动，只把“枚举＋淘汰”这一步
/// 收敛到这里：淘汰决策永远用枚举出的真实总量，累计值只作触发依据。
enum BearyDiskCacheBudget {
    static let totalCapBytes: Int64 = 200 * 1024 * 1024
    static let imageDirName = "BearyImageCache"
    static let liveDirName = "BearyLiveCache"

    /// 磁盘缓存 TTL 24 小时：图片桶与实况桶同款口径（与服务端公开图
    /// Cache-Control public, max-age=86400 同口径——转私密后旧缓存至多
    /// 再活 24 小时，之后强制走网络、服务端按最新可见性判定）。
    static let maxAge: TimeInterval = 24 * 3600

    /// 两桶共用的写盘累计记账器（可复用资源第十四批第 1 项）：
    /// 图片桶与实况桶此前各有一份按桶累计字典＋首写校准＋越限判定＋
    /// 扫盘后写回，四处行文逐字同义、只差写回字段（图片桶／实况桶
    /// 各自的真实总量）与执行上下文（图片同步扫盘／实况 diskQueue
    /// 异步扫盘＋代次门）；记账这一步收进这里，两加载器各持一个实例
    /// ——两桶同名桶的累计值各自记，不可共用一个实例。本类只护累计值
    /// 字典本身；扫盘执行、锁范围与代次门仍归各加载器，行为一律不动
    ///（见各加载器 enforceDiskCacheCap 注释）。
    final class Tracker {

        private let lock = NSLock()

        private var totals: [String: Int64] = [:]

        /// 记一笔写入，返回是否需要扫盘与此前累计值是否已知。
        /// 本进程首写（累计值未知）时置为越限值并返回 needsScan=true，
        /// 迫使本次即枚举校准一次；已知时累计后越限才扫盘。
        func noteWritten(bucket: String, writtenDelta: Int64) -> (needsScan: Bool, hadKnownTotal: Bool) {
            lock.lock()

            defer { lock.unlock() }

            if let known = totals[bucket] {
                let tracked = known + writtenDelta

                totals[bucket] = tracked

                return (tracked > BearyDiskCacheBudget.totalCapBytes, true)
            }

            totals[bucket] = BearyDiskCacheBudget.totalCapBytes + 1

            return (true, false)
        }

        /// 扫盘成功后写回本桶淘汰后的真实总量；枚举失败时不调用，
        /// 累计值保持越限、下次写重试（两桶原口径一致）。
        func recordSwept(bucket: String, total: Int64) {
            lock.lock()

            defer { lock.unlock() }

            totals[bucket] = total
        }

        /// purgeAccount 删目录时累计值随之作废，下次写该桶时重新校准。
        func reset(bucket: String) {
            lock.lock()

            defer { lock.unlock() }

            totals[bucket] = nil
        }
    }

    private static func dirURL(name: String, bucket: String) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(name).appendingPathComponent(bucket)
    }

    private struct CacheEntry {
        let url: URL
        let size: Int64
        let mtime: Date
        /// 0 = 图片桶，1 = 实况桶。
        let dirIndex: Int
    }

    private static func enumerate(bucket: String) -> (entries: [CacheEntry], imageTotal: Int64, liveTotal: Int64, ok: Bool) {
        var entries: [CacheEntry] = []
        var totals: [Int64] = [0, 0]
        var ok = true
        for (index, name) in [imageDirName, liveDirName].enumerated() {
            guard let dir = dirURL(name: name, bucket: bucket) else { ok = false; continue }
            guard FileManager.default.fileExists(atPath: dir.path) else { continue }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
                // 目录存在但枚举失败：不静默低估，调用方凭 ok=false 保留越限累计值、下次写重试。
                ok = false
                continue
            }
            for fileName in names {
                let url = dir.appendingPathComponent(fileName)
                guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                      let size = values.fileSize, let mtime = values.contentModificationDate else { continue }
                entries.append(CacheEntry(url: url, size: Int64(size), mtime: mtime, dirIndex: index))
                totals[index] += Int64(size)
            }
        }
        return (entries, totals[0], totals[1], ok)
    }

    /// 两桶合计超限时删最旧文件直至回落；返回两桶各自淘汰后的真实总量。
    /// ok=false 表示某已存在目录枚举失败，总量不可信，调用方应保留越限累计值、下次写重试。
    static func enforceCombined(bucket: String) -> (imageTotal: Int64, liveTotal: Int64, ok: Bool) {
        let scanned = enumerate(bucket: bucket)
        guard scanned.ok else { return (scanned.imageTotal, scanned.liveTotal, false) }
        var total = scanned.imageTotal + scanned.liveTotal
        var imageTotal = scanned.imageTotal
        var liveTotal = scanned.liveTotal
        guard total > totalCapBytes else { return (imageTotal, liveTotal, true) }
        let sorted = scanned.entries.sorted { $0.mtime < $1.mtime }
        for entry in sorted {
            if total <= totalCapBytes { break }
            do {
                try FileManager.default.removeItem(at: entry.url)
                total -= entry.size
                if entry.dirIndex == 0 { imageTotal -= entry.size } else { liveTotal -= entry.size }
            } catch {
                // 删失败不扣账，累计值保持真实总量，下次越限再枚举重试。
            }
        }
        return (imageTotal, liveTotal, true)
    }
}

final class BearyImageLoader {
    static let shared = BearyImageLoader()

    /// 审计 22/23 项：内存条目（不只存图）。expiresAt 与 diskCacheMaxAge
    /// 同口径（24 小时，数值本身不动）：内存命中也要先验过期，过期即
    /// 视为未命中、不再像过去那样无时间戳直接返回。generation 为存入时
    /// 该账号桶的缓存代次：purge/evict 推进代次后，旧代次条目即使未被
    /// removeAllObjects 清掉（如写盘竞态中后落盘），命中时也被判失效。
    private final class MemoryImage {
        let image: UIImage
        let expiresAt: Date
        let generation: UInt64
        init(image: UIImage, expiresAt: Date, generation: UInt64) {
            self.image = image
            self.expiresAt = expiresAt
            self.generation = generation
        }
    }

    private let cache = NSCache<NSString, MemoryImage>()
    private let session: URLSession

    /// 审计 22/23 项：按账号桶的缓存代次。purgeAccount 与
    /// evictEntryImages（权限变化）推进对应桶代次；在途写入在落盘
    /// （内存 + 磁盘）前再次校验代次，代次已变即弃写不落盘。磁盘落盘的
    /// 校验与写入在 diskWriteLock 同一临界区内完成（见 writeDisk），
    /// purge 的代次推进与目录删除在同一锁内，两者互斥、窗口闭合。
    /// 切换账号不推进代次（旧桶磁盘保留、切回可复用，见 setAccount 注释）。
    private let generationLock = NSLock()
    private var generations: [String: UInt64] = [:]

    private func bucketName(_ bucket: Int?) -> String {
        bucket.map(String.init) ?? "guest"
    }

    private func generation(for bucket: Int?) -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[bucketName(bucket)] ?? 0
    }

    private func bumpGeneration(for bucket: Int?) {
        generationLock.lock()
        generations[bucketName(bucket), default: 0] += 1
        generationLock.unlock()
    }

    /// 审计 r1-images 第 2 项：逐出戳（URL 前缀 → 逐出后桶代次）。
    /// evict 按 URL 前缀记、purge 按桶前缀记；交付时核对，戳代次晚于
    /// 加载发起时代次即判定本加载发起后该 URL 被逐出。桶级代次本身
    /// 不作交付门控（见 finishDelivery）。条目为尽力而为的防御层：
    /// 网络支已有实时订阅快照兜底；满 512 条清库重记（逐出为低频
    /// 动作，在途加载存活极短，旧戳本就无意义）。
    private let evictionStampLock = NSLock()
    private var evictionStamps: [String: UInt64] = [:]

    private func recordEvictionStamps(prefixes: [String], bucket: Int?) {
        guard !prefixes.isEmpty else { return }
        let stampGeneration = generation(for: bucket)
        evictionStampLock.lock()
        if evictionStamps.count >= 512 { evictionStamps.removeAll() }
        for prefix in prefixes { evictionStamps[prefix] = stampGeneration }
        evictionStampLock.unlock()
    }

    private func isSuppressedByEviction(key: NSString, capturedGeneration: UInt64) -> Bool {
        let keyString = key as String
        evictionStampLock.lock()
        defer { evictionStampLock.unlock() }
        for (prefix, stampGeneration) in evictionStamps {
            if stampGeneration > capturedGeneration && keyString.hasPrefix(prefix) { return true }
        }
        return false
    }

    /// 内存命中（带条目）：过期或代次已变均视为未命中（并摘除该条目），不再
    /// 直接返回。调用方随后走磁盘/网络，磁盘支同样有 24 小时 TTL。
    /// 返回整条目（A5）：内存快路交付前须复核条目自带的到期时间，
    /// 只返回图拿不到它。
    private func cachedMemoryEntry(forKey key: NSString, bucket: Int?) -> MemoryImage? {
        guard let entry = cache.object(forKey: key) else { return nil }
        guard Date() < entry.expiresAt, entry.generation == generation(for: bucket) else {
            cache.removeObject(forKey: key)
            return nil
        }
        return entry
    }

    /// 内存写盘：代次已变即弃写（调用方在写前也已校验，本处为
    /// 最后一道屏障）。cost 口径与原 setObject 调用处一致（按像素计）。
    /// expiresAt 由调用方按来源传入（A5）：磁盘支沿用磁盘文件剩余 TTL，
    /// 不再无条件从“现在”重起 24 小时；网络支是刚写盘的新文件，传
    /// 现在 + 24 小时，与磁盘口径一致。
    private func storeMemory(_ img: UIImage, forKey key: NSString, bucket: Int?, generation: UInt64, expiresAt: Date) {
        guard generation == self.generation(for: bucket) else { return }
        let scale = img.scale
        let cost = max(Int(img.size.width * scale) * Int(img.size.height * scale), 1)
        let entry = MemoryImage(image: img, expiresAt: expiresAt, generation: generation)
        cache.setObject(entry, forKey: key, cost: cost)
    }

    /// 账号隔离 4 号：当前账号（容器 onUserChanged 写入）。缓存键与磁盘
    /// 目录均含该维度，未登录为 nil 时走 guest 桶，与任何账号桶互不命中。
    /// 第七轮 #6：NSLock 保护——loadDetailed 入口、后台预热与 setAccount
    /// 跨线程读写同一份账号 id，旧普通 var 在切号瞬间会读到新旧混杂值。
    private let accountLock = NSLock()
    private var _currentAccountId: Int?
    var currentAccountId: Int? {
        get {
            accountLock.lock()
            defer { accountLock.unlock() }
            return _currentAccountId
        }
        set {
            accountLock.lock()
            defer { accountLock.unlock() }
            _currentAccountId = newValue
        }
    }

    /// 账号隔离 4 号：切换账号桶。内存键与磁盘目录均含账号维度，
    /// 键一变旧账号条目即不可达（见 memoryKey），此处不再全清内存：
    /// 切回原账号时内存仍热、头像即画，不再每次切号都从头加载；
    /// 内存占用仍受 NSCache cost/count 上限约束。旧账号磁盘目录保留
    ///（切回可复用），退出时的磁盘删除走 purgeAccount(_:)
    ///（SessionManager 退出/401 路径，那里仍全清内存）。
    func setAccount(_ id: Int?) {
        // 第七轮 #6：读-改-写在同一把锁内完成。
        accountLock.lock()
        let changed = _currentAccountId != id
        if changed { _currentAccountId = id }
        accountLock.unlock()
        // 缓存优先：不清内存——旧桶条目切号后即不可达（键含桶），
        // 隔离仍由键保证；清掉只会让切回重走磁盘／网络。
    }

    /// 账号隔离 4 号：退出/会话失效时清掉该账号的全部缓存——内存全清
    ///（NSCache 不可按 key 枚举，故全清；重建成本低）+ 该账号磁盘目录删除。
    /// 审计 22 项：取消该桶旧订阅、清内存，再在锁内推进代次并删目录。
    /// 取消订阅使仍在途的网络任务在完成回调守卫处即被丢弃（不再分发、
    /// 不再落盘）。
    /// 第十轮 08：代次推进与目录删除须与写盘的“代次校验＋落盘”在同一把
    /// 锁（diskWriteLock）下原子完成——只在写盘点之前校验代次是不够的，
    /// 旧写入通过校验后、purge 删目录后才写盘，就会重建刚删除的目录；
    /// 此前注释所谓“代次屏障使旧写入被弃写”承诺大于代码保证。现写盘侧
    /// 在同一锁内先验代次再落盘，本方法在同一锁内先推进代次再删目录，
    /// 两者任一先行，最终状态都是目录已删、旧写入未落盘。
    func purgeAccount(_ id: Int) {
        // 审计 r1-images 第 2 项：整桶逐出戳，交付时核对（见 finishDelivery）。
        recordEvictionStamps(prefixes: ["\(bucketName(id))|"], bucket: id)
        cancelInFlight(forBucket: id)
        cache.removeAllObjects()
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("BearyImageCache").appendingPathComponent("\(id)")
        // 代次推进与目录删除在 diskWriteLock 内原子完成（见本方法注释）；
        // 写盘侧的校验＋落盘在同一锁内，两者互斥，旧写入不再重建目录。
        diskWriteLock.lock()
        bumpGeneration(for: id)
        if let dir = dir {
            try? FileManager.default.removeItem(at: dir)
        }
        diskWriteLock.unlock()
        // 审计三轮 23 项：目录已删，累计字节随之作废（下次写该桶时重新校准一次）。
        diskCacheLock.lock()
        diskCacheTracker.reset(bucket: "\(id)")
        diskCacheLock.unlock()
    }

    /// B3-3 显式并发上限：图片下载每 host 最多 6 并发（URLSession 层排队，
    /// 不改调用方取消语义：bearySetImage 的 old.cancel 与各页 generation/URL
    /// 校验均不动）。注入自定义 session 的调用点不受此限，当前仓内无注入调用点。
    private static let maxConcurrentDownloads = 6
    /// B1 后台解码队列：磁盘读 + ImageIO 解码只走这里，不占主线程。
    private static let diskAndDecodeQueue = DispatchQueue(label: "com.beary.image-disk-decode", qos: .userInitiated, attributes: .concurrent)
    /// S4：网络解码并发上限——解码进 diskAndDecodeQueue，信号量限 2 路并发，
    /// 大图并发解码不冲内存；串行回调队列只做必要检查、不等解码。
    private static let networkDecodeSemaphore = DispatchSemaphore(value: 2)

    init(session: URLSession = .shared) {
        if session === URLSession.shared {
            // 私密图片会话走共享工厂（见 BearyPrivateImageSession）：与实况
            // 加载器同口径；并发上限仍是 B3-3 的 6（见 maxConcurrentDownloads）。
            self.session = BearyPrivateImageSession.makeSession(maxConnectionsPerHost: Self.maxConcurrentDownloads)
        } else {
            self.session = session
        }
        // G23：缓存按像素计 cost 并设上限，避免无界增长。
        // 20_000_000 像素 ≈ 最坏 80MB（RGBA 4 字节/像素）；站内图以缩略图
        // 与头像为主，日常占用远低于此。
        // 审计-性能：再补 countLimit 作条数后备上限（cost 已是主约束）。
        cache.totalCostLimit = 20_000_000
        cache.countLimit = 1000
    }

    // S10 磁盘缓存：目录 = 系统 caches 目录下的 BearyImageCache/<账号> 子目录
    //（账号隔离 4 号：未登录为 guest 桶；同 URL 在不同账号桶下键不同，
    // 绝不跨账号命中；旧版无子目录的缓存文件自然失效、不再被读到）。
    // 键 = URL 字符串的 SHA256 十六进制（CryptoKit，系统框架）；存的是网络
    // 返回的原始字节，与下采样参数无关，同一 URL 的完整图与下采样图共用
    // 一份磁盘数据、解码时再按需下采样。审计 B 批：每账号磁盘上限 200MB，
    // 与实况桶（BearyLiveCache）共用单账号总盘点（BearyDiskCacheBudget），
    // 写时合计超了删最旧文件直至回落（enforceDiskCacheCap，简单 sweep，不新增清理状态机）。
    // 顺序：内存 NSCache → 磁盘 → 网络；网络成功后同时写内存与磁盘。
    // 内存 NSCache 的上限与行为保持原样（G23 的 totalCostLimit 不动）。
    /// S2：bucket 由调用方在请求发起时固定后传入，不在异步执行时再读
    /// currentAccountId——切号夹在请求与回包之间时不再写进新号桶。
    private func diskFileURL(for url: URL, bucket: Int?) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let bucket = bucket.map(String.init) ?? "guest"
        let key = BearyCrypto.sha256Hex(url.absoluteString)
        return caches.appendingPathComponent("BearyImageCache").appendingPathComponent(bucket).appendingPathComponent(key)
    }

    /// 秒开-网络层：磁盘缓存 TTL 24 小时，与服务端公开图
    /// Cache-Control public, max-age=86400（2026-10-29 Li 定）同口径。
    /// 关键在“转私密后旧缓存不漏”：磁盘命中本来完全绕过网络，若无
    /// TTL，转私密的日记图会在本机磁盘里无限期可读；24 小时后强制
    /// 视为未命中、重新走网络，服务端此时按最新可见性 404，旧图即停。
    /// 私密图服务端给的是 private 1 年，但本加载器无法从 URL 区分
    /// 公开/私密（key 不含可见性），故统一 24 小时、向 fail-closed
    /// 取严；代价只是私密图 24 小时后多一次下载。预热记录的 TTL 复用
    /// 此值（BearyImagePrefetcher.warmedTTL），单源见 BearyDiskCacheBudget.maxAge。
    fileprivate static let diskCacheMaxAge: TimeInterval = BearyDiskCacheBudget.maxAge

    /// 磁盘命中同时带回该文件的到期时间（写入时间 + 24 小时，A5）：
    /// 内存转存沿用它，不再从“现在”重起 24 小时——已缓存 23 小时的图
    /// 转入内存后只剩约 1 小时。mtime 读不到时沿旧口径只返回数据，
    /// 到期时间按现在 + 24 小时计。
    private func diskData(for url: URL, bucket: Int?) -> (data: Data, expiresAt: Date)? {
        guard let file = diskFileURL(for: url, bucket: bucket) else { return nil }
        // 审计 r1-images 第 4 项：逐出删除在途时视之为未命中（见 deletedDiskFiles）。
        diskCacheLock.lock()
        let pendingDelete = deletedDiskFiles.contains(file.path)
        diskCacheLock.unlock()
        guard !pendingDelete else { return nil }
        // TTL：以文件修改时间（即写入时间）为准；过期先删文件再判未命中，
        // 避免过期文件占着 200MB 桶；删文件失败也不影响未命中判定。
        if let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
           let mtime = values.contentModificationDate {
            guard Date().timeIntervalSince(mtime) <= Self.diskCacheMaxAge else {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            guard let data = try? Data(contentsOf: file) else { return nil }
            return (data, mtime.addingTimeInterval(Self.diskCacheMaxAge))
        }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (data, Date().addingTimeInterval(Self.diskCacheMaxAge))
    }

    /// 秒开-网络层：作者把日记转私密成功后，立即逐出该篇图片的本机缓存。
    /// 磁盘按 URL 精确删（原图 + _t 缩略图两个变体）；内存 NSCache 无法
    /// 按前缀枚举（下采样宽度后缀使同一 URL 有多个内存键），故转私密时
    /// 全清内存——转私密是低频用户动作，内存图可从磁盘快速重建，不走网络。
    /// 审计 r1-images 第 4 项：磁盘删除改后台队列（deleteDiskFilesAsync），
    /// 删除窗口内 diskData 凭待删集合视之为未命中，调用方在转私密成功
    /// 回调里调本方法后，后续加载即走网络、服务端按新可见性判定，
    /// 不会再命中旧图。
    /// 审计 r1-images 第 3 项核实：桶代次＋内存全清维持现状——NSCache
    /// 不可按前缀枚举，逐 URL 代次需另起并行失效系统并改动全部缓存
    /// 读写点，回归风险大于收益；逐出低频、内存可从磁盘重建，故不为
    /// 缩小而改。
    /// 注意：本方法只清本机当前账号桶；他人设备上的旧缓存仍受服务端
    /// 公开图 1 天 max-age + 本方法同款 24 小时 TTL 约束，不会无限期可读。
    func evictEntryImages(keys: [String]) {
        guard !keys.isEmpty else { return }
        let bucket = currentAccountId
        // 审计 22/23 项：转私密是权限变化——先推进该桶代次、取消该篇
        // 图片的旧订阅，再清内存、删磁盘文件。代次屏障使转私密前已在途、
        // 转私密后才到写盘点的旧写入被弃写，不再把刚逐出的私密图重新落盘。
        bumpGeneration(for: bucket)
        var urls: [URL] = []
        for key in keys {
            for thumb in [false, true] {
                guard let url = BearyImageURLs.imageURL(key: key, thumb: thumb) else { continue }
                urls.append(url)
            }
        }
        // 审计 r1-images 第 2 项：记逐出戳，交付时核对（见 finishDelivery）。
        recordEvictionStamps(prefixes: urls.map { "\(bucketName(bucket))|\($0.absoluteString)" }, bucket: bucket)
        cancelInFlight(forURLs: urls, bucket: bucket)
        cache.removeAllObjects()
        deleteDiskFilesAsync(urls.compactMap { diskFileURL(for: $0, bucket: bucket) })
    }

    /// 静态性能修复：按精确 URL 逐出本机图片缓存（头像替换用）。
    /// 与 evictEntryImages 同款代次屏障＋取消在途＋内存全清＋磁盘删文件；
    /// 区别只在输入是 URL 本身而非日记图片 key，故不展开 _t 缩略变体
    /// （头像 URL 无 _t 变体；磁盘文件按完整 URL 的 SHA256 定键，精确删即够；
    /// 内存键含下采样宽度后缀、不可枚举，故仍全清——与 evictEntryImages 同副作用）。
    /// 审计 r1-images 第 3/4 项：同 evictEntryImages——内存全清维持现状
    /// （见该方法注释），磁盘删除改后台队列（deleteDiskFilesAsync）。
    func evictURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let bucket = currentAccountId
        bumpGeneration(for: bucket)
        // 审计 r1-images 第 2 项：记逐出戳，交付时核对（见 finishDelivery）。
        recordEvictionStamps(prefixes: urls.map { "\(bucketName(bucket))|\($0.absoluteString)" }, bucket: bucket)
        cancelInFlight(forURLs: urls, bucket: bucket)
        cache.removeAllObjects()
        deleteDiskFilesAsync(urls.compactMap { diskFileURL(for: $0, bucket: bucket) })
    }

    /// 审计三轮 23 项：磁盘累计字节（按桶）。本进程内每桶只在首次写入时
    /// 枚举校准一次，之后写盘只做单文件 stat + 累加（O(1)），不再每写必扫
    /// 目录；只有累计值越过上限时才重新枚举、按真实大小与修改时间淘汰。
    /// 累计值只可能高估（系统清缓存删文件、purgeAccount 删目录时已重置或
    /// 下次越限即重校准），高估只会提前触发一次校准，淘汰决策永远用枚举
    /// 出的真实值，故不会误删；低估时至多延迟到下一次越限校准即纠正。
    /// 读写线程：writeDisk 仍在 URLSession 回调（非主线程）执行，枚举与
    /// 删除也在同一把锁内、同一非主线程完成，绝不上主线程。
    /// 记账本体已收进 BearyDiskCacheBudget.Tracker（与实况桶同款）；
    /// 本锁仍护 deletedDiskFiles 与同步扫盘范围，不动。
    private let diskCacheLock = NSLock()
    private let diskCacheTracker = BearyDiskCacheBudget.Tracker()

    /// 审计 r1-images 第 4 项：待删磁盘文件路径集（由 diskCacheLock 守卫）。
    /// 逐出删除已改后台队列，删除完成前本集仍记该文件，diskData 视之为
    /// 未命中——否则逐出后立即重拉会在删除窗口内又把刚逐出的私密图读
    /// 出来；删除完成后条目清除，后续合法重写可正常命中。
    private var deletedDiskFiles: Set<String> = []

    /// 审计 r1-images 第 4 项：逐出文件删除走后台队列（diskAndDecodeQueue，
    /// 本就只做磁盘 I/O、不占主线程）。调用方在主线程调逐出时不再被
    /// 同步 unlink 挡住；删除窗口由 deletedDiskFiles 守住，不漏旧图。
    private func deleteDiskFilesAsync(_ files: [URL]) {
        guard !files.isEmpty else { return }
        let paths = files.map { $0.path }
        diskCacheLock.lock()
        for path in paths { deletedDiskFiles.insert(path) }
        diskCacheLock.unlock()
        Self.diskAndDecodeQueue.async { [weak self] in
            for file in files { try? FileManager.default.removeItem(at: file) }
            guard let self = self else { return }
            self.diskCacheLock.lock()
            for path in paths { self.deletedDiskFiles.remove(path) }
            self.diskCacheLock.unlock()
        }
    }

    /// 审计 r1-images 第 5 项：写盘串行锁。stat→原子写→stat 的计量三段
    /// 必须相对其他写盘调用原子，否则同文件并发写会重复累计 delta
    /// （两次 oldSize 均为 0、两次 delta 均为 N，累计多算 N）。
    /// 与 diskCacheLock 分开：本锁释放后才调 enforceDiskCacheCap（其内
    /// 持 diskCacheLock），两锁永不嵌套，无死锁。
    /// 第十轮 08：本锁同时是写盘与清理的共享锁——代次校验与落盘在同一
    /// 临界区内完成（调用方传入发起时代次，过期即弃写、不建目录、不调
    /// 用量淘汰）；purgeAccount 在同一锁内先推进代次再删目录。网络回调
    /// 处的校验仍保留作廉价前置过滤，权威门控在本函数内。
    /// 锁顺序：本锁 → generationLock（校验时代次读），与 purgeAccount
    /// 一致；generationLock 内不取任何其他锁，无反向嵌套，无死锁。
    private let diskWriteLock = NSLock()

    private func writeDisk(data: Data, for url: URL, bucket: Int?, generation: UInt64) {
        guard let file = diskFileURL(for: url, bucket: bucket) else { return }
        diskWriteLock.lock()
        // 第十轮 08：权威代次门控——校验与落盘同一临界区，过期写入在
        // 建目录之前即被丢弃，不会重建刚被 purge 删掉的桶目录。
        guard generation == self.generation(for: bucket) else {
            diskWriteLock.unlock()
            return
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let oldSize = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        try? data.write(to: file, options: .atomic)
        // 原子写失败时旧文件仍在，newSize == oldSize，delta 为 0，不污染累计值。
        let newSize = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        let delta = newSize - oldSize
        diskWriteLock.unlock()
        enforceDiskCacheCap(bucket: bucket, writtenDelta: delta)
    }

    /// 审计 B 批：图片磁盘缓存上限 200MB——与实况桶共用单账号总盘点
    ///（BearyDiskCacheBudget：两桶合计 200MB，不再各算各的 200MB）。
    /// 上限语义与淘汰策略不变：合计超了按修改时间升序删最旧文件直至回落，
    /// 刚写入的最新文件天然在最后、不会被误删；简单 sweep，不新增清理状态机。
    /// 审计三轮 23 项改动只在触发时机：稳态写盘不枚举，仅累计值越限（或本进程
    /// 首写校准）时枚举一次，枚举出的真实总量写回累计值。
    private func enforceDiskCacheCap(bucket: Int?, writtenDelta: Int64) {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }

        let bucketName = bucket.map(String.init) ?? "guest"

        let dir = caches.appendingPathComponent("BearyImageCache").appendingPathComponent(bucketName)

        diskCacheLock.lock()

        defer { diskCacheLock.unlock() }

        // 记账与越限判定已收进 BearyDiskCacheBudget.Tracker（与实况桶同款）；
        // 同步扫盘仍在 diskCacheLock 内、同一非主线程完成（原口径，不改异步）。
        // 首写时枚举值已含本次写入，不再另加 writtenDelta；越限时枚举值同样
        // 是写后真实总量。枚举失败时累计值保持越限，下次写重试。
        let noted = diskCacheTracker.noteWritten(bucket: bucketName, writtenDelta: writtenDelta)

        guard noted.needsScan else { return }

        guard FileManager.default.fileExists(atPath: dir.path) || noted.hadKnownTotal else { return }

        let swept = BearyDiskCacheBudget.enforceCombined(bucket: bucketName)

        guard swept.ok else { return }

        diskCacheTracker.recordSwept(bucket: bucketName, total: swept.imageTotal)
    }

    /// 内存键：账号隔离 4 号——键首含账号维度（未登录为 guest），同 URL
    /// 在不同账号下绝不互通；下采样时后缀下采样宽度，避免下采样图占用
    /// 完整图的内存键、后续完整请求误取缩略图。
    /// 第七轮 #6：bucket 由调用方传入——入口单次快照后整条链路用同一
    /// 个值，不再在键生成处重读当前账号（切号瞬间会读到新旧混杂值）。
    private func memoryKey(for url: URL, downsampleToWidth: CGFloat?, bucket: Int?) -> NSString {
        let bucket = bucket.map(String.init) ?? "guest"
        if let width = downsampleToWidth {
            return "\(bucket)|\(url.absoluteString)|downsample:\(width)" as NSString
        }
        return "\(bucket)|\(url.absoluteString)" as NSString
    }

    /// S10 下采样解码：downsampleToWidth 非 nil 时走 ImageIO 缩略图路径
    ///（CGImageSourceCreateWithData + CGImageSourceCreateThumbnailAtIndex，
    /// 最大像素边 = downsampleToWidth，带方向变换），绝不整图全解码；
    /// 缩略图创建失败时直接返回 nil，不回退完整解码。
    /// 88 包 H2：为 nil 时同样走 ImageIO 原尺寸立即解码（缩略图最大边取原图
    /// 最长边 + 方向变换 + 立即缓存），不再直接返回懒解码的 UIImage(data:)——
    /// 否则回主线程首次渲染时仍会在主线程解压整图；属性读不到时回退旧行为。
    private static func decodedImage(data: Data, downsampleToWidth: CGFloat?) -> UIImage? {
        // HDR 原图：ImageIO 缩略图 CGImage 带不上增益图，屏上永远 SDR；
        // 带增益图的数据改走 UIImage(data:) + preparingThumbnail（WWDC 2023 正路），
        // 屏上才真亮起来。SDR 数据 helper 返 nil，走下面旧路，一字不动。
        if let hdr = BearyHDRGainMap.decodedImage(data: data, downsampleToWidth: downsampleToWidth) {
            return hdr
        }
        if let width = downsampleToWidth {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(width),
                // 第十轮 07：下采样分支也显式立即解码，与完整图片分支同口径——
                // 像素在后台解完再交付，首帧绘制不回主线程解压。两处调用点
                //（网络回调、diskAndDecodeQueue）都不在主线程。
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cgImage)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return UIImage(data: data) }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pw = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let ph = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let maxSize = max(pw, ph)
        guard maxSize > 0 else { return UIImage(data: data) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return UIImage(data: data) }
        return UIImage(cgImage: cgImage)
    }

    @discardableResult
    func load(url: URL, downsampleToWidth: CGFloat? = nil, completion: @escaping (UIImage?) -> Void) -> URLSessionDataTask? {
        return loadDetailed(url: url, downsampleToWidth: downsampleToWidth) { result in
            switch result {
            case .success(let img):
                completion(img)
            case .failure(let err):
                // 取消不是失败（切号／复用取消）：不回调，调用方保留现行态，
                // 与旧口径（被取消的订阅者收不到回调）一致；nil 仍只代表真失败。
                if case .cancelled = err { return }
                completion(nil)
            }
        }
    }

    /// 离线保存用：取一张图的原始字节（不解码）。磁盘命中即复用、不重复下载；
    /// 未命中走一次网络下载，入库前验 HTTP 200–299 + image/* MIME + 可解码探针，
    /// 不符按脏数据失败、不写缓存（与 loadRawData 同口径）。
    /// 完成回调在后台队列执行，不回主线程；失败（网络错／非 2xx／非图片 MIME／
    /// 不可解码）回 nil，调用方按缺失记、不亮失败态。
    func fetchRawData(url: URL, completion: @escaping (Data?) -> Void) {
        let bucket = currentAccountId
        _ = loadRawData(for: url, bucket: bucket) { result in
            switch result {
            case .success(let pair):
                completion(pair.data)
            case .failure:
                completion(nil)
            }
        }
    }

    /// B5 灯箱回绕交接：同步读内存缓存（只读内存，不读磁盘、不发网络；
    /// 过期／代次已变视为未命中，与 cachedMemoryEntry 同口径）。
    /// 目标图已被相邻预取暖过缓存时，调用方直接用它交接，不等一次异步回包。
    func cachedImage(url: URL, downsampleToWidth: CGFloat? = nil) -> UIImage? {
        // 第七轮 #6：与 loadDetailed 同口径——入口只读一次账号快照，
        // 键生成与内存读共用它（主线后加的 B5 调用方，分支基线时没有）。
        let accountSnapshot = currentAccountId
        let key = memoryKey(for: url, downsampleToWidth: downsampleToWidth, bucket: accountSnapshot)
        return cachedMemoryEntry(forKey: key, bucket: accountSnapshot)?.image
    }

    /// 缓存优先：同步读当前桶内存／磁盘里最新的有效图（不走网络）。
    /// 只读调用时当前账号桶：内存键与磁盘目录均含桶维度，绝不跨桶命中；
    /// 过期（内存 expiresAt／磁盘 24 小时 TTL）或代次已变视为未命中。
    /// 磁盘命中时按请求尺寸解码并回填内存（与异步磁盘支同口径），
    /// 下次即走内存。主线程调用：头像等小图即时可画；大图同步解码
    /// 有成本，bearySetImageWithBlurUp 只用它读 32px 小图（完整图
    /// 只读内存，不同步解大图，见该方法注释）。
    func cachedImageIncludingDisk(url: URL, downsampleToWidth: CGFloat? = nil) -> UIImage? {
        // 与 loadDetailed 同口径：入口只读一次账号快照，键生成与
        // 内存／磁盘读共用它，切号瞬间不读到新旧混杂值。
        let accountSnapshot = currentAccountId
        let key = memoryKey(for: url, downsampleToWidth: downsampleToWidth, bucket: accountSnapshot)
        if let entry = cachedMemoryEntry(forKey: key, bucket: accountSnapshot) {
            return entry.image
        }
        guard let disk = diskData(for: url, bucket: accountSnapshot),
              let img = Self.decodedImage(data: disk.data, downsampleToWidth: downsampleToWidth) else { return nil }
        storeMemory(img, forKey: key, bucket: accountSnapshot, generation: generation(for: accountSnapshot), expiresAt: disk.expiresAt)
        return img
    }

    /// 审计三轮 23 项：在途合并表。键 = memoryKey（已含账号桶与下采样宽度，
    /// 同 URL 不同桶/不同下采样宽度绝不合并）；一条在途记录只建一个网络任务、
    /// 只做一次磁盘读与写盘，结果分发给全部订阅者。订阅者表只在 inFlightLock
    /// 内读写；完成方先置 finishing 再校验/写盘，交付时在 finishDelivery 内
    /// 取实时订阅快照并摘表，再回主线程逐个回调，锁内绝不回调。
    /// B4：尺寸记录本身不再持有下载任务——磁盘读与下载改由原始字节层
    /// （inFlightRaw，键 = 账号桶 + 完整 URL）共享，同 URL 不同尺寸
    /// 共用一次读与一次下载；尺寸记录只持有原始订阅（rawKey/rawId），
    /// 取消时摘除它，原始任务只在最后一个尺寸订阅者取消时才取消。
    private let inFlightLock = NSLock()
    private var inFlight: [NSString: InFlightImageLoad] = [:]

    private final class InFlightImageLoad {
        /// B4：本尺寸在原始字节层的订阅（键 + id），取消时凭它摘除；
        /// 插表前已订好，故取消路径总能找到它。
        var rawKey: NSString?
        var rawId: UUID?
        var subscribers: [(id: UUID, completion: (Result<UIImage, BearyImageLoadError>) -> Void)] = []
        /// 审计 r1-images 第 1 项：完成态标记。原始字节回包先到者置位
        /// 并负责解码与交付；交付前加入的订阅者仍能赶上最终实时快照
        ///（见 finishDelivery）。
        var finishing = false
    }

    /// B4：原始字节在途表。键 = 账号桶 + 完整 URL（不含下采样宽度）——
    /// 同 URL 不同尺寸共用一次磁盘读与一次下载；解码仍按尺寸各做各的，
    /// 内存仍按尺寸键分别存。磁盘文件本身早已按 URL 共享（diskFileURL
    /// 键 = SHA256(URL)，与宽度无关），这里共享的是读操作与下载链。
    private let inFlightRawLock = NSLock()
    private var inFlightRaw: [NSString: InFlightRawLoad] = [:]

    private final class InFlightRawLoad {
        var task: URLSessionDataTask?
        var subscribers: [UUID: (Result<(data: Data, expiresAt: Date), BearyImageLoadError>) -> Void] = [:]
        /// 原始字节完成态标记：磁盘支或网络支任一先到者置位并负责交付，
        /// 另一支见此标记即退出，不双发。
        var finishing = false
    }

    private func rawKey(for url: URL, bucket: Int?) -> NSString {
        "\(bucketName(bucket))|\(url.absoluteString)" as NSString
    }

    /// B4：原始字节入库前的轻量可解码探针（64px 缩略图）：只确认字节是
    /// 可解码的图片，避免损坏数据写盘后 24 小时内反复解码失败；各尺寸
    /// 的正式解码仍由调用方按需做（见 loadDetailed 原始回包处）。
    private static func isDecodableImageData(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil
    }

    /// B4：原始字节共享加载。同一账号桶 + 完整 URL 的多次调用合并为
    /// 一次磁盘读与一次下载：磁盘命中直接回 Data；未命中则一次下载，
    /// 入库前验 HTTP 200–299 + image/* MIME + 可解码探针，不符按脏数据
    /// 失败、不写缓存。磁盘数据探针失败视为未命中（走网络重取，与旧
    /// 磁盘支解码失败即 resume 的口径一致）。返回原始订阅（键 + id），
    /// 供取消时摘除；最后一个订阅者取消时底层任务取消。
    /// 完成回调在后台队列执行（磁盘队列或 URLSession 回调队列），调用方
    /// 在其中解码——绝不在主线程解码。
    private func loadRawData(for url: URL, bucket: Int?, completion: @escaping (Result<(data: Data, expiresAt: Date), BearyImageLoadError>) -> Void) -> (key: NSString, id: UUID) {
        let key = rawKey(for: url, bucket: bucket)
        let id = UUID()
        inFlightRawLock.lock()
        if let existing = inFlightRaw[key] {
            existing.subscribers[id] = completion
            inFlightRawLock.unlock()
            return (key, id)
        }
        let raw = InFlightRawLoad()
        raw.subscribers[id] = completion
        inFlightRaw[key] = raw
        inFlightRawLock.unlock()
        let task = session.dataTask(with: url) { [weak self, weak raw] data, response, error in
            guard let self = self, let raw = raw else { return }
            self.inFlightRawLock.lock()
            guard self.inFlightRaw[key] === raw, !raw.subscribers.isEmpty, !raw.finishing else {
                self.inFlightRawLock.unlock()
                return
            }
            // 审计 r1-images 第 1 项：完成方先置位、不摘表——校验/写盘
            // 期间同键新加载挂到同一记录上，交付时一并分发。
            raw.finishing = true
            self.inFlightRawLock.unlock()
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.cancelled))
                return
            }
            if let e = error {
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.network(e)))
                return
            }
            // S1：验 HTTP 状态与 MIME，不符走失败分支（错误页/HTML 误当图片不再入库）。
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let mime = http.mimeType, mime.hasPrefix("image/"),
                  let data = data, Self.isDecodableImageData(data) else {
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.invalidData))
                return
            }
            // S3：磁盘写另行排队，不再等写盘＋容量检查；交付立即走。
            // 写盘代次在派发时固定，权威门控在 writeDisk 内。
            let writeGeneration = self.generation(for: bucket)
            Self.diskAndDecodeQueue.async { [weak self] in
                guard let self = self else { return }
                self.writeDisk(data: data, for: url, bucket: bucket, generation: writeGeneration)
            }
            // A5：网络支是刚写盘的新文件，到期为现在 + 24 小时，随原始
            // 字节一起交给调用方，内存与交付共用同一到期时间。
            self.finishRawDelivery(raw: raw, key: key, result: .success((data, Date().addingTimeInterval(Self.diskCacheMaxAge))))
        }
        raw.task = task
        // B1：磁盘读放后台线程，命中后直接交付 Data；未命中再 resume 网络任务。
        // 调用方在后台队列 resume 前已全部取消则不再 resume。
        Self.diskAndDecodeQueue.async { [weak self, weak raw] in
            guard let self = self, let raw = raw else { return }
            self.inFlightRawLock.lock()
            let alive = self.inFlightRaw[key] === raw && !raw.subscribers.isEmpty && !raw.finishing
            self.inFlightRawLock.unlock()
            guard alive, task.state != .canceling, task.state != .completed else { return }
            if let disk = self.diskData(for: url, bucket: bucket), Self.isDecodableImageData(disk.data) {
                self.inFlightRawLock.lock()
                guard self.inFlightRaw[key] === raw, !raw.subscribers.isEmpty, !raw.finishing else {
                    self.inFlightRawLock.unlock()
                    return
                }
                raw.finishing = true
                self.inFlightRawLock.unlock()
                // A5：磁盘支沿用磁盘剩余 TTL，随原始字节一起交给调用方。
                self.finishRawDelivery(raw: raw, key: key, result: .success((disk.data, disk.expiresAt)))
                return
            }
            self.inFlightRawLock.lock()
            let stillAlive = self.inFlightRaw[key] === raw && !raw.subscribers.isEmpty && !raw.finishing
            self.inFlightRawLock.unlock()
            guard stillAlive, task.state != .canceling, task.state != .completed else { return }
            task.resume()
        }
        return (key, id)
    }

    /// B4：原始字节统一交付口。交付时取实时订阅快照并摘表——校验/写盘
    /// 期间加入的订阅者一并分发；已取消的订阅者自然不在快照里。
    /// 调用方在后台队列解码，不回主线程。
    private func finishRawDelivery(raw: InFlightRawLoad, key: NSString, result: Result<(data: Data, expiresAt: Date), BearyImageLoadError>) {
        inFlightRawLock.lock()
        let liveSubs = Array(raw.subscribers.values)
        if inFlightRaw[key] === raw { inFlightRaw[key] = nil }
        inFlightRawLock.unlock()
        for sub in liveSubs { sub(result) }
    }

    /// B4：摘除一个原始订阅；最后一个订阅者取消时取消底层任务。
    private func cancelRawData(key: NSString, id: UUID) {
        inFlightRawLock.lock()
        guard let raw = inFlightRaw[key] else {
            inFlightRawLock.unlock()
            return
        }
        raw.subscribers.removeValue(forKey: id)
        guard raw.subscribers.isEmpty else {
            inFlightRawLock.unlock()
            return
        }
        inFlightRaw[key] = nil
        let task = raw.task
        inFlightRawLock.unlock()
        // 锁外取消：底层任务的完成回调到时按对象身份核对，已摘除的表项
        // 不再分发，恰在此时新建的同键原始记录也不会被旧回调误清。
        task?.cancel()
    }

    /// 审计三轮 23 项：每订阅者的取消句柄。调用方只用它调 cancel()（存取与
    /// 取消方式与旧返回任务完全一致，bearySetImage 的 old.cancel 不用改）；
    /// 它本身不承载下载，cancel() 只把本订阅者从在途表摘除——共享下载只在
    /// 最后一个订阅者取消时才被取消，列表里同头像多 cell 共存时，某个 cell
    /// 复用取消不会掐断其他仍可见 cell 的下载。resume() 调用方从不调用，
    /// 真正的 resume 只由后台队列对底层任务做一次。
    private final class CoalescedImageTask: URLSessionDataTask {
        private weak var loader: BearyImageLoader?
        private let key: NSString
        private let id: UUID
        init(loader: BearyImageLoader, key: NSString, id: UUID) {
            self.loader = loader
            self.key = key
            self.id = id
            super.init()
        }
        override func cancel() {
            loader?.cancelInFlight(key: key, id: id)
        }
    }

    /// 审计 22/23 项：批量取消订阅（purge 按桶、evict 按 URL 前缀）。
    /// 内存键形如 "<桶>|<URL>" 或 "<桶>|<URL>|downsample:<宽>"，故桶
    /// 取消用 "<桶>|" 前缀、URL 取消用 "<桶>|<URL>" 前缀，均能覆盖
    /// 下采样变体。匹配项的订阅全摘后即无订阅者，底层任务随即取消
    ///（与单条取消的“最后一个订阅者取消才取消任务”口径一致）；
    /// 取消在锁外执行，避免锁内回调。已通过完成回调守卫的在途写入
    /// 另由代次屏障弃写。
    private func cancelInFlight(matching prefix: (String) -> Bool) {
        inFlightLock.lock()
        // 先快照匹配键再删表：遍历中直接改字典会触发枚举期变异，
        // 故匹配与删除分两步。
        let matched = inFlight.keys.filter { prefix($0 as String) }
        var rawSubs: [(NSString, UUID)] = []
        for key in matched {
            guard let entry = inFlight[key] else { continue }
            entry.subscribers.removeAll()
            if let rawKey = entry.rawKey, let rawId = entry.rawId {
                rawSubs.append((rawKey, rawId))
            }
            inFlight[key] = nil
        }
        inFlightLock.unlock()
        // 锁外摘除原始订阅：某尺寸的最后一个订阅者取消时，若原始层
        // 仍有其他尺寸订阅者，下载继续；全部尺寸都无订阅者时才取消底层任务。
        for (rawKey, rawId) in rawSubs { cancelRawData(key: rawKey, id: rawId) }
    }

    private func cancelInFlight(forBucket bucket: Int?) {
        let prefix = "\(bucketName(bucket))|"
        cancelInFlight { $0.hasPrefix(prefix) }
    }

    private func cancelInFlight(forURLs urls: [URL], bucket: Int?) {
        guard !urls.isEmpty else { return }
        let prefixes = urls.map { "\(bucketName(bucket))|\($0.absoluteString)" }
        cancelInFlight { key in prefixes.contains { key.hasPrefix($0) } }
    }

    private func cancelInFlight(key: NSString, id: UUID) {
        inFlightLock.lock()
        guard let entry = inFlight[key] else {
            inFlightLock.unlock()
            return
        }
        entry.subscribers.removeAll { $0.id == id }
        guard entry.subscribers.isEmpty else {
            inFlightLock.unlock()
            return
        }
        inFlight[key] = nil
        let rawKey = entry.rawKey
        let rawId = entry.rawId
        inFlightLock.unlock()
        // 锁外摘除原始订阅：底层任务的完成回调到时按对象身份核对，已摘除
        // 的表项不再分发，恰在此时新建的同键在途记录也不会被旧回调误清；
        // 原始任务只在最后一个尺寸订阅者取消时才取消。
        if let rawKey = rawKey, let rawId = rawId {
            cancelRawData(key: rawKey, id: rawId)
        }
    }

    /// 审计 r1-images 第 1/2 项：统一交付口。交付时才取实时订阅快照并
    /// 摘表——校验/写盘期间加入的订阅者一并分发，不留合并窗口；
    /// 逐出/清理已取消的订阅者自然不在快照里，不再画旧图。
    /// 交付门控说明：桶级代次只拦写盘、不拦交付——同桶某 URL 被逐出
    /// 时，同桶其他未逐出 URL 的在途图仍应正常交付，否则一次转私密
    /// 会让整桶在途图集体画不出来；逐出 URL 本身另由逐出戳拦下：
    /// 逐出时按 URL 前缀记戳，主线程派发前再核一次，戳代次晚于本加载
    /// 发起时代次即本加载发起后该 URL 被逐出，跳过交付（与取消语义
    /// 一致：被取消的订阅者本来就收不到回调）。
    /// A5：主线程派发前再复核账号与到期——切号后旧桶结果不再交付，
    /// 所携到期时间已过也不再交付（expiresAt 为 nil 的失败结果不验到期）。
    private func finishDelivery(entry: InFlightImageLoad, key: NSString, bucket: Int?, capturedGeneration: UInt64, expiresAt: Date?, result: Result<UIImage, BearyImageLoadError>) {
        inFlightLock.lock()
        let liveSubs = entry.subscribers
        if inFlight[key] === entry { inFlight[key] = nil }
        inFlightLock.unlock()
        guard !liveSubs.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            // 缓存优先：守卫失败不再静默丢掉——给各订阅者一个取消终态，
            // 调用方据此摘圈／清在途标记，不再永久转圈（见 bearySetImage）。
            // 取消不是失败，调用方不得当成失败出重试 UI（见 BearyImageLoadError）。
            guard self.currentAccountId == bucket,
                  expiresAt.map({ Date() < $0 }) ?? true,
                  !self.isSuppressedByEviction(key: key, capturedGeneration: capturedGeneration) else {
                for sub in liveSubs { sub.completion(.failure(.cancelled)) }
                return
            }
            for sub in liveSubs { sub.completion(result) }
        }
    }

    /// 带失败原因的加载（F10 钩子的底层）：所有回调统一回主线程（内存命中、
    /// 磁盘命中、网络三支一致，不再有同步回调碰 UIKit）；磁盘读与解码走后台
    /// diskAndDecodeQueue；网络分支验 HTTP 200–299 + image/* MIME，不符按
    /// 脏数据失败，不写缓存；其余失败时不写缓存。
    /// 返回值：内存命中返回 nil；其余路径返回每订阅者独立的取消句柄
    /// （CoalescedImageTask，仍是 URLSessionDataTask 类型，调用方 cancel
    /// 方式不变）。同键在途时不再新建 dataTask、不再重复磁盘读与下载：
    /// 磁盘命中时底层任务永不 resume，磁盘未命中时由后台队列 resume 一次；
    /// 调用方在后台队列 resume 前已全部取消则不再 resume。
    /// B4：同 URL 不同尺寸亦不再各起下载链——磁盘读与下载按账号 + 完整
    /// 原始字节加载（GIF 用）：内存 → 磁盘 → 网络同桶同 TTL，只回原始字节
    /// 不解码；回调线程不保证主线程，调用方自行切主线程。
    func loadImageData(url: URL, completion: @escaping (Result<Data, BearyImageLoadError>) -> Void) {
        let bucket = currentAccountId
        _ = loadRawData(for: url, bucket: bucket) { result in
            switch result {
            case .success(let pair): completion(.success(pair.data))
            case .failure(let err): completion(.failure(err))
            }
        }
    }

    /// URL 在原始字节层共享（见 loadRawData），各尺寸只各自解码、各自
    /// 按尺寸键存内存；磁盘文件本身早已按 URL 共享。
    @discardableResult
    func loadDetailed(url: URL, downsampleToWidth: CGFloat? = nil, completion: @escaping (Result<UIImage, BearyImageLoadError>) -> Void) -> URLSessionDataTask? {
        // 第七轮 #6：入口只读一次账号快照，整条链路（键生成、内存读、
        // 磁盘读 / 网络写盘）都用它；后台预热与主线程 setAccount 交错
        // 时，一次加载内不再出现新旧两个桶。
        let accountSnapshot = currentAccountId
        let key = memoryKey(for: url, downsampleToWidth: downsampleToWidth, bucket: accountSnapshot)
        // S2：请求发起时固定 bucket，整条链路（磁盘读 / 网络写盘）都用它；
        // 内存快路的交付复核同样认它。
        let bucket = accountSnapshot
        // 审计 22 项：发起时固定该桶代次，落盘前再次校验（见网络与
        // 磁盘两支的写盘点）；purge/evict 推进代次后，旧写入弃写不落盘。
        // A5：代次先于内存读固定——逐出夹在读与取代次之间时，戳代次
        // 晚于此处捕获的代次，交付复核才能拦住已派发的旧图。
        let capturedGeneration = generation(for: bucket)
        // 审计 23 项：内存命中先验过期与代次，过期或代次已变即视为
        // 未命中、继续走磁盘/网络，不再无时间戳直接返回。
        if let entry = cachedMemoryEntry(forKey: key, bucket: bucket) {
            // A5：内存快路不再派发即交付——主线程回调前再复核账号、
            // 到期与逐出戳；转私密/切号夹在命中与交付之间时旧图不再画出来。
            let img = entry.image
            let expiresAt = entry.expiresAt
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // 缓存优先：守卫失败不再静默丢掉——给调用方一个取消终态，
                // 调用方据此摘圈／清在途标记，不再永久转圈（见 bearySetImage）。
                guard self.currentAccountId == bucket,
                      Date() < expiresAt,
                      !self.isSuppressedByEviction(key: key, capturedGeneration: capturedGeneration) else {
                    completion(.failure(.cancelled))
                    return
                }
                completion(.success(img))
            }
            return nil
        }
        let subscriberId = UUID()
        let proxy = CoalescedImageTask(loader: self, key: key, id: subscriberId)
        inFlightLock.lock()
        if let existing = inFlight[key] {
            existing.subscribers.append((id: subscriberId, completion: completion))
            inFlightLock.unlock()
            return proxy
        }
        inFlightLock.unlock()
        let entry = InFlightImageLoad()
        entry.subscribers.append((id: subscriberId, completion: completion))
        // B4：原始字节按账号 + 完整 URL 共享——先订原始字节（同 URL 不同
        // 尺寸合并为一次磁盘读与一次下载），再把尺寸记录插表；解码与内存
        // 仍按尺寸各做各的。原始订阅先于插表建立，取消路径总能找到它。
        // 原始回包在后台队列执行，解码转 diskAndDecodeQueue 做，不占主线程。
        // 图片加载失败自动重试一次（静默重试，不改加载态、不 toast、
        // 不用三点）：首次失败（网络／脏数据／解码失败）后立即再发一次；
        // 取消不重试，第二次失败即按现有失败态交付——离线时两次失败即停。
        // 重试复用同一在途记录与订阅表，调用方只收到一次最终回调；
        // entry.finishing 在失败分支复位，否则重试回包会被 live 门拦住。
        func startRawLoad(attempt: Int) {
            let (rawKey, rawId) = loadRawData(for: url, bucket: bucket) { [weak self, weak entry] result in
                guard let self = self, let entry = entry else { return }
                self.inFlightLock.lock()
                let live = self.inFlight[key] === entry && !entry.subscribers.isEmpty && !entry.finishing
                self.inFlightLock.unlock()
                guard live else { return }
                // 审计 r1-images 第 1 项：完成方先置位、不摘表——解码/交付
                // 期间同键新加载挂到同一记录上，交付时一并分发。
                self.inFlightLock.lock()
                entry.finishing = true
                self.inFlightLock.unlock()
                switch result {
                case .failure(let err):
                    if attempt == 0 {
                        switch err {
                        case .cancelled:
                            self.finishDelivery(entry: entry, key: key, bucket: bucket, capturedGeneration: capturedGeneration, expiresAt: nil, result: .failure(err))
                        default:
                            self.inFlightLock.lock()
                            entry.finishing = false
                            self.inFlightLock.unlock()
                            startRawLoad(attempt: 1)
                        }
                    } else {
                        self.finishDelivery(entry: entry, key: key, bucket: bucket, capturedGeneration: capturedGeneration, expiresAt: nil, result: .failure(err))
                    }
                case .success(let raw):
                    // S4：解码进后台队列（与磁盘解码共用 diskAndDecodeQueue，信号量限 2 路
                    // 并发）；原始回包队列立即释放，一张图的解码不再拖住后续回包。
                    // entry.finishing 已在上面置位，解码期间同键新订阅仍挂同一记录、
                    // 交付时一并分发，不再因摘表过早另起加载链。
                    // S1 校验（HTTP/MIME）与写盘已在原始字节层（loadRawData）做过，
                    // 这里只解码、存内存、交付，不再重复校验与写盘。
                    Self.diskAndDecodeQueue.async { [weak self, weak entry] in
                        guard let self = self, let entry = entry else { return }
                        _ = Self.networkDecodeSemaphore.wait()
                        let img = BearyImageLoader.decodedImage(data: raw.data, downsampleToWidth: downsampleToWidth)
                        Self.networkDecodeSemaphore.signal()
                        guard let img = img else {
                            if attempt == 0 {
                                self.inFlightLock.lock()
                                entry.finishing = false
                                self.inFlightLock.unlock()
                                startRawLoad(attempt: 1)
                            } else {
                                self.finishDelivery(entry: entry, key: key, bucket: bucket, capturedGeneration: capturedGeneration, expiresAt: nil, result: .failure(.invalidData))
                            }
                            return
                        }
                        // 审计 22 项：写内存前验代次，代次已变即不写内存（磁盘
                        // 文件本身已被 purge/evict 删掉或即将删掉，读到的是删除前
                        // 已解码在手的旧字节，不得再留存）；交付走 finishDelivery，
                        // 其内另按逐出戳核对。
                        // A5：内存与交付共用原始字节的到期时间（磁盘支为磁盘剩余
                        // TTL、网络支为现在 + 24 小时），与 HEAD 的口径一致。
                        if capturedGeneration == self.generation(for: bucket) {
                            self.storeMemory(img, forKey: key, bucket: bucket, generation: capturedGeneration, expiresAt: raw.expiresAt)
                        }
                        self.finishDelivery(entry: entry, key: key, bucket: bucket, capturedGeneration: capturedGeneration, expiresAt: raw.expiresAt, result: .success(img))
                    }
                }
            }
            entry.rawKey = rawKey
            entry.rawId = rawId
        }
        startRawLoad(attempt: 0)
        inFlightLock.lock()
        if let existing = inFlight[key] {
            // 插表竞态：已有后来者先插表，本次的尺寸记录直接丢弃（订阅挂到
            // 已有的记录上；本次的原始订阅成孤儿，其完成回调见 inFlight 已
            // 不是本记录即退出，不解码、不交付，随原始加载完成即摘除）。
            existing.subscribers.append((id: subscriberId, completion: completion))
            inFlightLock.unlock()
            return proxy
        }
        inFlight[key] = entry
        inFlightLock.unlock()
        return proxy
    }
}

// MARK: - App 级网络可达性（P0-3：从 BearyImagePrefetcher 抽取的共享入口）

/// App 级网络可达性：全 App 共用的一份 NWPathMonitor（此前只活在
/// BearyImagePrefetcher 里；各处自起 monitor 会重复监听、首报口径分裂）。
/// 唯一事实源：isOnline、isPathKnown、isConstrained、isWiFi 均由同一份
/// path 快照导出；变化时主队列发 bearyReachabilityDidChange，
/// userInfo 带 isOnline。
/// 首报前口径：isOnline 初值 true——未确认前不报离线，离线横幅只在首报
/// 确认不通后才出现，不闪一下；预取预算仍按“未知即零”算（见
/// BearyImagePrefetcher，与抽取前一致），两者不共用初值。
/// retryOnceWhenOnline 是“失败首拉联网重试一次”的唯一入口：已在线且
/// 首报已到时下一 runloop 跑一次；离线或首报未到时排队，等下一次回到
/// 在线才跑一次，跑完即弃，永不重复。
final class BearyReachability {
    static let shared = BearyReachability()

    private let lock = NSLock()
    private var monitor: NWPathMonitor?
    private var monitorStarted = false
    private var pendingRetries: [() -> Void] = []
    private let queue = DispatchQueue(label: "com.beary.reachability", qos: .utility)

    /// 首报未到前为 true：不误报离线。首报后按 path.status 实况。
    private(set) var isOnline = true
    /// 首报是否已到。首报前预取预算为零、重试排队，均以此为准。
    private(set) var isPathKnown = false
    /// 低数据模式：仍算在线（横幅不出现），只影响预取预算。
    private(set) var isConstrained = false
    /// 当前路径是否走 Wi-Fi（预取预算分档用）。
    private(set) var isWiFi = false

    private init() {}

    /// 幂等启动：App 启动（SceneDelegate）与首次预取（BearyImagePrefetcher）
    /// 谁先到谁启动，只起一份 monitor。
    func start() {
        lock.lock()
        let started = monitorStarted
        lock.unlock()
        if started { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            self.lock.lock()
            self.isPathKnown = true
            let online = path.status == .satisfied
            self.isOnline = online
            self.isConstrained = path.isConstrained
            self.isWiFi = path.usesInterfaceType(.wifi)
            // 回到在线才放行排队重试：离线期间的排队项至此一次清掉，
            // 不再留到下一次；在线首报同样触发（冷启动首报未到前排队的重试）。
            let retries = online ? self.pendingRetries : []
            if online { self.pendingRetries = [] }
            self.lock.unlock()
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .bearyReachabilityDidChange, object: self, userInfo: ["isOnline": online])
                for retry in retries { retry() }
            }
        }
        monitor.start(queue: queue)
        lock.lock()
        self.monitor = monitor
        monitorStarted = true
        lock.unlock()
    }

    /// 失败首拉的联网重试一次（P0-3）：work 恒在主队列跑一次。
    /// 已在线（且首报已到）时下一 runloop 即跑；离线或首报未到时排队，
    /// 等下一次回到在线才跑，跑完即弃；多次注册各跑一次，调用方自己
    /// 用标志位保证每轮失败只注册一次。
    func retryOnceWhenOnline(_ work: @escaping () -> Void) {
        lock.lock()
        let known = isPathKnown
        let online = isOnline
        if known && online {
            lock.unlock()
            DispatchQueue.main.async { work() }
            return
        }
        pendingRetries.append(work)
        lock.unlock()
        // 首报未到也可能 monitor 尚未启动（极早期调用）：补启动，
        // 否则排队项永远等不到首报。
        start()
    }
}

// MARK: - 图片预热（秒开批：只预热缩略图）

/// 预热窗口口径（纯值类型，与 NWPathMonitor 解耦，便于按口径复核）：
/// Wi-Fi 积极、蜂窝收敛、受限/无网为零；未知网络先按蜂窝收敛算，
/// 绝不在 monitor 首报前按 Wi-Fi 放量。
/// 蜂窝按接口类型判定：常规蜂窝 isExpensive 为 true 仍走轻量档，不再
/// 因昂贵归零；低数据模式（isConstrained）保持零预算——受限 Wi-Fi
/// 不再拿 Wi-Fi 积极预算；三档数值本身不动。
struct BearyImagePrefetchBudget {
    let maxEntries: Int
    let maxThumbsPerEntry: Int
    let maxURLs: Int
    static let none = BearyImagePrefetchBudget(maxEntries: 0, maxThumbsPerEntry: 0, maxURLs: 0)
    static func forNetwork(isSatisfied: Bool, isConstrained: Bool, isWiFi: Bool, pathKnown: Bool) -> BearyImagePrefetchBudget {
        if !isSatisfied || isConstrained { return .none }
        if isWiFi { return BearyImagePrefetchBudget(maxEntries: 10, maxThumbsPerEntry: 2, maxURLs: 16) }
        // 蜂窝（含路径未知，pathKnown 仅作口径标注、预算同蜂窝档）：
        // 下一屏只取前 4 篇、每篇首图，合计不超过 4 张。
        _ = pathKnown
        return BearyImagePrefetchBudget(maxEntries: 4, maxThumbsPerEntry: 1, maxURLs: 4)
    }
}

/// 下一屏缩略图预热：只下 thumb（key+'_t'），绝不预热原图；只走
/// BearyImageLoader.loadDetailed，故内存/磁盘缓存、账号桶、在途合并、
/// 重定向守门、HTTP/MIME 校验与 200MB 磁盘上限全部复用现行口径，
/// 预热命中的图与 cell 按需加载走同一份磁盘数据。
/// 不抢首屏：只在滚动停稳（didEndDecelerating / 不减速的 didEndDragging）
/// 与切回本页时触发，逐张错峰 0.15s 起步（首张再等 0.25s），新滚动
/// 开始即 cancel（在途预热订阅摘除；若与可见 cell 合并在途，可见侧
/// 的下载不受影响）；预热失败静默丢弃，不 toast、不另行重试、不亮失败态。
/// 私密口径：只预热当前 viewer 可见的篇——已公开，或作者是本人；
/// 占位篇（placeholder）与他人私密篇一律跳过，不进任何缓存桶。
/// 账号隔离：窗口计算时快照当前账号桶，换号后旧桶的 warmed 与 pending
/// 集合双双清零，且 loadDetailed 发起时已固定 bucket，夹在请求与回包
/// 之间的切号不会把图写进新号桶（与 loader 的 S2 同口径）。
/// 排队与完成分开记：pending = 已排队未出结果（错峰待起或在途），
/// warmed = 已成功预热完成（键 → 成功完成时间）。建任务前只记 pending，
/// 成功回调才移入 warmed；取消或失败只清 pending，warmed 里的已完成项
/// 不受影响。warmed 带 24 小时过期与 500 条上限（见 warmedTTL／
/// warmedMaxEntries）：过期或超限淘汰后，下次触发重新排队，不再永久
/// “已预热”。因此取消/失败的 URL 下次触发可重新排队，而不再是永久
/// “已预热”；本进程内同一 URL 不重复排队靠 pending + warmed 两集合
/// 共同保证（warmed 的“已见过”以未过期为准）。
/// 卡片键对齐：预热传卡片同款下采样宽度（strip × scale，见
/// bearyStripWidth(forKey:dims:height:) 同口径），使预热
/// 解码图与卡片显示走同一内存键，不再全尺寸解码后仍命中不了。
final class BearyImagePrefetcher {
    static let shared = BearyImagePrefetcher()
    private let lock = NSLock()
    /// P0-3：monitor 已抽到 BearyReachability.shared（App 级唯一一份），
    /// 此处只订阅其变化广播、不再自起 monitor；token 由单例长期持有，
    /// 释放即停订（单例不释放）。
    private var reachabilityObserver: NSObjectProtocol?
    private var reachabilitySubscribed = false
    private var pathKnown = false
    private var pathSatisfied = false
    private var pathConstrained = false
    private var pathWiFi = false
    private var generation = 0
    /// 首报未到时被跳过的那一次预取请求（entries＋锚点＋viewerId），
    /// 连同存入时代次一起记下；首报到达时重放一次，代次已变（滚动/
    /// 离页调过 cancel，或已有新触发）则丢弃。只存一份：新触发到
    /// 来时若仍跳过直接覆盖旧意图；已知路径下的零预算（断网/昂贵/
    /// 受限）不存——重放预算仍为零，存了也无意义。
    private var pendingIntent: (entries: [Entry], lastVisibleIndex: Int, viewerId: Int?, generation: Int)?
    private var inFlight: [URLSessionDataTask] = []
    private var pending: Set<String> = []
    /// 第十轮 04：warmed 是带过期与上限的近期成功记录，不是永久集合。
    /// TTL 与图片缓存本身的有效期同口径（BearyImageLoader.diskCacheMaxAge，
    /// 24 小时）：预热记录不比它跟踪的数据活得久——内存条目 expiresAt
    /// 与磁盘 mtime 校验都以 24 小时为准，过期即视为未预热，下次触发
    /// 重新排队。容量上限 500：单次触发最多 16 个 URL（见
    /// BearyImagePrefetchBudget），500 条覆盖数十屏的浏览量、同时给
    /// 无界增长封顶；键是短字符串＋时间戳，总量在几十 KB 级。超限时
    /// 先清过期、再按时间最旧淘汰。残留窗口：内存被系统逐出或磁盘
    /// 触顶淘汰仍可能早于 TTL 失效，代价只是错过一次提前预热，滑到
    /// 该屏时 cell 仍按需加载，不缺图。
    private static let warmedTTL: TimeInterval = BearyImageLoader.diskCacheMaxAge
    private static let warmedMaxEntries = 500
    private var warmed: [String: Date] = [:]
    private var warmedBucketKey: String?
    private let queue = DispatchQueue(label: "com.beary.image-prefetch", qos: .utility)

    /// 以下两处均要求调用方已持 lock（warmed 只在锁内读写）。
    /// 过期即视为未预热：命中时若已过期，顺手清掉、当未见过。
    private func isWarmed(_ key: String) -> Bool {
        guard let at = warmed[key] else { return false }
        if Date().timeIntervalSince(at) >= Self.warmedTTL {
            warmed.removeValue(forKey: key)
            return false
        }
        return true
    }

    /// 记一次成功预热：先清过期，再记入当前时间，超限时按时间最旧淘汰。
    private func noteWarmed(_ key: String) {
        let now = Date()
        warmed = warmed.filter { now.timeIntervalSince($0.value) < Self.warmedTTL }
        warmed[key] = now
        while warmed.count > Self.warmedMaxEntries {
            guard let oldest = warmed.min(by: { $0.value < $1.value })?.key else { break }
            warmed.removeValue(forKey: oldest)
        }
    }

    /// P0-3：接共享 reachability（抽取后 monitor 唯一归属 BearyReachability，
    /// 此处只读快照、不再自起 monitor）。订阅前先按共享快照同步一次：
    /// monitor 可能已由 SceneDelegate 在启动时起好、首报已到，订阅后
    /// 再等变化会永远拿不到首报。
    private func ensureMonitor() {
        lock.lock()
        let subscribed = reachabilitySubscribed
        lock.unlock()
        if subscribed { return }
        BearyReachability.shared.start()
        syncSnapshotFromShared()
        let observer = NotificationCenter.default.addObserver(forName: .bearyReachabilityDidChange, object: BearyReachability.shared, queue: .main) { [weak self] _ in
            self?.syncSnapshotFromShared()
        }
        lock.lock()
        reachabilityObserver = observer
        reachabilitySubscribed = true
        lock.unlock()
    }

    /// 从共享 reachability 同步路径快照。首报前 BearyReachability.isOnline
    /// 恒为 true（不误报离线），预算口径须按“未知即不通”算：只有已知
    /// 且在线才算 satisfied，与抽取前 pathSatisfied 初值 false 一致。
    /// 首报到达（未知→已知）且此前有因首报未到被跳过的预取意图时，
    /// 按旧口径在主队列重放一次；代次已变说明意图已离屏或被新触发取代，
    /// 直接丢弃。
    private func syncSnapshotFromShared() {
        lock.lock()
        let wasKnown = pathKnown
        let shared = BearyReachability.shared
        pathKnown = shared.isPathKnown
        pathSatisfied = shared.isPathKnown && shared.isOnline
        pathConstrained = shared.isConstrained
        pathWiFi = shared.isWiFi
        let firstReport = !wasKnown && pathKnown
        let intent = firstReport ? pendingIntent : nil
        if firstReport { pendingIntent = nil }
        lock.unlock()
        if let intent = intent {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                let stillCurrent = self.generation == intent.generation
                self.lock.unlock()
                guard stillCurrent else { return }
                self.prefetch(entries: intent.entries, lastVisibleIndex: intent.lastVisibleIndex, viewerId: intent.viewerId)
            }
        }
    }

    private func currentBudget() -> BearyImagePrefetchBudget {
        lock.lock()
        let budget = BearyImagePrefetchBudget.forNetwork(isSatisfied: pathSatisfied, isConstrained: pathConstrained, isWiFi: pathWiFi, pathKnown: pathKnown)
        lock.unlock()
        return budget
    }

    /// entries 为当前列表全量顺序；lastVisibleIndex 为最后可见行下标
    ///（无可见行时传 -1，即从头预热）；viewerId 为当前登录用户 id，
    ///游客传 nil（此时只预热公开篇）。
    func prefetch(entries: [Entry], lastVisibleIndex: Int, viewerId: Int?) {
        // 流量节省程序开时不预加载后面的图片（只加载当前可见内容，
        // 滑到哪加载到哪，不提前拉原图）。
        guard !BearyDataSaver.isEnabled else { return }
        ensureMonitor()
        let budget = currentBudget()
        guard budget.maxURLs > 0 else {
            // 首报未到（monitor 刚 start、pathUpdateHandler 尚未回调）：
            // 此时预算恒为零，本次触发直接跳过会永久丢失——把请求存
            // 为待处理意图，首报到达且预算非零时重放一次。已知路径
            // 下的零预算不存；重放仍按当时实际预算执行，不因等待放量。
            lock.lock()
            let known = pathKnown
            if !known {
                pendingIntent = (entries: entries, lastVisibleIndex: lastVisibleIndex, viewerId: viewerId, generation: generation)
            }
            lock.unlock()
            return
        }
        let bucketKey = BearyImageLoader.shared.currentAccountId.map(String.init) ?? "guest"
        lock.lock()
        if warmedBucketKey != bucketKey {
            warmed.removeAll()
            pending.removeAll()
            warmedBucketKey = bucketKey
        }
        lock.unlock()
        // 本触发只收集、暂不记 pending：已完成（warmed）或已在途
        //（pending）的 URL 跳过；若收集为空则原触发原样保留、不取代。
        var items: [(url: URL, downsampleToWidth: CGFloat, warmedKey: String)] = []
        let start = lastVisibleIndex + 1
        guard start < entries.count else { return }
        for entry in entries[start..<min(entries.count, start + budget.maxEntries)] {
            if items.count >= budget.maxURLs { break }
            if entry.placeholder == true { continue }
            let mine = entry.isMine == true || (viewerId != nil && entry.authorId == viewerId)
            if entry.isPublic != true && !mine { continue }
            guard let keys = entry.images else { continue }
            for key in keys.prefix(budget.maxThumbsPerEntry) {
                if items.count >= budget.maxURLs { break }
                if key.isEmpty { continue }
                // 卡片糊同款：预热与卡片同口径的全尺寸图，缩略图 URL 预热了卡片也用不上。
                guard let url = BearyImageURLs.imageURL(key: key, thumb: false) else { continue }
                let warmedKey = bucketKey + "|" + url.absoluteString
                lock.lock()
                let seen = isWarmed(warmedKey) || pending.contains(warmedKey)
                lock.unlock()
                if seen { continue }
                let strip = bearyStripWidth(forKey: key, dims: entry.imgDims, height: BearyImageStrip.height)
                items.append((url: url, downsampleToWidth: strip * UIScreen.main.scale, warmedKey: warmedKey))
            }
        }
        guard !items.isEmpty else { return }
        // 新触发取代旧触发：旧在途预热订阅全部摘除，错峰队列里的旧代次
        // 直接跳过；旧 pending 一并清除（旧回调因订阅摘除不会再到，
        // 不清则旧 URL 永久卡在排队态、再也排不进新触发）。
        lock.lock()
        generation += 1
        let gen = generation
        let oldTasks = inFlight
        inFlight.removeAll()
        pending.removeAll()
        for item in items { pending.insert(item.warmedKey) }
        lock.unlock()
        for task in oldTasks { task.cancel() }
        for (index, item) in items.enumerated() {
            let delay = 0.25 + 0.15 * Double(index)
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self else { return }
                // 预算快照取在锁外（currentBudget 自带锁），代次判定在锁内：
                // 先判代次再用预算结论——旧代次跳过时绝不碰 pending，
                // 否则会误删新代次重排同一 URL 的排队记录。
                let budgetNowEmpty = self.currentBudget().maxURLs == 0
                self.lock.lock()
                guard self.generation == gen else {
                    self.lock.unlock()
                    return
                }
                // 流量口径中途变受限/断网/昂贵时，剩余错峰项直接停，
                // 不再起新下载；本项排队记录清除，下次触发可重新排队。
                if budgetNowEmpty {
                    self.pending.remove(item.warmedKey)
                    self.lock.unlock()
                    return
                }
                // 建任务与登记同锁内完成：cancel 漏不掉刚起的任务。
                // 下采样宽度传卡片同款，内存键与卡片显示一致。
                let task = BearyImageLoader.shared.loadDetailed(url: item.url, downsampleToWidth: item.downsampleToWidth) { [weak self] result in
                    guard let self = self else { return }
                    self.lock.lock()
                    self.pending.remove(item.warmedKey)
                    // 成功才记完成；失败（含取消）只清排队记录。
                    // 切号后到的旧桶回包不记入新桶（键含桶前缀，兼防串桶）。
                    if case .success = result, self.warmedBucketKey == bucketKey {
                        self.noteWarmed(item.warmedKey)
                    }
                    self.lock.unlock()
                    // 预热失败静默丢弃：不 toast、不另行重试；滑到该屏时 cell
                    // 仍按需加载，不会因预热失败而缺图。
                }
                if let task = task { self.inFlight.append(task) }
                self.lock.unlock()
            }
        }
    }

    /// 滚动开始 / 离页时调用：代次 +1 使错峰队列余项作废，已起任务取消订阅。
    /// 只清排队记录（pending）：已成功预热的 warmed 不动；取消的 URL
    /// 下次触发可重新排队，不再永久标记为“已经预热”。
    func cancel() {
        lock.lock()
        generation += 1
        let tasks = inFlight
        inFlight.removeAll()
        pending.removeAll()
        pendingIntent = nil
        lock.unlock()
        for task in tasks { task.cancel() }
    }
}

private var bearyImageTaskKey: UInt8 = 0
private var bearyImageURLKey: UInt8 = 0
private var bearyImageRingKey: UInt8 = 0
private var bearyImageFullLoadedKey: UInt8 = 0
private var bearyImageRequestStartedAtKey: UInt8 = 0
private var bearyImageShownKindKey: UInt8 = 0
private var bearyImageLoadGenerationKey: UInt8 = 0

/// 已显示图是缩略图还是完整图（审计跳动第 1 项）：只凭 image != nil
/// 分不清“只有缩略图”与“完整图已到”，同图重配/重试会误判；由
/// bearySetImage / bearySetImageWithBlurUp 在每次赋值时同步维护。
private enum BearyShownImageKind: Int {
    case none = 0
    case thumbnail = 1
    case full = 2
}

extension UIView {
    /// 动画批 11 号离屏停播：递归停掉子树内全部 BearyEmoteView。cell 的
    /// prepareForReuse 只停心情位属性，回应流 chips 只有子树遍历能覆盖；
    /// 停播幂等，重复调用无害。
    func stopAllBearyEmotes() {
        if let emote = self as? BearyEmoteView {
            emote.stop()
        }
        for sub in subviews {
            sub.stopAllBearyEmotes()
        }
    }
}

extension UIImageView {
    /// cell 复用时取消上一个未完成的下载，避免图片串位。
    /// G23：调用前先记下本次目标 URL，回调时比对再设图——旧任务恰在
    /// 取消前完成时不再覆盖新图；url=nil 时清掉旧目标，旧回调一律丢弃。
    /// F10：onFailure 透传失败原因（网络失败/脏数据），供各页放重试 UI；
    /// 默认 nil，不传时行为与旧版完全一致（静默保留 placeholder）。
    /// 被取消的回调不触发 onFailure（复用/换图是正常路径）。
    /// S10：downsampleToWidth 透传给 BearyImageLoader.loadDetailed（bearySetImage
    /// 本来就走 loadDetailed 而非 load，onFailure 需 Result 区分取消与失败）；
    /// 它放在 onFailure 之前，使 onFailure 仍为末尾闭包参数，现有尾随闭包调用点不用改。
    /// 图片加载转圈（网页同款，不用下拉刷新 icon_refresh）：加载中在图框中央挂
    /// 18pt 网页圆环（BearyWebRingSpinnerView），图到/失败/取消/复用清图时摘掉；
    /// 失败态一字不动（仍走 onFailure 的重试 UI）。有占位图时不挂转圈——
    /// 占位图本身就是可见内容，网页环在图片之下、有图时也看不见。
    /// 图到时若转圈已亮过（加载 ≥0.15s），图片 0.26s 淡入；瞬时命中缓存时直设不闪。
    /// 减动效开启时直设不淡入（走 BearyMotion.animated 口径，不另起判断）。
    private func bearyAttachWebRingSpinner() {
        bearyRemoveWebRingSpinner()
        let ring = BearyWebRingSpinnerView()
        addSubview(ring)
        NSLayoutConstraint.activate([
            ring.centerXAnchor.constraint(equalTo: centerXAnchor),
            ring.centerYAnchor.constraint(equalTo: centerYAnchor),
            ring.widthAnchor.constraint(equalToConstant: 18),
            ring.heightAnchor.constraint(equalToConstant: 18),
        ])
        ring.startSpinning()
        objc_setAssociatedObject(self, &bearyImageRingKey, ring, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func bearyRemoveWebRingSpinner() {
        if let ring = objc_getAssociatedObject(self, &bearyImageRingKey) as? BearyWebRingSpinnerView {
            ring.stopSpinning()
            ring.removeFromSuperview()
        }
        objc_setAssociatedObject(self, &bearyImageRingKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// 完整图是否已成功显示（与“只有缩略图”区分）：BlurUp 小图成功后
    /// image 已非空，但完整图未到；重试/重配时只凭 image != nil 会误判
    /// 为已加载完成而直接返回，导致完整图永远不再请求。
    private var bearyImageFullLoaded: Bool {
        get { (objc_getAssociatedObject(self, &bearyImageFullLoadedKey) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, &bearyImageFullLoadedKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// 当前 URL 的请求是否仍有效（审计跳动第 1 项）：发起时记下时间，
    /// 回调终态（成功/非取消失败）时清掉；被取消的回调不碰它（新请求
    /// 已接管，旧回调的 current == url 守卫也会先拦住）。
    /// 任务槽不能用来判断在途——loadDetailed 返回的合并代理任务从不
    /// 改 state，内存命中时还直接返回 nil 任务、主线程异步交付。
    /// 任务槽非空（网络链路）：300 秒无交付视为已死（purge/逐出取消
    /// 订阅时不回调），放行重发；任务槽为空只发生在内存命中：发起后
    /// 5 秒内视为在途，超了就当作交付已被吞掉（切号/过期/逐出），可重发。
    private var bearyImageRequestInFlight: Bool {
        guard let startedAt = objc_getAssociatedObject(self, &bearyImageRequestStartedAtKey) as? Date else { return false }
        let age = Date().timeIntervalSince(startedAt)
        if objc_getAssociatedObject(self, &bearyImageTaskKey) is URLSessionDataTask {
            return age < 300
        }
        return age < 5
    }

    private func bearyImageRequestStarted() {
        objc_setAssociatedObject(self, &bearyImageRequestStartedAtKey, Date(), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func bearyImageRequestFinished() {
        objc_setAssociatedObject(self, &bearyImageRequestStartedAtKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// 当前显示的图是缩略图还是完整图（审计跳动第 1 项；重试分支共用）：
    /// 只在本扩展内给 image 赋值时同步改，外部不直接改这些 imageView。
    private var bearyShownImageKind: BearyShownImageKind {
        get { BearyShownImageKind(rawValue: (objc_getAssociatedObject(self, &bearyImageShownKindKey) as? NSNumber)?.intValue ?? 0) ?? .none }
        set { objc_setAssociatedObject(self, &bearyImageShownKindKey, NSNumber(value: newValue.rawValue), .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// 本 imageView 上发起的加载代次（缓存优先）：每次 bearySetImage /
    /// bearySetImageWithBlurUp 起新加载时 +1；取消终态只在代次仍是
    /// 本次加载时才摘圈／清在途标记——同 URL 重发后到的旧取消回调不得
    /// 摘掉新加载的圈。
    private var bearyImageLoadGeneration: Int {
        get { (objc_getAssociatedObject(self, &bearyImageLoadGenerationKey) as? NSNumber)?.intValue ?? 0 }
        set { objc_setAssociatedObject(self, &bearyImageLoadGenerationKey, NSNumber(value: newValue), .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    func bearySetImage(url: URL?, placeholder: UIImage? = nil, downsampleToWidth: CGFloat? = nil, onSuccess: ((UIImage) -> Void)? = nil, onFailure: ((BearyImageLoadError) -> Void)? = nil) {
        // HDR 上屏：iOS 17+ 的 UIImageView 默认按 SDR 渲染，须显式开 .high 才亮起来；
        // 非 HDR 内容开 .high 与不开视觉一致（WWDC 2023），故不按图 gating，全量开。
        // iOS 16 无此属性，带增益图的图自动按 HDR 渲染，不用管。
        if #available(iOS 17.0, *) { preferredImageDynamicRange = .high }
        // 同图重配：目标与当前一致时保留——在途请求继续跑，不取消；
        // 完整图或缩略图已显示，不重下；有占位图时同样保留（占位图
        // 本身就是可见内容）。只有 URL 变了、或上次已失败（无在途
        // 请求、无显示图、无占位图）才走下面的取消＋重加载。
        // 旧判断只看 image != nil：在途加载时 image 还是 nil，重配会
        // 取消旧请求再重发（审计跳动第 1 项）。
        if let url = url, url == (objc_getAssociatedObject(self, &bearyImageURLKey) as? URL),
           bearyImageRequestInFlight || bearyShownImageKind != .none || self.image != nil {
            return
        }
        if let old = objc_getAssociatedObject(self, &bearyImageTaskKey) as? URLSessionDataTask {
            old.cancel()
        }
        bearyRemoveWebRingSpinner()
        objc_setAssociatedObject(self, &bearyImageURLKey, url, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        // 缓存优先：同桶内存／磁盘里已有最新图时先同步画出来，不从空白＋
        // 转圈开始；仍走下面异步加载做后台刷新（命中内存即瞬时回包，不闪）。
        // 无缓存时行为与旧版一致（占位图／转圈）。
        let cachedImage = url.flatMap { BearyImageLoader.shared.cachedImageIncludingDisk(url: $0, downsampleToWidth: downsampleToWidth) }
        if let cachedImage = cachedImage {
            self.image = cachedImage
            bearyImageFullLoaded = true
            bearyShownImageKind = .full
        } else {
            self.image = placeholder
            bearyImageFullLoaded = false
            bearyShownImageKind = .none
        }
        guard let url = url else {
            objc_setAssociatedObject(self, &bearyImageTaskKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            bearyImageRequestFinished()
            return
        }
        if placeholder == nil && cachedImage == nil {
            bearyAttachWebRingSpinner()
        }
        let startedAt = Date()
        bearyImageRequestStarted()
        let loadGeneration = bearyImageLoadGeneration + 1
        bearyImageLoadGeneration = loadGeneration
        let task = BearyImageLoader.shared.loadDetailed(url: url, downsampleToWidth: downsampleToWidth) { [weak self] result in
            guard let self = self else { return }
            let current = objc_getAssociatedObject(self, &bearyImageURLKey) as? URL
            guard current == url else { return }
            // 取消是终态：交付被守卫丢掉（切号／过期／逐出）时，本次加载
            // 仍是当前代次才摘圈、清在途标记，不当失败出重试 UI、不动已画的图；
            // 代次已变（同 URL 重发）时旧回调不碰新加载的圈。
            if case .failure(let err) = result, case .cancelled = err {
                if loadGeneration == self.bearyImageLoadGeneration {
                    self.bearyRemoveWebRingSpinner()
                    self.bearyImageRequestFinished()
                }
                return
            }
            self.bearyRemoveWebRingSpinner()
            self.bearyImageRequestFinished()
            switch result {
            case .success(let img):
                self.bearyImageFullLoaded = true
                self.bearyShownImageKind = .full
                onSuccess?(img)
                let slowLoad = Date().timeIntervalSince(startedAt) >= 0.15
                if slowLoad && self.alpha == 1 && BearyMotion.animated(true) {
                    self.alpha = 0
                    self.image = img
                    UIView.animate(withDuration: BearyMotion.normal) { self.alpha = 1 }
                } else {
                    self.image = img
                }
            case .failure(let err):
                onFailure?(err)
            }
        }
        objc_setAssociatedObject(self, &bearyImageTaskKey, task, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// 图片模糊到清晰（加载三件套第 2 项）：先用 32px 下采样小图当同色调
    /// 模糊占位（小图放大即模糊，不另起下载——与原图共用一份磁盘字节、
    /// 同一内存键族），原图到后从模糊变清晰，同时从 1.04 倍缩到 1 倍
    /// （transform + opacity，0.3s）；瞬时命中缓存时直设不闪。
    /// 容器尺寸由调用方预先固定（卡片图片条 216 高、宽按宽高比预留），
    /// 本方法不改布局、不跳动；小图失败不挡原图加载。
    func bearySetImageWithBlurUp(url: URL?, downsampleToWidth: CGFloat? = nil, onSuccess: ((UIImage) -> Void)? = nil, onFailure: ((BearyImageLoadError) -> Void)? = nil, forceRetry: Bool = false) {
        // HDR 上屏：与 bearySetImage 同口径（iOS 17+ 开 .high，SDR 不受影响）。
        if #available(iOS 17.0, *) { preferredImageDynamicRange = .high }
        // 同图重配：目标与当前一致时保留——在途请求（小图或完整图）
        // 继续跑，不取消、不清 nil；完整图已显示，不重下。
        // 只有 URL 变了、或上次两路都已失败（无在途请求、无显示图）
        // 才走下面的取消＋重加载。
        // 旧判断只看 image != nil：小图未到时 image 还是 nil，重配会
        // 取消旧请求再重发（审计跳动第 1 项）。
        // 只有缩略图时不算加载完成（#1764）：重配要重新请求完整图；
        // forceRetry（重试按钮）绕过守卫，一定重新请求。
        if !forceRetry, let url = url, url == (objc_getAssociatedObject(self, &bearyImageURLKey) as? URL),
           bearyImageRequestInFlight || (self.image != nil && bearyImageFullLoaded) {
            return
        }
        if let old = objc_getAssociatedObject(self, &bearyImageTaskKey) as? URLSessionDataTask {
            old.cancel()
        }
        bearyRemoveWebRingSpinner()
        objc_setAssociatedObject(self, &bearyImageURLKey, url, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        transform = .identity
        alpha = 1
        self.image = nil
        bearyImageFullLoaded = false
        bearyShownImageKind = .none
        guard let url = url else {
            objc_setAssociatedObject(self, &bearyImageTaskKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            bearyImageRequestFinished()
            return
        }
        // 不挂转圈：小图未到之前只留固定尺寸空框，小图一到即为模糊占位
        //（2026-11-22：转圈与模糊占位同时出现，去掉转圈；头像仍走
        // bearySetImage 的圈，不动）。
        let startedAt = Date()
        bearyImageRequestStarted()
        let loadGeneration = bearyImageLoadGeneration + 1
        bearyImageLoadGeneration = loadGeneration
        // 缓存优先：内存里已有完整图时直接画，不再走 32px 小图；
        // 磁盘里有原始字节时先同步解 32px 小图当模糊占位（下采样解码，快），
        // 再走下面完整图刷新。两路都未命中时走原有小图→原图链。
        // 同步只解 32px 小图，不同步解大图——滚动列表里大图解码不上主线程。
        if let full = BearyImageLoader.shared.cachedImage(url: url, downsampleToWidth: downsampleToWidth) {
            self.image = full
            self.bearyImageFullLoaded = true
            self.bearyShownImageKind = .full
            onSuccess?(full)
            self.bearyLoadFullForBlurUp(url: url, downsampleToWidth: downsampleToWidth, startedAt: startedAt, loadGeneration: loadGeneration, onSuccess: onSuccess, onFailure: onFailure)
            return
        }
        if let tiny = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: 32) {
            self.image = tiny
            self.bearyShownImageKind = .thumbnail
            onSuccess?(tiny)
            self.bearyLoadFullForBlurUp(url: url, downsampleToWidth: downsampleToWidth, startedAt: startedAt, loadGeneration: loadGeneration, onSuccess: onSuccess, onFailure: onFailure)
            return
        }
        let tinyTask = BearyImageLoader.shared.loadDetailed(url: url, downsampleToWidth: 32) { [weak self] result in
            guard let self = self else { return }
            let current = objc_getAssociatedObject(self, &bearyImageURLKey) as? URL
            guard current == url else { return }
            // 取消是终态：交付被守卫丢掉（切号／过期／逐出）时，本次加载
            // 仍是当前代次才清在途标记，不亮失败态、不动已画的图；
            // 代次已变（同 URL 重发）时旧回调不碰新加载。
            if case .failure(let err) = result, case .cancelled = err {
                if loadGeneration == self.bearyImageLoadGeneration {
                    self.bearyImageRequestFinished()
                }
                return
            }
            if case .success(let tiny) = result {
                self.image = tiny
                self.bearyShownImageKind = .thumbnail
                self.bearyRemoveWebRingSpinner()
                // 32px 小图与原图同宽高比：先按它纠一次槽宽，条带首帧即接近终宽，
                // 原图到后 onSuccess 再按精确尺寸复核一次（差值 ≤0.5pt 时不动）。
                onSuccess?(tiny)
            }
            self.bearyLoadFullForBlurUp(url: url, downsampleToWidth: downsampleToWidth, startedAt: startedAt, loadGeneration: loadGeneration, onSuccess: onSuccess, onFailure: onFailure)
        }
        objc_setAssociatedObject(self, &bearyImageTaskKey, tinyTask, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func bearyLoadFullForBlurUp(url: URL, downsampleToWidth: CGFloat?, startedAt: Date, loadGeneration: Int, onSuccess: ((UIImage) -> Void)? = nil, onFailure: ((BearyImageLoadError) -> Void)? = nil) {
        let task = BearyImageLoader.shared.loadDetailed(url: url, downsampleToWidth: downsampleToWidth) { [weak self] result in
            guard let self = self else { return }
            let current = objc_getAssociatedObject(self, &bearyImageURLKey) as? URL
            guard current == url else { return }
            // 取消是终态：交付被守卫丢掉（切号／过期／逐出）时，本次加载
            // 仍是当前代次才清在途标记，不亮失败态、不动已画的图；
            // 代次已变（同 URL 重发）时旧回调不碰新加载。
            if case .failure(let err) = result, case .cancelled = err {
                if loadGeneration == self.bearyImageLoadGeneration {
                    self.bearyImageRequestFinished()
                }
                return
            }
            self.bearyRemoveWebRingSpinner()
            self.bearyImageRequestFinished()
            switch result {
            case .success(let img):
                self.bearyImageFullLoaded = true
                self.bearyShownImageKind = .full
                onSuccess?(img)
                let slowLoad = Date().timeIntervalSince(startedAt) >= 0.15
                if slowLoad && self.alpha == 1 && BearyMotion.animated(true) {
                    self.image = img
                    self.alpha = 0
                    self.transform = CGAffineTransform(scaleX: 1.04, y: 1.04)
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
                        self.alpha = 1
                        self.transform = .identity
                    })
                } else {
                    self.transform = .identity
                    self.image = img
                }
            case .failure(let err):
                onFailure?(err)
            }
        }
        objc_setAssociatedObject(self, &bearyImageTaskKey, task, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

// MARK: - 时间与名字

/// 日期完全本地化（2026-11-21）：相对时间跟 App 语言，绝对日期／数字／周起始日跟 region（本地化规范 v4 §二）。
/// 时区不由本支定：各处沿用既有口径——写死 GMT+8 的地方调用方仍传 GMT+8，
/// 没写过时区的地方跟设备（timeZone 传 nil，即不设）；日记时区（按写入时
/// 设备时区记录、展示用该时区，2026-11-21 15:01 Li 定，取代“时区永远北京
/// 时间”）另开一支做，不在本支里。
/// 中文当原文：语言为中文时沿用既有格式串，输出与改前逐字节一致；非中文走系统模板
/// （setLocalizedDateFormatFromTemplate／RelativeDateTimeFormatter），英文输出以系统
/// 模板实际输出为准，是草稿、待 Li 定稿。@handle 不本地化，不归这里管。
/// 2026-11-25 日记时间改版（Li 定）：日记绝对日期改“/”格式（见 slashDateString／
/// slashDateTimeString），时分只在详情页显示；日记时间走 BearyVisibilityText
/// .diaryTimeString；时区参数已留口（nil = 设备时区），日记时区由 #2094 接线。
/// 语言切换重建根界面（见 BearyAppLanguage.didChangeNotification），formatter 按
/// 当前语言缓存、语言变了下次调用重建；调用方只在主线程做行渲染
/// （DateFormatter 非线程安全，与既有静态 formatter 同约束）。
enum BearyLocalizedDate {
    /// App 有效 locale（本地化规范 v4 §二）：language 与 region 分开。
    /// language：中国大陆档→zh-Hans；English 档→en；跟随系统→系统首选语言属于 {zh, en} 时用它，否则用 en。
    /// region：中国大陆档→CN；其余→系统地区。日期／数字／周起始日一律按 region 生成，不再用 Locale.current 混算。
    static var locale: Locale {
        let language: String
        switch BearyAppLanguage.mode {
        case .mainland:
            language = "zh-Hans"
        case .english:
            language = "en"
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            let code = Locale(identifier: preferred).languageCode ?? "en"
            language = (code == "zh" || code == "en") ? languagePart(of: preferred) : "en"
        }
        let region: String
        switch BearyAppLanguage.mode {
        case .mainland:
            region = "CN"
        default:
            region = Locale.current.regionCode ?? "US"
        }
        return Locale(identifier: "\(language)_\(region)")
    }

    /// preferredLanguages 条目（如 zh-Hans-CN／en-US）去掉末尾地区码，只留语言（＋书写体）。
    private static func languagePart(of identifier: String) -> String {
        let parts = identifier.split(separator: "-")
        guard parts.count > 1, parts.last?.count == 2 else { return identifier }
        return parts.dropLast().joined(separator: "-")
    }
    /// 部署目标仍为 iOS 15（升 16 的 #2054 未合），不用 iOS 16 才有的
    /// Locale.Language API；languageCode 在 15 上可用。
    static var isChinese: Bool { locale.languageCode == "zh" }

    /// 既有写死时区（与原有各处 GMT+8 同值；本支不新定口径，只是把原来
    /// 散在各处的 `TimeZone(secondsFromGMT: 8 * 3600)` 收到一处）。
    static var gmt8: TimeZone {
        TimeZone(secondsFromGMT: 8 * 3600) ?? .current
    }
    /// 既有写死时区（照片页原来用的 Asia/Shanghai，与 GMT+8 同值）。
    static var shanghai: TimeZone {
        TimeZone(identifier: "Asia/Shanghai") ?? gmt8
    }

    /// 一周首日（1=周日 … 7=周六），跟 region 走：语言行
    /// “中国大陆”固定周一（2）；否则取设备日历的首日（美国 1=周日，
    /// 欧洲多数地区 2=周一）。只影响时间线周条／月历的列对齐，不动时区口径。
    static var firstWeekday: Int {
        if BearyAppLanguage.mode == .mainland { return 2 }
        return Calendar.current.firstWeekday
    }

    /// 星期单字头（veryShortWeekdaySymbols），按首日起排，供月历表头用：
    /// 中文为 ["一"…"日"]，与改前写死值一致；非中文取系统单字（如 "S" "M" …）。
    static var orderedVeryShortWeekdaySymbols: [String] {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = locale
        let symbols = cal.veryShortWeekdaySymbols // 周日开头，索引 0=周日
        let start = firstWeekday - 1
        guard start > 0, start < symbols.count else { return symbols }
        return Array(symbols[start...] + symbols[..<start])
    }

    /// 星期短名（shortWeekdaySymbols），按首日起排，供热力图星期列用：
    /// 中文为 ["周日"…"周六"]，与改前写死值一致；非中文取系统短名（如 "Sun" "Mon" …）。
    /// 日期类文案走系统本地化，不进 String Catalog（本地化规范 v7：日期完全本地化）。
    static var orderedShortWeekdaySymbols: [String] {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = locale
        let symbols = cal.shortWeekdaySymbols // 周日开头，索引 0=周日
        let start = firstWeekday - 1
        guard start > 0, start < symbols.count else { return symbols }
        return Array(symbols[start...] + symbols[..<start])
    }

    private static var cachedLocaleID: String?
    private static var cachedFormatters: [String: DateFormatter] = [:]
    private static var cachedRelativeFormatter: RelativeDateTimeFormatter?
    private static var cachedRelativeLocaleID: String?

    private static func resetCacheIfNeeded() {
        let id = locale.identifier
        if cachedLocaleID != id {
            cachedLocaleID = id
            cachedFormatters.removeAll()
            cachedRelativeFormatter = nil
            cachedRelativeLocaleID = nil
        }
    }

    /// 与 timeZone 对应的日历（nil = 设备日历）。
    static func calendar(for timeZone: TimeZone?) -> Calendar {
        guard let timeZone = timeZone else { return Calendar.current }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    /// 由年月日拼 Date：与格式化用同一时区（nil = 设备），中午 12 点拼，
    /// 跨时区也不挪日。供插值型日期（那年今日／与过去的自己对话／周标题／
    /// ID 卡生日）非中文分支用。
    static func dateFromComponents(year: Int, month: Int, day: Int, timeZone: TimeZone? = nil) -> Date? {
        var comps = DateComponents()
        comps.year = year; comps.month = month; comps.day = day; comps.hour = 12
        return calendar(for: timeZone).date(from: comps)
    }

    /// 中文用既有格式串（输出与改前一致），非中文用系统模板。
    /// timeZone：nil = 跟设备（不设，沿用各处原来没写时区的行为）；
    /// 传值 = 该处原来写死的时区。
    static func formatter(template: String, zhFormat: String, timeZone: TimeZone? = nil) -> DateFormatter {
        resetCacheIfNeeded()
        let key = template + "|" + zhFormat + "|" + (timeZone?.identifier ?? "device")
        if let f = cachedFormatters[key] { return f }
        let f = DateFormatter()
        f.locale = locale
        if let timeZone = timeZone { f.timeZone = timeZone }
        if isChinese { f.dateFormat = zhFormat } else { f.setLocalizedDateFormatFromTemplate(template) }
        cachedFormatters[key] = f
        return f
    }

    /// H:mm（小时不补零，卡片／详情／通知同口径）。
    static func timeString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "jmm", zhFormat: "H:mm", timeZone: timeZone).string(from: date)
    }
    /// HH:mm（小时补零，草稿箱／时间线行内时间同口径）。
    static func timeStringPadded(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "jmm", zhFormat: "HH:mm", timeZone: timeZone).string(from: date)
    }
    /// M月d日 H:mm（小时不补零）。
    static func monthDayTimeString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "MMMMdjmm", zhFormat: "M月d日 H:mm", timeZone: timeZone).string(from: date)
    }
    /// yyyy年M月d日。
    static func yearMonthDayString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "yyyyMMMMd", zhFormat: "yyyy年M月d日", timeZone: timeZone).string(from: date)
    }
    /// M月d日。
    static func monthDayString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "MMMMd", zhFormat: "M月d日", timeZone: timeZone).string(from: date)
    }
    /// 月日插值（如 ID 卡生日“11月3日”）：走共享 formatter（中文 M月d日，非中文按模板）。
    static func monthDayString(month: Int, day: Int, timeZone: TimeZone? = nil) -> String {
        let year = calendar(for: timeZone).component(.year, from: Date())
        guard let date = dateFromComponents(year: year, month: month, day: day, timeZone: timeZone) else { return "\(month)/\(day)" }
        return monthDayString(from: date, timeZone: timeZone)
    }
    /// yyyy年M月。
    static func yearMonthString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "yyyyMMMM", zhFormat: "yyyy年M月", timeZone: timeZone).string(from: date)
    }
    /// yyyy/M/d（Plus 有效期／注销倒计时里的短日期）。
    static func shortDateString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "yyyyMd", zhFormat: "yyyy/M/d", timeZone: timeZone).string(from: date)
    }
    /// yyyy/M/d HH:mm（注销倒计时括号里的短日期时间）。
    static func shortDateTimeString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "yyyyMdjmm", zhFormat: "yyyy/M/d HH:mm", timeZone: timeZone).string(from: date)
    }
    /// 日记“/”绝对日期（2026-11-25 Li 定，取代 M月d日 H:mm）：
    /// 同年只写月日、跨年带年，月日顺序跟地区走（中文／美式 11/25、英式 25/11），
    /// 不带时分；年份判定与显示走传入时区（nil = 设备时区，日记时区由 #2094 接线）。
    static func slashDateString(from date: Date, timeZone: TimeZone? = nil) -> String {
        let year = calendar(for: timeZone).component(.year, from: date)
        let currentYear = calendar(for: timeZone).component(.year, from: Date())
        if year == currentYear {
            return formatter(template: "Md", zhFormat: "M/d", timeZone: timeZone).string(from: date)
        }
        return formatter(template: "yMd", zhFormat: "yyyy/M/d", timeZone: timeZone).string(from: date)
    }
    /// 日记详情页时间（2026-11-25 Li 定）：日期＋时刻；同年 M/d H:mm、
    /// 跨年 yyyy/M/d H:mm；英文时刻跟系统 12/24 小时制（模板 jmm）。
    /// 时分只在详情页显示，卡片等处用 slashDateString。
    static func slashDateTimeString(from date: Date, timeZone: TimeZone? = nil) -> String {
        let year = calendar(for: timeZone).component(.year, from: date)
        let currentYear = calendar(for: timeZone).component(.year, from: Date())
        if year == currentYear {
            return formatter(template: "Mdhmm", zhFormat: "M/d H:mm", timeZone: timeZone).string(from: date)
        }
        return formatter(template: "yMdhmm", zhFormat: "yyyy/M/d H:mm", timeZone: timeZone).string(from: date)
    }
    /// yyyy年M月d日 HH:mm（账号类日期时间）。
    static func yearMonthDayTimeString(from date: Date, timeZone: TimeZone? = nil) -> String {
        yearMonthDayString(from: date, timeZone: timeZone) + " " + timeStringPadded(from: date, timeZone: timeZone)
    }

    /// RelativeDateTimeFormatter：locale 跟 App 语言；不另 pin 日历／时区
    /// （相对时间原来就是纯秒数差，不跟任何日历走）。
    static func relativeFormatter() -> RelativeDateTimeFormatter {
        resetCacheIfNeeded()
        if cachedRelativeLocaleID != locale.identifier {
            let f = RelativeDateTimeFormatter()
            f.locale = locale
            f.unitsStyle = .full
            cachedRelativeFormatter = f
            cachedRelativeLocaleID = locale.identifier
        }
        return cachedRelativeFormatter!
    }

    /// 1 分钟内：文案走 catalog（date.relative.justNow：中文“刚刚”，英文 now，Li 2026-11-21 定稿）。
    static func justNowString(date: Date) -> String {
        NSLocalizedString("date.relative.justNow", comment: "")
    }
    /// X 分钟前：中文走 catalog（date.relative.minutesAgo），非中文如 5 minutes ago。
    /// 私信／通知用；日记去“前”走 diaryMinutesString。
    static func minutesAgoString(_ value: Int) -> String {
        if isChinese { return String(format: NSLocalizedString("date.relative.minutesAgo", comment: ""), value) }
        let ref = Date().addingTimeInterval(TimeInterval(-value * 60))
        return relativeFormatter().localizedString(for: ref, relativeTo: Date())
    }
    /// X 小时前：中文走 catalog（date.relative.hoursAgo），非中文如 2 hours ago。
    /// 私信／通知用；日记去“前”走 diaryHoursString。
    static func hoursAgoString(_ value: Int) -> String {
        if isChinese { return String(format: NSLocalizedString("date.relative.hoursAgo", comment: ""), value) }
        let ref = Date().addingTimeInterval(TimeInterval(-value * 3600))
        return relativeFormatter().localizedString(for: ref, relativeTo: Date())
    }
    /// X 天前：中文走 catalog（date.relative.daysAgo），非中文如 3 days ago（1 天为 yesterday）。
    /// 私信／通知用；日记去“前”走 diaryDaysString。
    static func daysAgoString(_ value: Int) -> String {
        if isChinese { return String(format: NSLocalizedString("date.relative.daysAgo", comment: ""), value) }
        let ref = Date().addingTimeInterval(TimeInterval(-value * 24 * 3600))
        return relativeFormatter().localizedString(for: ref, relativeTo: Date())
    }

    /// 日记相对时间（2026-11-25 Li 定去“前”）：X 分钟／X 小时／X 天，中英文都走
    /// catalog（date.relative.minutes／hours／days），不带“前”／"ago"。
    /// 刚刚／昨天／前天不动（前天是一个词，不是后缀）。
    static func diaryMinutesString(_ value: Int) -> String {
        String(format: NSLocalizedString("date.relative.minutes", comment: ""), value)
    }
    static func diaryHoursString(_ value: Int) -> String {
        String(format: NSLocalizedString("date.relative.hours", comment: ""), value)
    }
    static func diaryDaysString(_ value: Int) -> String {
        String(format: NSLocalizedString("date.relative.days", comment: ""), value)
    }

    /// “今天／昨天”：中文走 catalog（date.relative.today／yesterday），非中文走 doesRelativeDateFormatting（如 Today／Yesterday）。
    /// timeZone 与调用方判定今天／昨天用的日历一致（卡片／草稿箱／回收站三处原来都是 GMT+8）。
    static func todayWord(timeZone: TimeZone? = nil) -> String { relativeDayWord(for: Date(), timeZone: timeZone) }
    static func yesterdayWord(timeZone: TimeZone? = nil) -> String {
        let yesterday = calendar(for: timeZone).date(byAdding: .day, value: -1, to: Date()) ?? Date()
        return relativeDayWord(for: yesterday, timeZone: timeZone)
    }
    private static func relativeDayWord(for date: Date, timeZone: TimeZone? = nil) -> String {
        if isChinese {
            let key = calendar(for: timeZone).isDateInToday(date) ? "date.relative.today" : "date.relative.yesterday"
            return NSLocalizedString(key, comment: "")
        }
        let f = DateFormatter()
        f.locale = locale
        if let timeZone = timeZone { f.timeZone = timeZone }
        f.dateStyle = .medium
        f.timeStyle = .none
        f.doesRelativeDateFormatting = true
        return f.string(from: date)
    }

    /// “Plus 至 <短日期>”后缀：走 catalog（plus.untilSuffix；英文为草稿，待 Li 定稿）。
    static func plusUntilSuffix(untilMs: Int, timeZone: TimeZone? = nil) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(untilMs) / 1000.0)
        return String(format: NSLocalizedString("plus.untilSuffix", comment: ""), shortDateString(from: date, timeZone: timeZone))
    }
}

enum BearyText {
    /// 邀请码格式：8 位大写字母或数字；邀请面板与登录页共用同一口径，
    /// 格式一改只改此处（此前两处逐字重复，一端改漏即一端放行、一端拦截）。
    static func isValidInviteCode(_ code: String) -> Bool {
        return code.range(of: "^[A-Z0-9]{8}$", options: .regularExpression) != nil
    }

    /// 审计-性能：逐行新建 DateFormatter 改静态复用（每种格式一个静态实例，
    /// 不复用同一实例改 dateFormat；调用方只在主线程做行渲染，不跨线程用）。
    /// 2026-11-21 日期完全本地化：formatter 跟 App 语言（见 BearyLocalizedDate），
    /// 按语言缓存、语言切换后下次调用重建；中文输出与改前逐字节一致。
    /// 审计四轮 14：月日时分静态复用——聊天页行渲染与 timeString 共用，
    /// 只在主线程用（DateFormatter 非线程安全，不跨线程用）。
    static var monthDayHourMinuteFormatter: DateFormatter {
        BearyLocalizedDate.formatter(template: "MMMMdjmm", zhFormat: "M月d日 H:mm", timeZone: BearyLocalizedDate.gmt8)
    }
    /// 北京时区（存量口径：无篇场景与旧签名回落用）。
    static var beijingTimeZone: TimeZone { BearyBeijingDay.timeZone(tzName: nil) }

    /// 跨年绝对日期（规范 §12）：同年不带年份，跨年「yyyy年M月d日」
    /// （不带时刻，与回收站 createdLabel 同口径）；显示走北京时区。
    static var yearMonthDayFormatter: DateFormatter {
        BearyLocalizedDate.formatter(template: "yyyyMMMMd", zhFormat: "yyyy年M月d日", timeZone: BearyLocalizedDate.gmt8)
    }

    /// 7 天外绝对时间：同年「M月d日 H:mm」，跨年「yyyy年M月d日」；
    /// 年份判定与显示均走传入时区的日历/时区。
    /// 无篇场景（旧签名）回落北京；日记面一律走带时区的重载。
    static func absoluteDateString(from date: Date) -> String {
        absoluteDateString(from: date, timeZone: beijingTimeZone)
    }
    static func absoluteDateString(from date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let year = calendar.component(.year, from: date)
        let currentYear = calendar.component(.year, from: Date())
        if year == currentYear {
            return BearyLocalizedDate.formatter(template: "MMMMdjmm", zhFormat: "M月d日 H:mm", timeZone: timeZone).string(from: date)
        }
        return BearyLocalizedDate.formatter(template: "yyyyMMMMd", zhFormat: "yyyy年M月d日", timeZone: timeZone).string(from: date)
    }

    /// [24] 小项 6：统一为项目主流口径——今天 → H:mm；昨天 → 昨天 H:mm；
    /// 否则 M月d日 H:mm（小时不补零，与卡片/详情/通知/时间线引用一致），
    /// 跨年「yyyy年M月d日」（规范 §12）。
    /// 今天/昨天判定与显示走传入时区；无篇场景（旧签名）走查看设备时区——
    /// 私信与通知行共用本函数，它们没有日记时区（2026-11-21 日记时区口径）。
    /// created_at 是毫秒时间戳。
    static func timeString(ms: Int) -> String {
        timeString(ms: ms, timeZone: .current)
    }
    static func timeString(ms: Int, timeZone: TimeZone) -> String {
        let date = Date(millisecondsSince1970: ms)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        if cal.isDateInToday(date) {
            return BearyLocalizedDate.formatter(template: "jmm", zhFormat: "H:mm", timeZone: timeZone).string(from: date)
        }
        if cal.isDateInYesterday(date) {
            return BearyLocalizedDate.yesterdayWord(timeZone: timeZone) + " " + BearyLocalizedDate.formatter(template: "jmm", zhFormat: "H:mm", timeZone: timeZone).string(from: date)
        }
        return absoluteDateString(from: date, timeZone: timeZone)
    }

    /// 心情 key → 名字（32 只熊脸＋8 只物件走 String Catalog mood.*，节日 200 款仍为中文硬编码；与网页 MOOD_DEFS 的 40 种不同集，
    /// 节日款是 App 侧新增、网页暂无同款名，见 bearMoodKeys 注释）。
    static let moodNames: [String: String] = [
        "agree": NSLocalizedString("mood.agree", comment: ""), "happy": NSLocalizedString("mood.happy", comment: ""), "applause": NSLocalizedString("mood.applause", comment: ""), "cheer": NSLocalizedString("mood.cheer", comment: ""),
        "comfort": NSLocalizedString("mood.comfort", comment: ""), "confused": NSLocalizedString("mood.confused", comment: ""), "love": NSLocalizedString("mood.love", comment: ""), "determined": NSLocalizedString("mood.determined", comment: ""),
        "facepalm": NSLocalizedString("mood.facepalm", comment: ""), "shy": NSLocalizedString("mood.shy", comment: ""), "goodnight": NSLocalizedString("mood.goodnight", comment: ""), "hug": NSLocalizedString("mood.hug", comment: ""),
        "wink": NSLocalizedString("mood.wink", comment: ""), "idea": NSLocalizedString("mood.idea", comment: ""), "kiss": NSLocalizedString("mood.kiss", comment: ""), "thinking": NSLocalizedString("mood.thinking", comment: ""),
        "listening": NSLocalizedString("mood.listening", comment: ""), "lonely": NSLocalizedString("mood.lonely", comment: ""), "speechless": NSLocalizedString("mood.speechless", comment: ""), "nope": NSLocalizedString("mood.nope", comment: ""),
        "surprised": NSLocalizedString("mood.surprised", comment: ""), "pat": NSLocalizedString("mood.pat", comment: ""), "peek": NSLocalizedString("mood.peek", comment: ""), "sleepy": NSLocalizedString("mood.sleepy", comment: ""),
        "proud": NSLocalizedString("mood.proud", comment: ""), "shrug": NSLocalizedString("mood.shrug", comment: ""), "sorry": NSLocalizedString("mood.sorry", comment: ""), "cry": NSLocalizedString("mood.cry", comment: ""),
        "angry": NSLocalizedString("mood.angry", comment: ""), "thanks": NSLocalizedString("mood.thanks", comment: ""), "zap": NSLocalizedString("mood.zap", comment: ""), "wave": NSLocalizedString("mood.wave", comment: ""),
        "candle": NSLocalizedString("mood.candle", comment: ""), "flower": NSLocalizedString("mood.flower", comment: ""), "letter": NSLocalizedString("mood.letter", comment: ""), "paperplane": NSLocalizedString("mood.paperplane", comment: ""),
        "sprout": NSLocalizedString("mood.sprout", comment: ""), "tea": NSLocalizedString("mood.tea", comment: ""), "umbrella": NSLocalizedString("mood.umbrella", comment: ""), "wish": NSLocalizedString("mood.wish", comment: ""),
        "pumpkin": "南瓜灯", "ghost": "小幽灵", "bat": "蝙蝠", "witchhat": "女巫帽",
        "candy": "糖果", "spider": "蜘蛛", "lantern": "红灯笼", "redenvelope": "红包",
        "dumpling": "饺子", "firecracker": "鞭炮", "liondance": "舞狮", "ingot": "元宝",
        "clockstrikesmidnight": "零点", "calendarflips": "日历", "partypopper": "彩带筒", "newyearclink": "碰杯",
        "sparklerstar": "星光棒", "countdownskyburst": "花火", "hourglassturn": "沙漏", "partyhattip": "派对帽",
        "newyeardiarypage": "新日记", "instantphotoejects": "拍立得", "balloonpair": "气球", "firstnewyearsunrise": "日出",
        "openanewdoor": "开门", "partyblowerunrolls": "吹卷", "ribbonspool": "彩缎", "threecountdownlights": "倒数",
        "startflagunfurls": "起步旗", "midnightticket": "票根", "newyearcitywindows": "亮窗", "starwishjar": "星愿瓶",
        "foldingfan": "折扇", "dragondance": "游龙", "festivaldrum": "年鼓", "newyearfirework": "烟花",
        "mandarinoranges": "双橘", "plumblossom": "梅花", "koiswim": "锦鲤", "candiedhawthorn": "糖葫芦",
        "chineseknot": "中国结", "windowpapercut": "窗花", "festivejacket": "新衣", "teapour": "敬茶",
        "reuniondoors": "迎春", "steamedprosperitycake": "发糕", "revolvinglantern": "走马灯", "yuanxiaoinspoon": "汤圆",
        "rabbitpaperlantern": "兔灯", "goldfishlantern": "金鱼灯", "lotuslampopens": "莲花灯", "riddleslip": "灯谜",
        "lanternsonwire": "灯串", "prismlantern": "六角灯", "rollyuanxiao": "滚元宵", "sesameyuanxiaosplit": "芝麻汤圆",
        "sugarrabbit": "糖兔", "bearcarrieslantern": "提灯熊", "lanternwick": "灯芯", "lanterntasselunwind": "彩穗",
        "lanternknot": "灯结", "lanternfairgate": "灯市", "paperlanternunfold": "纸灯", "flouroveryuanxiao": "糯米粉",
        "floatinglanternreflection": "灯影", "fairpinwheellantern": "转灯", "chickhatching": "破壳", "eggdyedip": "染蛋",
        "eggroll": "彩蛋滚", "egghiddeningrass": "找彩蛋", "easterbasket": "彩蛋篮", "rabbitbehindfence": "兔耳",
        "rabbitleaps": "跳兔", "chocolaterabbitcrack": "巧克力兔", "carrottug": "拔萝卜", "ribboneggunwinds": "缎带",
        "chickfirststeps": "小鸡", "daffodilopens": "水仙", "springeggnest": "鸟巢", "paintedeasteregg": "彩绘蛋",
        "egghuntlens": "放大镜", "paperrabbitbunting": "纸兔旗", "hotcrossbun": "热面包", "bunnyfootprinttrail": "兔脚印",
        "littlespringlamb": "小羊", "eastereggcarton": "蛋盒", "paperplanebanks": "纸飞机", "blowandpopbubbles": "泡泡",
        "bearjackinbox": "盒子熊", "fourbladepinwheel": "风车", "spinningtop": "陀螺", "kitepullsline": "风筝",
        "balloondog": "气球狗", "playgroundswing": "秋千", "sidewalkchalk": "粉笔画", "skippingrope": "跳绳",
        "toytrainrolls": "小火车", "stackedblocksfall": "积木", "paperboatwaves": "纸船", "blanketpeekaboo": "躲猫猫",
        "yoyoreturns": "悠悠球", "hopscotchstone": "跳格子", "toybinoculars": "望远镜", "puzzlepiecesclick": "拼图",
        "windupduck": "发条鸭", "icecreamtilts": "冰淇淋", "magpiesbuildbridge": "鹊桥", "milkywaytwoshores": "银河",
        "threadtheneedle": "穿针", "weavingshuttle": "织梭", "qiaoguoonplate": "巧果", "weaverhairpin": "簪穗",
        "cowherdstrawhat": "斗笠", "cowbyriver": "老牛", "starsanswer": "双星", "magpiebeyondwindow": "夜鹊",
        "brocadescroll": "织锦", "embroideryhoop": "绣绷", "floatingneedle": "浮针", "dewonsilk": "露珠",
        "grapetrellis": "葡萄架", "silkthreadsknot": "丝结", "magpiefeatheroverwater": "鹊羽", "magpielands": "落鹊",
        "qixistarmap": "星图", "fruitofferingslice": "瓜果", "moonbehindcloud": "满月", "splitmooncake": "半月饼",
        "jaderabbitpestle": "玉兔", "osmanthusinbreeze": "桂花", "moonthroughwindow": "月光", "mooncakepress": "月饼花",
        "osmanthustea": "桂花茶", "moonphases": "月相", "rabbithugsmoon": "接月兔", "bridgeundermoon": "月桥",
        "moononwater": "水月", "vasewithosmanthus": "桂花瓶", "persimmononbranch": "秋柿", "pomeloopen": "柚子",
        "silkmoonfan": "团扇", "mooncakedrawer": "月饼盒", "moonlitletter": "家书", "clayrabbitnod": "兔儿爷",
        "rabbitswatchmoon": "望月", "moonindiary": "月入册", "hauntedcandle": "鬼火", "potionbottle": "药水",
        "cauldron": "坩埚", "hauntedhouse": "鬼屋", "creakycoffin": "棺材", "chatteringskull": "骷髅",
        "witchbroom": "扫帚", "werewolfmoon": "狼人", "mummyunwrapped": "木乃伊", "vampirebear": "吸血熊",
        "monsterhand": "怪手", "blackcat": "黑猫", "crystalball": "水晶球", "scarecrow": "稻草人",
        "marigoldbloom": "万寿菊", "pathofpetals": "花瓣路", "marigoldarch": "花拱", "ofrendacandles": "供烛",
        "papelpicadogarland": "剪纸旗", "sugarskullflowerlines": "糖骷髅", "pandemuerto": "亡灵面包", "offeringwater": "清水",
        "copalwarmsmoke": "柯巴香", "remembranceframe": "相框", "basketofmarigolds": "花篮", "papelpicadounfolds": "剪纸",
        "marigoldflowercrown": "花冠", "clayjugpours": "陶罐", "candiedpumpkin": "糖南瓜", "butterflyovermarigold": "夜蝶",
        "catrinaflowerhat": "花帽", "flowersonofrenda": "供花", "altarclothunrolls": "供桌布", "leaveamarigold": "留菊",
        "christmastree": "圣诞树", "snowglobe": "雪景球", "surprisegift": "礼物盒", "jinglereindeer": "驯鹿",
        "santachimney": "圣诞老人", "christmasstocking": "圣诞袜", "candycanes": "拐杖糖", "christmaswreath": "圣诞花环",
        "gingerbreadbear": "姜饼熊", "glassbauble": "彩球", "snowmanhat": "雪人", "snowflakecrystal": "雪花",
        "snowycabin": "雪屋", "santasleigh": "雪橇", "twinchristmasbells": "双铃", "woolenmittens": "手套",
        "mistletoe": "槲寄生", "nutcracker": "胡桃夹子", "hotcocoa": "热可可", "christmaspostbox": "圣诞信箱",
    ]

    /// 节日心情 key：只有 LottieEmotes/ 下深浅 JSON，无 PNG 静态图；
    /// 不进资产检查（只认 PNG）、不进回应侧 BearyEmoteKeys.all；
    /// 内联渲染走 Lottie 静态帧（见 inlineAttachment），不走 PNG 口径；
    /// 现阶段不做领取门禁，人人可见可用。
    static let newyearMoodKeys: [String] = [
        "clockstrikesmidnight", "calendarflips", "partypopper", "newyearclink",
        "sparklerstar", "countdownskyburst", "hourglassturn", "partyhattip",
        "newyeardiarypage", "instantphotoejects", "balloonpair", "firstnewyearsunrise",
        "openanewdoor", "partyblowerunrolls", "ribbonspool", "threecountdownlights",
        "startflagunfurls", "midnightticket", "newyearcitywindows", "starwishjar"
    ]
    static let springMoodKeys: [String] = [
        "lantern", "redenvelope", "dumpling", "firecracker",
        "liondance", "ingot", "foldingfan", "dragondance",
        "festivaldrum", "newyearfirework", "mandarinoranges", "plumblossom",
        "koiswim", "candiedhawthorn", "chineseknot", "windowpapercut",
        "festivejacket", "teapour", "reuniondoors", "steamedprosperitycake"
    ]
    static let lanternMoodKeys: [String] = [
        "revolvinglantern", "yuanxiaoinspoon", "rabbitpaperlantern", "goldfishlantern",
        "lotuslampopens", "riddleslip", "lanternsonwire", "prismlantern",
        "rollyuanxiao", "sesameyuanxiaosplit", "sugarrabbit", "bearcarrieslantern",
        "lanternwick", "lanterntasselunwind", "lanternknot", "lanternfairgate",
        "paperlanternunfold", "flouroveryuanxiao", "floatinglanternreflection", "fairpinwheellantern"
    ]
    static let easterMoodKeys: [String] = [
        "chickhatching", "eggdyedip", "eggroll", "egghiddeningrass",
        "easterbasket", "rabbitbehindfence", "rabbitleaps", "chocolaterabbitcrack",
        "carrottug", "ribboneggunwinds", "chickfirststeps", "daffodilopens",
        "springeggnest", "paintedeasteregg", "egghuntlens", "paperrabbitbunting",
        "hotcrossbun", "bunnyfootprinttrail", "littlespringlamb", "eastereggcarton"
    ]
    static let childrenMoodKeys: [String] = [
        "paperplanebanks", "blowandpopbubbles", "bearjackinbox", "fourbladepinwheel",
        "spinningtop", "kitepullsline", "balloondog", "playgroundswing",
        "sidewalkchalk", "skippingrope", "toytrainrolls", "stackedblocksfall",
        "paperboatwaves", "blanketpeekaboo", "yoyoreturns", "hopscotchstone",
        "toybinoculars", "puzzlepiecesclick", "windupduck", "icecreamtilts"
    ]
    static let qixiMoodKeys: [String] = [
        "magpiesbuildbridge", "milkywaytwoshores", "threadtheneedle", "weavingshuttle",
        "qiaoguoonplate", "weaverhairpin", "cowherdstrawhat", "cowbyriver",
        "starsanswer", "magpiebeyondwindow", "brocadescroll", "embroideryhoop",
        "floatingneedle", "dewonsilk", "grapetrellis", "silkthreadsknot",
        "magpiefeatheroverwater", "magpielands", "qixistarmap", "fruitofferingslice"
    ]
    static let midautumnMoodKeys: [String] = [
        "moonbehindcloud", "splitmooncake", "jaderabbitpestle", "osmanthusinbreeze",
        "moonthroughwindow", "mooncakepress", "osmanthustea", "moonphases",
        "rabbithugsmoon", "bridgeundermoon", "moononwater", "vasewithosmanthus",
        "persimmononbranch", "pomeloopen", "silkmoonfan", "mooncakedrawer",
        "moonlitletter", "clayrabbitnod", "rabbitswatchmoon", "moonindiary"
    ]
    static let halloweenMoodKeys: [String] = [
        "pumpkin", "ghost", "bat", "witchhat",
        "candy", "spider", "hauntedcandle", "potionbottle",
        "cauldron", "hauntedhouse", "creakycoffin", "chatteringskull",
        "witchbroom", "werewolfmoon", "mummyunwrapped", "vampirebear",
        "monsterhand", "blackcat", "crystalball", "scarecrow"
    ]
    static let dayofthedeadMoodKeys: [String] = [
        "marigoldbloom", "pathofpetals", "marigoldarch", "ofrendacandles",
        "papelpicadogarland", "sugarskullflowerlines", "pandemuerto", "offeringwater",
        "copalwarmsmoke", "remembranceframe", "basketofmarigolds", "papelpicadounfolds",
        "marigoldflowercrown", "clayjugpours", "candiedpumpkin", "butterflyovermarigold",
        "catrinaflowerhat", "flowersonofrenda", "altarclothunrolls", "leaveamarigold"
    ]
    static let christmasMoodKeys: [String] = [
        "christmastree", "snowglobe", "surprisegift", "jinglereindeer",
        "santachimney", "christmasstocking", "candycanes", "christmaswreath",
        "gingerbreadbear", "glassbauble", "snowmanhat", "snowflakecrystal",
        "snowycabin", "santasleigh", "twinchristmasbells", "woolenmittens",
        "mistletoe", "nutcracker", "hotcocoa", "christmaspostbox"
    ]
    static let festivalMoodKeys: [String] = newyearMoodKeys + springMoodKeys + lanternMoodKeys + easterMoodKeys + childrenMoodKeys + qixiMoodKeys + midautumnMoodKeys + halloweenMoodKeys + dayofthedeadMoodKeys + christmasMoodKeys

    /// 内联心情记号（编辑器熊脸图 ↔ 落库纯文本的中间层）：
    /// 编辑器里心情是图片附件，正文/标题落库与后端都只存纯文本，故附件在
    /// 发出/存草稿时转成记号 `[mood:<key>]`，读回编辑器/卡片/详情时再转回图。
    /// 前 32 只熊脸＋后 8 只物件（2026-11-20 Li 定：编辑器统一表情入口
    /// 可插全部 40 只，8 只物件重进记号集）＋节日 200 款；
    /// 前 32 只即旧编辑器默认组（2026-11-18 选择器已删，不再另抄一份）；
    /// 节日款只进本集与 moodNames（资产检查只认 PNG）。
    /// 未知 key 的记号原样当文字，不凭空变图。用户手打的同形文字也会在读回时变图，
    /// 这是记号方案固有的撞形口径，已在交回说明里写明。
    static let bearMoodKeys: [String] = [
        "agree", "happy", "applause", "cheer", "comfort", "confused", "love", "determined",
        "facepalm", "shy", "goodnight", "hug", "wink", "idea", "kiss", "thinking",
        "listening", "lonely", "speechless", "nope", "surprised", "pat", "peek", "sleepy",
        "proud", "shrug", "sorry", "cry", "angry", "thanks", "zap", "wave",
        "candle", "flower", "letter", "paperplane", "sprout", "tea", "umbrella", "wish",
        "pumpkin", "ghost", "bat", "witchhat", "candy", "spider",
        "lantern", "redenvelope", "dumpling", "firecracker", "liondance", "ingot",
        "clockstrikesmidnight", "calendarflips", "partypopper", "newyearclink",
        "sparklerstar", "countdownskyburst", "hourglassturn", "partyhattip",
        "newyeardiarypage", "instantphotoejects", "balloonpair", "firstnewyearsunrise",
        "openanewdoor", "partyblowerunrolls", "ribbonspool", "threecountdownlights",
        "startflagunfurls", "midnightticket", "newyearcitywindows", "starwishjar",
        "foldingfan", "dragondance", "festivaldrum", "newyearfirework",
        "mandarinoranges", "plumblossom", "koiswim", "candiedhawthorn",
        "chineseknot", "windowpapercut", "festivejacket", "teapour",
        "reuniondoors", "steamedprosperitycake", "revolvinglantern", "yuanxiaoinspoon",
        "rabbitpaperlantern", "goldfishlantern", "lotuslampopens", "riddleslip",
        "lanternsonwire", "prismlantern", "rollyuanxiao", "sesameyuanxiaosplit",
        "sugarrabbit", "bearcarrieslantern", "lanternwick", "lanterntasselunwind",
        "lanternknot", "lanternfairgate", "paperlanternunfold", "flouroveryuanxiao",
        "floatinglanternreflection", "fairpinwheellantern", "chickhatching", "eggdyedip",
        "eggroll", "egghiddeningrass", "easterbasket", "rabbitbehindfence",
        "rabbitleaps", "chocolaterabbitcrack", "carrottug", "ribboneggunwinds",
        "chickfirststeps", "daffodilopens", "springeggnest", "paintedeasteregg",
        "egghuntlens", "paperrabbitbunting", "hotcrossbun", "bunnyfootprinttrail",
        "littlespringlamb", "eastereggcarton", "paperplanebanks", "blowandpopbubbles",
        "bearjackinbox", "fourbladepinwheel", "spinningtop", "kitepullsline",
        "balloondog", "playgroundswing", "sidewalkchalk", "skippingrope",
        "toytrainrolls", "stackedblocksfall", "paperboatwaves", "blanketpeekaboo",
        "yoyoreturns", "hopscotchstone", "toybinoculars", "puzzlepiecesclick",
        "windupduck", "icecreamtilts", "magpiesbuildbridge", "milkywaytwoshores",
        "threadtheneedle", "weavingshuttle", "qiaoguoonplate", "weaverhairpin",
        "cowherdstrawhat", "cowbyriver", "starsanswer", "magpiebeyondwindow",
        "brocadescroll", "embroideryhoop", "floatingneedle", "dewonsilk",
        "grapetrellis", "silkthreadsknot", "magpiefeatheroverwater", "magpielands",
        "qixistarmap", "fruitofferingslice", "moonbehindcloud", "splitmooncake",
        "jaderabbitpestle", "osmanthusinbreeze", "moonthroughwindow", "mooncakepress",
        "osmanthustea", "moonphases", "rabbithugsmoon", "bridgeundermoon",
        "moononwater", "vasewithosmanthus", "persimmononbranch", "pomeloopen",
        "silkmoonfan", "mooncakedrawer", "moonlitletter", "clayrabbitnod",
        "rabbitswatchmoon", "moonindiary", "hauntedcandle", "potionbottle",
        "cauldron", "hauntedhouse", "creakycoffin", "chatteringskull",
        "witchbroom", "werewolfmoon", "mummyunwrapped", "vampirebear",
        "monsterhand", "blackcat", "crystalball", "scarecrow",
        "marigoldbloom", "pathofpetals", "marigoldarch", "ofrendacandles",
        "papelpicadogarland", "sugarskullflowerlines", "pandemuerto", "offeringwater",
        "copalwarmsmoke", "remembranceframe", "basketofmarigolds", "papelpicadounfolds",
        "marigoldflowercrown", "clayjugpours", "candiedpumpkin", "butterflyovermarigold",
        "catrinaflowerhat", "flowersonofrenda", "altarclothunrolls", "leaveamarigold",
        "christmastree", "snowglobe", "surprisegift", "jinglereindeer",
        "santachimney", "christmasstocking", "candycanes", "christmaswreath",
        "gingerbreadbear", "glassbauble", "snowmanhat", "snowflakecrystal",
        "snowycabin", "santasleigh", "twinchristmasbells", "woolenmittens",
        "mistletoe", "nutcracker", "hotcocoa", "christmaspostbox",
    ]
    /// 心情统计用白名单：前 32 只熊脸（旧 entry.mood 的取值域，也是服务端
    /// MOOD_KEYS 的 32 key）。节日 200 款是装饰贴纸，不进心情统计。
    static let baseMoodKeys: Set<String> = Set(bearMoodKeys.prefix(32))
    /// 正文首枚心情记号：取正文里第一个白名单内的 [mood:<key>] 记号；
    /// 白名单外的记号（未知 key、节日贴纸）不计，继续往后找。每篇只算一票。
    /// 与渲染侧同款正则（inlineAttributedText），不另起一套。
    static func firstMoodKey(in plain: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\\[mood:([a-z]+)\\]|\\[gif:([a-z0-9]+)\\]", options: []) else { return nil }
        let ns = plain as NSString
        for match in regex.matches(in: plain, options: [], range: NSRange(location: 0, length: ns.length)) {
            if match.range(at: 1).location != NSNotFound {
                let key = ns.substring(with: match.range(at: 1))
                if baseMoodKeys.contains(key) { return key }
            }
        }
        return nil
    }
    static let inlineMoodKeyAttribute = NSAttributedString.Key(rawValue: "BearyInlineMoodKey")
    static func inlineMoodToken(for key: String) -> String? {
        guard bearMoodKeys.contains(key) else { return nil }
        return "[mood:\(key)]"
    }
    /// 内联 GIF 记号属性（附件上存 rand，解析时按 rand 在 gifImageKeys 里找回完整 key）。
    static let inlineGifKeyAttribute = NSAttributedString.Key(rawValue: "BearyInlineGifKey")
    static func inlineGIFToken(for randKey: String) -> String? {
        guard !randKey.isEmpty, randKey.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789").contains($0) }) else { return nil }
        return "[gif:\(randKey)]"
    }
    /// 附件 → 记号：附件字符本身是 U+FFFC，绝不能原样落库；无记号属性的
    /// 未知附件直接跳过，不让占位符污染正文。
    static func inlinePlainText(from attributed: NSAttributedString?) -> String {
        guard let attributed = attributed, attributed.length > 0 else { return "" }
        var out = ""
        let str = attributed.string as NSString
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length), options: []) { attrs, range, _ in
            if let rand = attrs[inlineGifKeyAttribute] as? String, let token = inlineGIFToken(for: rand) {
                out += token
            } else if let key = attrs[inlineMoodKeyAttribute] as? String, let token = inlineMoodToken(for: key) {
                out += token
            } else if attrs[.attachment] == nil {
                out += str.substring(with: range)
            }
        }
        return out
    }
    /// 记号 → 附件：尺寸为传入字号的 1.875 倍（正文 16pt 时约 30pt，
    /// 2026-11-22 Li 定全站放大），基线按 descender 对齐；1.875 倍已超过
    /// 系统字体 ascent+descent（约 1.196 倍），有表情的行会被顶高、行距
    /// 不匀，Li 已接受（贴纸式显示）。
    static func inlineAttachment(for key: String, font: UIFont, dark: Bool) -> NSAttributedString? {
        guard bearMoodKeys.contains(key) else { return nil }
        let emoteSize = font.pointSize * 1.875
        let image: UIImage?
        if BearyText.festivalMoodKeys.contains(key) {
            // 节日款无 PNG：不走 BearyEmoteImages（深色缺失会进 C3 上报），
            // 直接渲染 Lottie 循环段末帧当静态图。
            image = BearyEmoteView.renderedStaticImage(for: key, dark: dark, size: CGSize(width: emoteSize, height: emoteSize))
        } else {
            image = BearyEmoteImages.image(for: key, dark: dark)
        }
        guard let image = image else { return nil }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: font.descender, width: emoteSize, height: emoteSize)
        attachment.accessibilityLabel = moodNames[key]
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(inlineMoodKeyAttribute, value: key, range: NSRange(location: 0, length: 1))
        result.addAttribute(.font, value: font, range: NSRange(location: 0, length: 1))
        return result
    }
    /// 记号 → GIF 附件：尺寸与心情同款（字号 1.875 倍、descender 基线）；
    /// image 是首帧（有缓存首帧时用它，否则 surface2 圆角占位）；动画不走
    /// 附件——卡片/详情/时间线与编辑器正文/标题都走覆盖层播动画。
    static func inlineGIFAttachment(randKey: String, font: UIFont, firstFrame: UIImage? = nil) -> NSAttributedString? {
        guard inlineGIFToken(for: randKey) != nil else { return nil }
        let emoteSize = font.pointSize * 1.875
        let attachment = NSTextAttachment()
        attachment.image = firstFrame ?? inlineGIFPlaceholderImage(size: emoteSize)
        attachment.bounds = CGRect(x: 0, y: font.descender, width: emoteSize, height: emoteSize)
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(inlineGifKeyAttribute, value: randKey, range: NSRange(location: 0, length: 1))
        result.addAttribute(.font, value: font, range: NSRange(location: 0, length: 1))
        return result
    }

    /// GIF 占位：surface2 圆角矩形（首帧未到时露底，不留空白）。
    static func inlineGIFPlaceholderImage(size: CGFloat) -> UIImage? {
        let side = max(1, size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        return renderer.image { _ in
            BearyColors.surface2.setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerRadius: side * 0.2).fill()
        }
    }

    // MARK: - 正文仅表情放大（2026-11-18 Li 定）

    /// 仅表情放大倍数：与写日记页同款 ×2（参考图实测放大后约 2.2 倍，取 2 倍）。
    static let emojiOnlyFontScale: CGFloat = 2

    /// 正文是否“仅含 ≤3 个表情”：除空白外只剩表情、个数 1...3。
    /// 空白（空格/换行）不计；[mood:]/[gif:] 记号各算一个表情（2026-11-22
    /// Li 定）：先把记号换成单个表情占位再数，正则与 inlineAttributedText
    /// 的记号正则相同。
    /// 口径与写日记页 BearyComposerViewController 的同名私有实现一字相同
    /// （两处在表情放大支里同步改）；#1964 合入后两处统一到这里，删作曲侧
    /// 的私有副本。
    static func isEmojiOnlyBodyText(_ plain: String) -> Bool {
        let replaced: String
        if let regex = try? NSRegularExpression(pattern: "\\[mood:([a-z]+)\\]|\\[gif:([a-z0-9]+)\\]", options: []) {
            let ns = plain as NSString
            replaced = regex.stringByReplacingMatches(in: plain, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "🙂")
        } else {
            replaced = plain
        }
        let meaningful = replaced.filter { !$0.isWhitespace }
        guard (1...3).contains(meaningful.count) else { return false }
        return meaningful.allSatisfy { isEmojiCluster($0) }
    }

    /// 一个字素簇是否表情：至少一个“表情呈现”码点（或 VS16 序列），
    /// 且全部码点都是表情相关。Swift 的 Unicode.Scalar.Properties 没有
    /// Emoji_Component 一项，组件类码点改按值认：ZWJ、VS15/VS16、键帽
    /// （20E3 与 0-9/#/*）、标签字符（E0020–E007F，地区旗）。
    /// 这样纯数字、字母、“#”等不算表情；组合表情（ZWJ 全家、肤色、❤️、1️⃣）算一个。
    private static func isEmojiCluster(_ ch: Character) -> Bool {
        let scalars = ch.unicodeScalars
        guard scalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }) else { return false }
        return scalars.allSatisfy { s in
            s.properties.isEmoji || s.properties.isEmojiModifier
                || s.value == 0x200D || s.value == 0xFE0F || s.value == 0xFE0E || s.value == 0x20E3
                || (0x30...0x39).contains(s.value) || s.value == 0x23 || s.value == 0x2A
                || (0xE0020...0xE007F).contains(s.value)
        }
    }

    /// 正文生效字号：仅表情（≤3 个、无其他文字，[mood:]/[gif:] 记号算表情）时基准字号 ×2，否则基准字号。
    /// 与写日记页同款算法（bodyFont.withSize(pointSize × 2））。
    static func effectiveBodyFont(_ baseFont: UIFont, for plain: String) -> UIFont {
        isEmojiOnlyBodyText(plain) ? baseFont.withSize(baseFont.pointSize * emojiOnlyFontScale) : baseFont
    }

    /// 记号 → 富文本：心情与 GIF 共用同一正则分派；未解析到的记号留原文
    /// （未知心情 key、无对应 image key 的 GIF、旧客户端的手打文本都留原文，不崩）。
    /// gifImageKeys：本篇 images 里的完整 key（解析 [gif:] 时按 rand 找回）；
    /// gifFirstFrames：rand → 已缓存的首帧（编辑器回填时用，缺了即占位）。
    static func inlineAttributedText(from plain: String, font: UIFont, color: UIColor, paragraphStyle: NSParagraphStyle?, dark: Bool, gifImageKeys: [String]? = nil, gifFirstFrames: [String: UIImage]? = nil) -> NSAttributedString {
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let paragraphStyle = paragraphStyle { attrs[.paragraphStyle] = paragraphStyle }
        guard let regex = try? NSRegularExpression(pattern: "\\[mood:([a-z]+)\\]|\\[gif:([a-z0-9]+)\\]", options: []) else {
            return NSAttributedString(string: plain, attributes: attrs)
        }
        let ns = plain as NSString
        let result = NSMutableAttributedString()
        var cursor = 0
        for match in regex.matches(in: plain, options: [], range: NSRange(location: 0, length: ns.length)) {
            let range = match.range
            if range.location > cursor {
                result.append(NSAttributedString(string: ns.substring(with: NSRange(location: cursor, length: range.location - cursor)), attributes: attrs))
            }
            if match.range(at: 1).location != NSNotFound {
                let key = ns.substring(with: match.range(at: 1))
                if let attachment = inlineAttachment(for: key, font: font, dark: dark) {
                    result.append(attachment)
                } else {
                    result.append(NSAttributedString(string: ns.substring(with: range), attributes: attrs))
                }
            } else {
                let rand = ns.substring(with: match.range(at: 2))
                if let keys = gifImageKeys, BearyGIF.fullKey(for: rand, in: keys) != nil,
                   let gifAttachment = inlineGIFAttachment(randKey: rand, font: font, firstFrame: gifFirstFrames?[rand]) {
                    result.append(gifAttachment)
                } else {
                    result.append(NSAttributedString(string: ns.substring(with: range), attributes: attrs))
                }
            }
            cursor = range.location + range.length
        }
        if cursor < ns.length {
            result.append(NSAttributedString(string: ns.substring(from: cursor), attributes: attrs))
        }
        return result
    }
    /// 可见字数：一个记号只算 1 字（图占 1 格），供草稿箱字数等纯文本面用；
    /// 编辑器内直接用 attributed 长度（附件本就是 1 格），不用本函数。
    static func inlineVisibleCount(of plain: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: "\\[mood:([a-z]+)\\]|\\[gif:([a-z0-9]+)\\]", options: []) else { return plain.count }
        let ns = plain as NSString
        var count = plain.count
        for match in regex.matches(in: plain, options: [], range: NSRange(location: 0, length: ns.length)) {
            if match.range(at: 1).location != NSNotFound {
                let key = ns.substring(with: match.range(at: 1))
                if bearMoodKeys.contains(key) { count -= (match.range.length - 1) }
            } else {
                count -= (match.range.length - 1)
            }
        }
        return count
    }

    /// 截断文本尾部的半截记号：服务端摘要按字切片，可能正好切在
    /// [mood:]/[gif:] 记号中间，残段无法匹配、渲染时会原文露出；
    /// 渲染前去掉。完整记号以 ] 结尾，不会被本正则误伤。
    static func stripTrailingPartialInlineToken(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\[(mood|gif):[a-z0-9]*$", options: []) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    /// 分享／纯文本面：去掉完整的 [mood:]/[gif:] 记号，只留文字。
    /// 与 inlineAttributedText 同一记号正则（渲染时留原文的未知 key／
    /// 大写等，这里同样保留）。未闭合的手打残段不在此处理——
    /// 截断后再走 stripTrailingPartialInlineToken 去尾部残段。
    static func plainTextWithoutInlineTokens(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\[mood:([a-z]+)\\]|\\[gif:([a-z0-9]+)\\]", options: []) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    /// 天气 key → 中文名（与网页 WX_DEFS 同集 9 种）。
    static let weatherNames: [String: String] = [
        "sun": "晴", "cloud": "多云", "cloudy": "阴", "rain": "雨", "snow": "雪",
        "fog": "雾", "thunder": "雷阵雨", "wind": "风", "night": "夜晚",
    ]

    /// 天气 key → Lottie 资源 key：night 对应 LottieWeather/moon；其余直通
    /// （drizzle/hail/overcast 也有对应 json）。
    static func weatherLottieKey(for weatherKey: String) -> String {
        weatherKey == "night" ? "moon" : weatherKey
    }

    /// 天气 key → 就近静态图 key：drizzle→rain、hail→snow、overcast→cloudy；
    /// 其余直通。三种只有 Lottie、没有 icon_wx_* 静态图，静态回退用就近图。
    static func weatherStaticKey(for weatherKey: String) -> String {
        switch weatherKey {
        case "drizzle": return "rain"
        case "hail": return "snow"
        case "overcast": return "cloudy"
        default: return weatherKey
        }
    }

    /// iCity：可见性切换无需确认（选择本身即确认，翻回即撤销），旧公开确认框常量已删除。
}

/// 天气 Lottie 覆盖层播／停（卡片落点行与详情页共用；原两处各写一套）。
/// 统一行为取详情版：已有覆盖层须仍挂在图标视图上且同 key 才重播；
/// 图标无底层静态图（fallback 为 nil）时不建覆盖层；无天气 key 或图标
/// 隐藏时停掉旧层。映射走 BearyText.weatherLottieKey（卡片原私有副本已删）。
enum BearyWeatherLottie {
    /// 播：天气 key 非空且图标可见时建／重播覆盖层；否则停旧层。
    static func play(weatherKey: String?, iconView: UIImageView, overlay: inout BearyEmoteView?) {
        guard let weatherKey = weatherKey, !weatherKey.isEmpty, iconView.isHidden == false else {
            stop(overlay: &overlay)
            return
        }
        let lottieKey = BearyText.weatherLottieKey(for: weatherKey)
        if let existing = overlay, existing.superview === iconView, existing.emoteKey == lottieKey {
            existing.play()
            return
        }
        stop(overlay: &overlay)
        guard let fallback = iconView.image else { return }
        let view = BearyEmoteView(key: lottieKey, animated: true, fallbackImage: fallback)
        view.isUserInteractionEnabled = false
        view.translatesAutoresizingMaskIntoConstraints = false
        iconView.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: iconView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: iconView.trailingAnchor),
            view.topAnchor.constraint(equalTo: iconView.topAnchor),
            view.bottomAnchor.constraint(equalTo: iconView.bottomAnchor),
        ])
        overlay = view
    }

    /// 停：停播并摘掉覆盖层，底层 wx 静态图即恢复。
    static func stop(overlay: inout BearyEmoteView?) {
        overlay?.stop()
        overlay?.removeFromSuperview()
        overlay = nil
    }
}

// MARK: - 日记展示用标题

/// 展示用标题（离线保存／广场轮播共用，2026-11-22 Li 定可复用抽取第 9 项）：
/// 标题非空即用标题（不截），否则取正文行，再无即“无标题日记”。
/// 两处调用点原有行为除 fallback 文案外一律保留：
/// 离线 maxLength 24、只取首行；广场 maxLength 30、跳过空行取首个非空行。
/// 截断口落在记号中间时去掉半截记号（main 的新口径，BearyInlineToken.stripTrailingPartial）。
enum BearyEntryTitle {
    static func displayTitle(for entry: Entry, maxLength: Int, skipEmptyLines: Bool) -> String {
        if let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if skipEmptyLines {
            guard let content = entry.content else { return NSLocalizedString("entry.untitled", comment: "") }
            for line in content.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return BearyInlineToken.stripTrailingPartial(String(trimmed.prefix(maxLength))) }
            }
        } else if let content = entry.content?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty {
            let firstLine = content.components(separatedBy: .newlines).first ?? content
            let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return BearyInlineToken.stripTrailingPartial(String(trimmed.prefix(maxLength))) }
        }
        return NSLocalizedString("entry.untitled", comment: "")
    }
}

/// 复制按钮「已复制」闪回：邀请码／诊断日志／主页链接三处共用。
/// 口径：统一闪 1.5 秒后恢复原标题，三处都有 VoiceOver 播报。
enum BearyCopyFlash {
    /// 三处统一的闪回时长。
    static let defaultDuration: TimeInterval = 1.5

    /// 点复制后按钮改「已复制」、播报、到时恢复原标题。
    static func flashCopied(on button: UIButton, originalTitle: String, duration: TimeInterval = defaultDuration, announce: String) {
        button.setTitle(NSLocalizedString("common.copied", comment: ""), for: .normal)
        UIAccessibility.post(notification: .announcement, argument: announce)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak button] in
            button?.setTitle(originalTitle, for: .normal)
        }
    }
}

// MARK: - 写接口响应模型（BearyAPI 用 convertFromSnakeCase 解码）

struct LikeResponse: Decodable {
    var ok: Bool?
    var liked: Bool?
    var count: Int?
}

struct BookmarkResponse: Decodable {
    var ok: Bool?
    var bookmarked: Bool?
}

/// 乐观计数共享协议（第十五遍第 7 条）：确认态快照＋代次校验＋失败回滚。
/// 详情／卡片／个人页／许愿墙此前各写一套，现共用同一小 helper；
/// 各页的合并时机（详情整 Entry 合并 vs 卡片逐字段同步）各留自己的。
/// 点赞计数的确认态用 `BearyLikeState`（liked＋count），投票用
/// `BearyVoteState`（vote＋up＋down），收藏用 `BearyBookmarkState`
///（bookmarked＋count；2026-12-05 三套审查 L-03 起收藏数随图标显示，须与点赞同款乐观计数）。
struct BearyLikeState: Equatable {
    var liked: Bool
    var count: Int
}

struct BearyBookmarkState: Equatable {
    var bookmarked: Bool
    var count: Int
}

struct BearyVoteState: Equatable {
    /// 当前票：1 赞成／-1 反对／nil 无票。
    var vote: Int?
    var up: Int
    var down: Int
}

/// 单条目的确认态：确认值＋代次。点按时 `beginRequest()` 取代次并立即
/// 乐观渲染；回包先过 `isCurrent(_:)`（过期直接丢弃），成功
/// `confirm(_:value:)` 写新确认态，失败读 `confirmed` 滚回；
/// 取数合并时 `hasUnconfirmedRequest(changedDuringFetch:)` 为真则护乐观值，
/// 否则回包即新确认态（`adopt(_:)` 接纳）。
struct BearyConfirmedState<Value> {
    var confirmed: Value
    private(set) var seq = 0
    private(set) var confirmedSeq = 0

    init(confirmed: Value) {
        self.confirmed = confirmed
    }

    mutating func reset(to value: Value) {
        confirmed = value
        seq = 0
        confirmedSeq = 0
    }

    mutating func beginRequest() -> Int {
        seq += 1
        return seq
    }

    func isCurrent(_ reqSeq: Int) -> Bool {
        reqSeq == seq
    }

    func hasUnconfirmedRequest(changedDuringFetch: Bool = false) -> Bool {
        seq != confirmedSeq || changedDuringFetch
    }

    mutating func confirm(_ reqSeq: Int, value: Value) {
        guard reqSeq == seq else { return }
        confirmedSeq = reqSeq
        confirmed = value
    }

    /// 回包已是最新一代：先记代次已确认，再按成功／失败分流
    ///（旧代码在守卫后即记 confirmedSeq，失败也不例外——否则取数合并
    /// 会一直把已回滚的旧值当在途乐观值护着）。
    mutating func markConfirmed(_ reqSeq: Int) {
        guard reqSeq == seq else { return }
        confirmedSeq = reqSeq
    }

    mutating func adopt(_ value: Value) {
        confirmedSeq = seq
        confirmed = value
    }
}

/// 按 id 键的确认态表（个人页收藏按 entryId、许愿墙投票按 wishId）：
/// 代次与确认值各记一本，与单条目 `BearyConfirmedState` 同口径；
/// 字典里有 key 即已播种（许愿墙 nil 票与“未播种”以此区分）。
struct BearyConfirmedStatesById<Key: Hashable, Value> {
    private var confirmed: [Key: Value] = [:]
    private var seq: [Key: Int] = [:]
    private var confirmedSeq: [Key: Int] = [:]

    func confirmedValue(for id: Key) -> Value? {
        confirmed[id]
    }

    func isSettled(for id: Key) -> Bool {
        (seq[id] ?? 0) == (confirmedSeq[id] ?? 0)
    }

    func isCurrent(_ reqSeq: Int, for id: Key) -> Bool {
        reqSeq == (seq[id] ?? 0)
    }

    mutating func seedIfAbsent(for id: Key, value: Value) {
        if confirmed[id] == nil {
            confirmed[id] = value
        }
    }

    mutating func setConfirmed(for id: Key, value: Value) {
        confirmed[id] = value
    }

    mutating func adopt(for id: Key, value: Value) {
        confirmed[id] = value
        confirmedSeq[id] = seq[id] ?? 0
    }

    mutating func beginRequest(for id: Key) -> Int {
        let next = (seq[id] ?? 0) + 1
        seq[id] = next
        return next
    }

    mutating func confirm(_ reqSeq: Int, for id: Key, value: Value) {
        guard reqSeq == (seq[id] ?? 0) else { return }
        confirmedSeq[id] = reqSeq
        confirmed[id] = value
    }

    /// 回包已是最新一代：先记代次已确认，再按成功／失败分流（同上）。
    mutating func markConfirmed(_ reqSeq: Int, for id: Key) {
        guard reqSeq == (seq[id] ?? 0) else { return }
        confirmedSeq[id] = reqSeq
    }
}

struct EmoteResponse: Decodable {
    var ok: Bool?
    var emotes: [EmoteCount]?
}

/// 回应顺序（互动批）：服务端聚合无 ORDER BY，平手时回包顺序≠已显示顺序；
/// 直接覆盖会把刚贴的（count=1）按回包顺序顶到前面。合并口径与网页
/// applyEmoteToggle + 稳定 count 降序等价：旧顺序先行（只改计数/mine、
/// 掉出聚合的摘掉），服务端新增 key 按回包顺序追加在末尾；渲染层再做
/// 稳定 count 降序时，新贴的 count=1 在平手组里自然留在末尾，不抢前面。
/// 幂等：对同一回包重复合并结果不变，跨页回传可复用同一合并。
enum BearyEmoteOrder {
    static func merged(previous: [EmoteCount]?, server: [EmoteCount]) -> [EmoteCount] {
        var serverByKey: [String: EmoteCount] = [:]
        var serverOrder: [String] = []
        for item in server {
            guard let key = item.emote, !key.isEmpty, serverByKey[key] == nil else { continue }
            serverByKey[key] = item
            serverOrder.append(key)
        }
        var out: [EmoteCount] = []
        var seen = Set<String>()
        for item in previous ?? [] {
            guard let key = item.emote, !key.isEmpty, seen.contains(key) == false else { continue }
            seen.insert(key)
            if let fresh = serverByKey[key] { out.append(fresh) }
        }
        for key in serverOrder where seen.contains(key) == false {
            seen.insert(key)
            if let fresh = serverByKey[key] { out.append(fresh) }
        }
        return out
    }

    /// 顺序敏感签名（key:count:mine 逗号串），供就地同步判等：相等即跳过重绘。
    static func signature(_ list: [EmoteCount]?) -> String {
        (list ?? []).map { "\($0.emote ?? ""):\($0.count ?? 0):\($0.mine ?? false)" }.joined(separator: ",")
    }

    /// 先行增量（详情／卡片／个人页三处共用，逐字等价）：贴上时该 key 计数 +1
    /// （无此 key 则 mine 新建 1）；摘下时计数 −1（到 0 即整项消失，mine 恒 false 化）。
    static func delta(_ list: [EmoteCount], key: String, added: Bool) -> [EmoteCount] {
        var out: [EmoteCount] = []
        var found = false
        for var item in list {
            guard let itemKey = item.emote, !itemKey.isEmpty else { continue }
            if itemKey == key {
                found = true
                if added {
                    item.count = (item.count ?? 0) + 1
                    item.mine = true
                    out.append(item)
                } else {
                    let next = (item.count ?? 0) - 1
                    if next > 0 {
                        item.count = next
                        item.mine = false
                        out.append(item)
                    }
                }
            } else {
                out.append(item)
            }
        }
        if added && found == false {
            out.append(EmoteCount(emote: key, count: 1, mine: true))
        }
        return out
    }
}

/// 回应串行提交器（四处共用：卡片／详情／个人页／盲盒）。
///
/// postEmote 是“同只 POST 即切换”，不能并行发：2026-11-21 定口径要求
/// “回应快连点与点赞同款：每次点按都落地、带代次、过期回包丢弃”。
/// 提交器只负责“发哪只、什么时候发、回包后下一步”——调用方仍做自己的
/// 先行渲染／动效／回滚：
/// - 点按：按显示态取反记下意图（期望的 mine 集）；空闲且意图与确认态
///   有差时立即发，否则只排队（不吞点按、不并行发请求）。
/// - 回包：代次对不上在途请求即过期回包，直接丢弃；成功时按回包 emotes
///   更新确认态，再按期望与确认态的差逐只补发；失败时只丢弃本次请求的
///   意图（点赞 submitLike 同款：后来的点按意图仍保留，调用方按确认态
///   回滚、先行态按期望重放、再按最新意图补发），调用方按确认态回滚并
///   提示（失败的切换是否已在服务端生效无法判定，沿用现有单次点按的
///   回滚口径，不静默重试本次请求）。
/// - 对齐只在收敛（settled）时做：BearyEmoteOrder.merged 会丢掉不在服务
///   端列表里的 key，未发送的先行意图绝不能在中途被一次对齐抹掉。
final class BearyEmoteSerialSubmitter {
    /// 回包／点按后的下一步。
    enum Decision {
        /// 应发这只切换（代次 seq，调用方发请求时原样带回）。
        case send(seq: Int, key: String, added: Bool)
        /// 已收敛：无在途、无与确认态有差的意图——调用方可按确认态对齐。
        case settled
        /// 已记下意图（或在途未完），现在无请求可发，等回包后再补发。
        case pending
        /// 在途请求失败——本次请求的意图已丢弃（调用方按确认态回滚并提示）；
        /// 其他 key 上后来点按的意图仍保留，调用方重放先行态后补发。
        case failed(unauthorized: Bool)
        /// 过期回包（代次对不上在途请求）——直接丢弃。
        case stale
    }

    /// 服务端确认的完整回应列表（每次成功回包更新；失败回滚的基准）。
    private(set) var baseline: [EmoteCount]
    /// 用户最新意图的 mine 集（只含点过的 key）。
    private var desiredMine: [String: Bool] = [:]
    /// 待处理意图的 key（点按顺序，去重）。
    private var pendingKeys: [String] = []
    /// 在途请求的 key。
    private var inFlightKey: String?
    /// 发请求代次（每次发 +1；reset 后旧代次失效）。
    private var seq = 0

    var isBusy: Bool { inFlightKey != nil }

    init(baseline: [EmoteCount] = []) {
        self.baseline = baseline
    }

    /// 外部数据刷新时对齐确认态（只在空闲时生效；在途时不碰确认态，
    /// 防外部刷新冲掉在途意图；复用／换篇时走 reset）。
    func sync(baseline: [EmoteCount]) {
        guard inFlightKey == nil else { return }
        self.baseline = baseline
        desiredMine.removeAll()
        pendingKeys.removeAll()
    }

    /// 复用／换篇／换交换时硬复位（在途请求的后续回包凭代次丢弃）。
    func reset(baseline: [EmoteCount]) {
        seq += 1
        self.baseline = baseline
        desiredMine.removeAll()
        pendingKeys.removeAll()
        inFlightKey = nil
    }

    /// 确认态里该 key 的 mine（不在列表里即未贴）。
    func confirmedMine(for key: String) -> Bool {
        baseline.first(where: { $0.emote == key })?.mine ?? false
    }

    /// 只记意图，不发请求（发送需暂缓时用，如摘下动画未播完；稍后调
    /// startNextSend 补发）。
    func recordTap(key: String, displayedMine: Bool) {
        desiredMine[key] = !displayedMine
        if !pendingKeys.contains(key) { pendingKeys.append(key) }
    }

    /// 点按：记下意图；空闲且有差时返回应发的那只，否则 pending／settled。
    func tap(key: String, displayedMine: Bool) -> Decision {
        recordTap(key: key, displayedMine: displayedMine)
        return startNextSend()
    }

    /// 空闲且有与确认态有差的意图时开始下一发；否则 pending（在途）或
    /// settled（已收敛）。
    func startNextSend() -> Decision {
        guard inFlightKey == nil else { return .pending }
        prunePending()
        guard let key = pendingKeys.first else { return .settled }
        seq += 1
        inFlightKey = key
        return .send(seq: seq, key: key, added: desiredMine[key] ?? false)
    }

    /// 回包：seq／key 对不上在途请求即过期回包，直接丢弃。
    func response(seq: Int, key: String, result: Result<[EmoteCount]?, APIError>) -> Decision {
        guard seq == self.seq, key == inFlightKey else { return .stale }
        inFlightKey = nil
        switch result {
        case .success(let emotes):
            if let emotes {
                baseline = emotes
            } else {
                // 成功但未带聚合（服务端正常必带，此处只防畸形回包）：
                // 按 ok 推断本次切换已生效，把确认态里该 key 的 mine 置为
                // 期望值——否则下一发会误判意图未达成、把同一只再切回去。
                baseline = Self.withMine(baseline, key: key, mine: desiredMine[key] ?? !confirmedMine(for: key))
            }
            return startNextSend()
        case .failure(let err):
            // 只丢弃本次请求的意图：其他 key 上后来点按的意图一律保留
            // （点赞 submitLike 同款）。同一 key 后来的点按若与本次请求同向，
            // 与本次意图无法区分——不静默重试（失败的切换是否已在服务端生效
            // 无法判定，重发可能把已生效的切换再切回去）；失败 toast 已提示用户重试。
            desiredMine.removeValue(forKey: key)
            pendingKeys.removeAll { $0 == key }
            if case .unauthorized = err { return .failed(unauthorized: true) }
            return .failed(unauthorized: false)
        }
    }

    /// 期望的完整回应列表（确认态＋未落地的意图，供失败后重放先行态）。
    /// 只含与确认态有差的意图；两次点按互相抵消的 key 不在其中。
    func desiredList() -> [EmoteCount] {
        var list = baseline
        for key in pendingKeys {
            guard let desired = desiredMine[key], desired != confirmedMine(for: key) else { continue }
            list = Self.withMine(list, key: key, mine: desired)
        }
        return list
    }

    /// 按确认态回滚的显示列表（保持当前显示顺序，只取确认值）。
    func rollbackList(displayed: [EmoteCount]) -> [EmoteCount] {
        BearyEmoteOrder.merged(previous: displayed, server: baseline)
    }

    /// 删掉已与确认态一致的意图（两次点按互相抵消时不再补发）。
    private func prunePending() {
        pendingKeys.removeAll { desiredMine[$0] == confirmedMine(for: $0) }
    }

    /// 单只切换增量（与各处 emoteDelta 同款口径）：贴上 +1／mine，摘下 −1（到 0 消失）。
    private static func withMine(_ list: [EmoteCount], key: String, mine: Bool) -> [EmoteCount] {
        var out: [EmoteCount] = []
        var found = false
        for var item in list {
            guard let itemKey = item.emote, !itemKey.isEmpty else { continue }
            if itemKey == key {
                found = true
                if mine {
                    item.count = (item.count ?? 0) + 1
                    item.mine = true
                    out.append(item)
                } else {
                    let next = (item.count ?? 0) - 1
                    if next > 0 {
                        item.count = next
                        item.mine = false
                        out.append(item)
                    }
                }
            } else {
                out.append(item)
            }
        }
        if mine && !found {
            out.append(EmoteCount(emote: key, count: 1, mine: true))
        }
        return out
    }
}

struct UploadResponse: Decodable {
    var key: String?
    /// 实况视频 key（服务端 live_key；仅附带 videoDataUrl 的实况上传才有）。
    var liveKey: String?    /// GIF 上传时库已满 100（服务端 library_full；图本身已上传，只是不进库）。
    var libraryFull: Bool?
    /// 自定义表情上传去重命中（服务端 duplicate：true；指纹已在库里，
    /// 直接回了原来那个 key，没再存一份；客户端据此 toast“已经添加过了”）。
    var duplicate: Bool?
}

/// 视频日记上传回包（POST /beary/api/videos/upload；key 解码走
/// convertFromSnakeCase：poster_key/poster_url 直解）：url/poster_url
/// 为约 24 小时有效的签名链接。
struct VideoUploadResponse: Decodable {
    var key: String?
    var url: String?
    var posterKey: String?
    var posterUrl: String?
}

/// 视频原图分片上传 init 回包（POST /beary/api/videos/upload-init，
/// 已上线 2026-12-01）：upload_id 为本次上传会话 id（约 250 字符，
/// 作 query 参数时须经 URLComponents 编码）；key/poster_key 为合成后
/// 的 R2 key；url/poster_url 为签名链接。服务端不回 part_size，单片
/// 大小由客户端按 BearyVideoDiary.originalPartBytes（5MB）定。
struct VideoUploadInitResponse: Decodable {
    var uploadId: String?
    var key: String?
    var url: String?
    var posterKey: String?
    var posterUrl: String?
}

/// 视频原图分片上传 part 回包（POST /beary/api/videos/upload-part，
/// 已上线 2026-12-01）：body 为一片原始字节，服务端回
/// {part_number, etag, size}；etag 须随草稿持久化，complete 时原样交回。
struct VideoUploadPartResponse: Decodable {
    var partNumber: Int?
    var etag: String?
    var size: Int?
}

/// 视频原图分片上传 abort 回包（POST /beary/api/videos/upload-abort，
/// 已上线 2026-12-01）：{ok, aborted}；会话已不存在时回
/// {ok: true, aborted: false}（幂等）。
struct VideoUploadAbortResponse: Decodable {
    var ok: Bool?
    var aborted: Bool?
}
/// 单图一次上传尝试（编辑器 `uploadPrepared` 与发布中心 `uploadOne` 共用）：
/// 备三件套 dataURL → 调 `uploadImage` → 校验回包。
/// 校验口径（两处原先逐字一致）：key 缺失按失败；附带实况视频时 liveKey 缺失／
/// 空串也按失败，绝不把实况静默降级为静态。网络失败原样透传。
/// 不含：令牌代次／账号门控、实况超限提示、进度估算、并发泵、成功后写回草稿
/// 与编辑器 UI 态——各调用方留自己的。
enum BearyImageUploadAttempt {
    /// 网络失败原样透传；key 缺失与实况 liveKey 缺失各是一类失败，
    /// 调用方按原有文案分别处理。
    enum Failure: Error {
        case network(APIError)
        case missingKey
        case missingLiveKey
    }

    struct Success {
        let key: String
        let liveKey: String?
    }

    /// 返回上传任务句柄（编辑器用它做取消）；completion 不保证在主线程，
    /// 调用方自行回主线程更新 UI。
    @discardableResult
    static func upload(full: (data: Data, w: Int, h: Int), thumbData: Data, liveVideoData: Data? = nil, mimeType: String = "image/jpeg", uploadProgress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<Success, Failure>) -> Void) -> URLSessionDataTask? {
        let dataUrl = BearyImagePrep.dataURL(full.data, mimeType: mimeType)
        let thumbDataUrl = BearyImagePrep.dataURL(thumbData)
        let videoDataUrl = liveVideoData.map { BearyLivePhoto.videoDataURL($0) }
        return BearyAPI.shared.uploadImage(dataUrl: dataUrl, width: full.w, height: full.h, thumbDataUrl: thumbDataUrl, videoDataUrl: videoDataUrl, uploadProgress: uploadProgress) { result in
            switch result {
            case .success(let resp):
                guard let key = resp.key else {
                    completion(.failure(.missingKey))
                    return
                }
                if liveVideoData != nil, resp.liveKey == nil || resp.liveKey?.isEmpty == true {
                    completion(.failure(.missingLiveKey))
                    return
                }
                completion(.success(Success(key: key, liveKey: resp.liveKey)))
            case .failure(let error):
                completion(.failure(.network(error)))
            }
        }
    }
}

/// 个人 GIF 库列表回包（GET /beary/api/gif-library）。
struct GIFLibraryListResponse: Decodable {
    var keys: [String]?
}

/// 个人 GIF 库添加回包（POST /beary/api/gif-library/add；已在库里时 added=false）。
struct GIFLibraryAddResponse: Decodable {
    var ok: Bool?
    var added: Bool?
}

struct CreateResponse: Decodable {
    var id: String?
    var publishAt: Int?
    var editDeadline: Int?
    var deduped: Bool?
}

// MARK: - BearyAPI 写接口扩展（端点均已在 teddy_beary/worker.js 后端核实）

extension BearyAPI {
    /// 点赞：liked=true 发 POST，liked=false 发 DELETE；响应带权威计数，前端一律以它覆盖本地计数。
    /// 未公开日记会 404；未登录 401（走 onUnauthorized）。
    func toggleLike(id: String, liked: Bool, completion: @escaping (Result<LikeResponse, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        request("/beary/api/entries/\(safe)/like", method: liked ? "POST" : "DELETE", completion: completion)
    }

    /// 收藏开关：POST 一次即取反；仅已公开日记可用。
    func toggleBookmark(id: String, completion: @escaping (Result<BookmarkResponse, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        request("/beary/api/entries/\(safe)/bookmark", method: "POST", completion: completion)
    }

    /// 回应：POST 同一 emote 即撤下；响应带聚合后的 emotes，前端一律以它覆盖。
    /// 产品规则（2026-10-26 多选定版）：每人每篇可贴多种回应；点新回应只直接
    /// POST 新增，点已贴过的只撤那只，不摘另一只。
    func postEmote(id: String, emote: String, completion: @escaping (Result<EmoteResponse, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        request("/beary/api/entries/\(safe)/emote", method: "POST", jsonBody: ["emote": emote], completion: completion)
    }

    /// 某只回应的贴出人（只读，作者本人看自己的日记用）：GET /beary/api/entries/:id/emotes/:emote/users。
    /// 客户端没有每表情的贴出人数据（EmoteCount 只有 emote／count／mine），点 chip 时现取。
    /// 仅作者可查（服务端作者门，非作者／不存在回 404）；回包与好友列表同形 {users: [{id, display_name, handle, avatar_url}]}。
    /// 服务端 diff 在 ~/workspace/no-self-emote-server-diff/，随 PR #2087 合入后部署；未部署前调它会 404，调用方按失败态处理。
    func fetchEmotePosters(entryId: String, emote: String, completion: @escaping (Result<BearyAPI.FriendListResponse, APIError>) -> Void) {
        let safeId = entryId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entryId
        let safeEmote = emote.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? emote
        request("/beary/api/entries/\(safeId)/emotes/\(safeEmote)/users", completion: completion)
    }

    /// 图片上传：dataUrl 与 thumb 均为 base64 JPEG data URL；单图 ≤5MB、缩略图 ≤2MB。
    /// 成功返回 R2 key（原图与缩略图共用该 key，缩略图另存 key+'_t'）。
    /// 实况：videoDataUrl 非空时才附带（data:video/quicktime;base64,... 的 mov，
    /// App 端已限 ≤10MB），后端把视频存 key+'_live' 并回 live_key；videoDataUrl
    /// 为 nil 时 body 与旧版一字相同，非实况上传路径不动。
    /// 审计-编辑器详情：返回在途任务，供编辑器取消上传用（调用方不
    /// 用时可忽略返回值）。
    /// 自动重试一次（2026-11-22）：首发失败且是瞬时失败（网络错误／5xx／
    /// 408／429）时，用同一 body 静默重传一次——不 toast、不改加载态
    /// （上传走行内进度，重试那次用户基本看不到）；重试也失败、或首发
    /// 失败不是瞬时失败时，原失败原样回给调用方，调用方照常亮红底
    /// 「上传失败，点按重试」块（点按重试仍走新的 uploadImage 调用）。
    /// 同一调用最多重传一次；401／取消／4xx 不重试。重试前重比 epoch
    /// 与账号，任一已变即停（与 request 的重试口径同款，不把旧账号的
    /// 图重发进新账号）。返回值仍是首发任务，重试任务不经返回值返回
    /// （与 request 的重试口径同款）。首发已落图、回包丢失时重试会留
    /// 一个孤儿对象（只占存储，调用方只认重试回的 key）。
    @discardableResult
    func uploadImage(dataUrl: String, width: Int, height: Int, thumbDataUrl: String?, videoDataUrl: String? = nil, fingerprint: String? = nil, uploadProgress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<UploadResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["dataUrl": dataUrl, "w": width, "h": height]
        if let t = thumbDataUrl { body["thumb"] = t }
        if let v = videoDataUrl { body["videoDataUrl"] = v }
        // 自定义表情去重指纹（压完文件的 SHA-256 hex）：只表情上传路传，
        // 普通照片上传不传、服务端不查；命中时服务端直接回旧 key + duplicate。
        if let fp = fingerprint, !fp.isEmpty { body["fingerprint"] = fp }
        let epoch = authEpoch
        let accountId = authAccountId
        var retried = false
        // 局部函数：发一次上传；首发瞬时失败时静默再发一次。completion
        // 只在最终结果（成功／重试后失败／不可重试失败）时调一次。
        func send(_ completion: @escaping (Result<UploadResponse, APIError>) -> Void) -> URLSessionDataTask? {
            request("/beary/api/images/upload", method: "POST", jsonBody: body, uploadProgress: uploadProgress) { [weak self] (result: Result<UploadResponse, APIError>) in
                switch result {
                case .success:
                    completion(result)
                case .failure(let error):
                    let retryable: Bool
                    switch error {
                    case .network:
                        retryable = true
                    case .http(let status, _):
                        retryable = status >= 500 || status == 408 || status == 429
                    default:
                        retryable = false
                    }
                    guard !retried, retryable else {
                        completion(result)
                        return
                    }
                    guard let self = self, epoch == self.authEpoch, accountId == self.authAccountId else {
                        completion(result)
                        return
                    }
                    retried = true
                    _ = send(completion)
                }
            }
        }
        return send(completion)
    }

    /// 视频日记上传：POST /beary/api/videos/upload，body 与图片上传同款
    /// JSON dataUrl 思路——dataUrl 为 data:video/mp4;base64,...（或
    /// data:video/quicktime;base64,...），poster 为首帧 JPEG dataUrl
    /// （≤2MB），duration 秒数（≤60），w/h 为视频宽高。
    /// 成功返回 {key, url, poster_key, poster_url}（url/poster_url 为
    /// 约 24 小时有效的签名链接）；失败：400 校验错、403 not_plus、
    /// 409 不可用、503 服务端错。返回在途任务，供编辑器取消上传用
    /// （调用方不用时可忽略返回值；上传本身仍不重试，见 request 注释）。
    @discardableResult
    func uploadVideo(dataUrl: String, poster: String, duration: Int, width: Int, height: Int, uploadProgress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<VideoUploadResponse, APIError>) -> Void) -> URLSessionDataTask? {
        let body: [String: Any] = ["dataUrl": dataUrl, "poster": poster, "duration": duration, "w": width, "h": height]
        return request("/beary/api/videos/upload", method: "POST", jsonBody: body, uploadProgress: uploadProgress, completion: completion)
    }

    /// 视频原图分片上传 init：POST /beary/api/videos/upload-init，body
    /// {ext, size, duration, w, h, poster}（poster 为首帧 JPEG dataUrl，
    /// ≤2MB；ext 为 "mp4"/"mov"；size 1..100MB；duration ≤60）。
    /// 回 {upload_id, key, url, poster_key, poster_url}；服务端不回
    /// part_size，单片大小由客户端按 originalPartBytes 定。
    /// 403 not_plus／400 校验错／413 封面超限；404 即接口未部署
    /// （见 BearyVideoChunkedUpload）。
    @discardableResult
    func uploadVideoInit(duration: Int, width: Int, height: Int, size: Int, ext: String, poster: String, completion: @escaping (Result<VideoUploadInitResponse, APIError>) -> Void) -> URLSessionDataTask? {
        let body: [String: Any] = ["ext": ext, "size": size, "duration": duration, "w": width, "h": height, "poster": poster]
        return request("/beary/api/videos/upload-init", method: "POST", jsonBody: body, timeout: BearyVideoDiary.partTimeout, completion: completion)
    }

    /// 视频原图分片上传 part：POST /beary/api/videos/upload-part
    /// ?upload_id=..&part=N，body 为一片原始字节（不是 base64 JSON；
    /// App 用 5MB 一片，服务端单片封顶 10MB、除最后一片外不得小于
    /// 5MiB）。回 {part_number, etag, size}；片上传按 (upload_id, part)
    /// 幂等，重发同片号覆盖；part 从 1 开始编号。
    @discardableResult
    func uploadVideoPart(uploadId: String, part: Int, data: Data, uploadProgress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<VideoUploadPartResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return request("/beary/api/videos/upload-part", query: ["upload_id": uploadId, "part": "\(part)"], method: "POST", rawBody: data, contentType: "application/octet-stream", timeout: BearyVideoDiary.partTimeout, uploadProgress: uploadProgress, completion: completion)
    }

    /// 视频原图分片上传 complete：POST /beary/api/videos/upload-complete，
    /// body {upload_id, parts: [{part_number, etag}]}——etag 须与服务端
    /// 已存记录逐片一致（否则 400 part mismatch）、总字节须等于申报
    /// size（否则 400 incomplete upload）、除最后一片外每片 ≥5MiB
    /// （否则 400 part too small）。回 {key, url, poster_key,
    /// poster_url, size}（与 VideoUploadResponse 同形）。
    @discardableResult
    func uploadVideoComplete(uploadId: String, parts: [(partNumber: Int, etag: String)], completion: @escaping (Result<VideoUploadResponse, APIError>) -> Void) -> URLSessionDataTask? {
        let body: [String: Any] = ["upload_id": uploadId, "parts": parts.map { ["part_number": $0.partNumber, "etag": $0.etag] }]
        return request("/beary/api/videos/upload-complete", method: "POST", jsonBody: body, timeout: BearyVideoDiary.partTimeout, completion: completion)
    }

    /// 视频原图分片上传 abort：POST /beary/api/videos/upload-abort，
    /// body {upload_id}。回 {ok, aborted}；会话已不存在时
    /// {ok: true, aborted: false}（幂等）。调用方 fire-and-forget
    /// （删视频／换片时清服务端残留会话，失败不重试）。
    @discardableResult
    func uploadVideoAbort(uploadId: String, completion: @escaping (Result<VideoUploadAbortResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return request("/beary/api/videos/upload-abort", method: "POST", jsonBody: ["upload_id": uploadId], completion: completion)
    }

    /// 个人 GIF 库：GET /beary/api/gif-library，返回本人库 key 列表（最新在前，上限 100）。
    func gifLibraryList(completion: @escaping (Result<GIFLibraryListResponse, APIError>) -> Void) {
        request("/beary/api/gif-library", completion: completion)
    }

    /// 个人 GIF 库：POST /beary/api/gif-library/add {key}；满 100 时 409 'library full'，
    /// 已在库里时 200 {ok:true, added:false}；key 不可见时 403 'not viewable'。
    /// fingerprint（可选）：压完文件的 SHA-256 hex，只自定义表情上传路传，
    /// 服务端存进库行、供上传去重查；长按他人图添加时客户端没文件字节、不传。
    func gifLibraryAdd(key: String, fingerprint: String? = nil, completion: @escaping (Result<GIFLibraryAddResponse, APIError>) -> Void) {
        var body: [String: Any] = ["key": key]
        if let fp = fingerprint, !fp.isEmpty { body["fingerprint"] = fp }
        request("/beary/api/gif-library/add", method: "POST", jsonBody: body, completion: completion)
    }

    /// 个人 GIF 库：POST /beary/api/gif-library/remove {key}；只删行，不删文件。
    func gifLibraryRemove(key: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        requestVoid("/beary/api/gif-library/remove", method: "POST", jsonBody: ["key": key], completion: completion)
    }

    /// 发帖：content 必填 ≤2000 字；images 是已上传的 R2 key 数组（须归属本人且存在）；
    /// mood/weather/quote_id 省略即不传（服务端 validMood/validWeather 对缺失值置 null，与网页同口径）；
    /// iCity：published（0 私密 / 1 公开，默认 0）与 mentioned_user_id（@ 一人，可空）随新建 POST 发出；
    /// recipient_id / notify_recipient 已停写（送达旁路全拆，@ 提醒无按篇开关、公开即提醒）。client_req 须匹配
    /// ^[A-Za-z0-9_-]{8,64}$，用于发布幂等。
    /// 成功 201 返回 {id, publish_at, edit_deadline}；失败码：content required / content too long /
    /// invalid image ownership / image unavailable(409) / create_gap / create_day_limit /
    /// create_ip_limit(429) / create_dup。
    func publishEntry(content: String, images: [String], weather: String? = nil, quoteId: String? = nil, published: Int? = nil, mentionedUserId: Int? = nil, title: String? = nil, clientReq: String, locationName: String? = nil, locationDistrict: String? = nil, locationLatitude: Double? = nil, locationLongitude: Double? = nil, locationCountry: String? = nil, locationRegion: String? = nil, locationCity: String? = nil, locationStreet: String? = nil, temperature: Int? = nil, liveVideos: [String: String]? = nil, visibility: String? = nil, tags: [String]? = nil, date: String? = nil, timeZoneName: String? = nil, video: EntryVideo? = nil, publishQuote: Bool = false, uploadProgress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<CreateResponse, APIError>) -> Void) {
        var body: [String: Any] = ["content": content, "images": images, "client_req": clientReq]
        // 日记时区（2026-11-21 v21 §二，17:02 Li 改）：创建草稿时的设备时区 IANA 标识；
        // nil=省略不传（无记录的旧草稿），服务端回落 Asia/Shanghai。编辑不改时区，故 updateEntry 不发本键。
        if let tz = timeZoneName { body["tz_name"] = tz }
        // 实况：非空才发 live_videos（无实况的新建与旧版 body 一字相同）；
        // 空映射不发（新建无旧态可清，编辑清实况走 updateEntry 的显式空映射）。
        if let live = liveVideos, !live.isEmpty { body["live_videos"] = live }
        // 视频日记：非 nil 才发 video 键（无视频的新建与旧版 body 一字相同）；
        // nil=省略不传，服务端按无视频创建。
        if let video = video {
            body["video"] = ["key": video.key, "poster_key": video.posterKey, "duration": video.duration]
        }
        // 标题透传，nil=省略不传；非 nil 原样传。新建调用方传 preservedTitle
        //（全新日记为 nil、按无标题创建；续写旧草稿时为旧标题原样带回）；
        // 编辑 PUT 不再发显式空串清标题（标题行已去掉、标题不可改），见 updateEntry。
        if let t = title { body["title"] = t }
        if let w = weather { body["weather"] = w }
        // 天气气温：后端 temperature_c 字段未上线前服务端忽略本键，App 端先行透传（与位置字段同款先行口径）；
        // 字段上线后即持久化，卡片/编辑回填凭 Entry.temperatureC 读回。气温只在有天气类型时发。
        if weather != nil, let temp = temperature { body["temperature_c"] = temp }
        // 批 E：位置传两段文本＋经纬度（2026-11-14 Li 定改存经纬度）；nil=省略不传（服务端保留缺省 NULL）。
        // 注意：后端字段批尚未落地前服务端可能忽略这几个键，App 端先行透传，
        // 位置持久化以后端批上线为准（见 ios/Docs/diary-location-fields.md）。
        if let loc = locationName { body["location_name"] = loc }
        if let district = locationDistrict { body["location_district"] = district }
        if let lat = locationLatitude { body["location_lat"] = lat }
        if let lng = locationLongitude { body["location_lng"] = lng }
        // 2026-11-19 七组版：定位地址精度分级字段（随地点一起发；服务端列未上线
        // 前忽略本键，App 端先行透传，与位置字段同款口径）。
        if let v = locationCountry { body["location_country"] = v }
        if let v = locationRegion { body["location_region"] = v }
        if let v = locationCity { body["location_city"] = v }
        if let v = locationStreet { body["location_street"] = v }
        if let q = quoteId { body["quote_id"] = q }
        // 一并公开原子化（2026-11-22 Li 定）：publishQuote 时服务端在同一次
        // POST 里把原日记翻公开＋新篇落库，要么一起成要么一起不成，不再
        // 先调 setVisibility；只在引用自己的日记时传（他人引用本就要求已公开）。
        if publishQuote { body["publish_quote"] = 1 }
        if let p = published { body["published"] = p }
        /// 好友第一期：visibility 显式发三档；发 friends 时 published 同步为 0
        /// （后端 published 列同步口径：仅 public 为 1，旧版读到仅好友篇按私密处理）。
        if let v = visibility {
            body["visibility"] = v
            if BearyVisibility.isFriendsOnlyValue(v) { body["published"] = 0 }
            if BearyVisibility.isPublicValue(v) { body["published"] = 1 }
            if v == "private" { body["published"] = 0 }
        }
        if let mentioned = mentionedUserId { body["mentioned_user_id"] = mentioned }
        // 标签完整版（2026-11-18）：非空才发 tags（新建无旧态可清，空组不发、服务端不建关联行）。
        if let tags = tags, !tags.isEmpty { body["tags"] = tags }
        // 写一笔写选中日期：date 为 YYYY-MM-DD（今天或过去；未来日服务端 400）。
        // nil = 不发（= 今天，服务端按发布时间盖戳，与旧请求一字相同）；
        // 非 nil 时服务端把 created_at 落在该日（当日此时刻），published_at 同取该值。
        if let d = date { body["date"] = d }
        request("/beary/api/entries", method: "POST", jsonBody: body, uploadProgress: uploadProgress, completion: completion)
    }

    /// 编辑已发日记：PUT /beary/api/entries/:id，字段与网页编辑同款（content/images/mood/weather/quote_id；
    /// iCity：@ 可改，mentioned_user_id 随 PUT 发出；clearMentioned 时显式发 null 清掉 @）。
    /// 服务端不再设编辑期限（冲突清单第 4 条取消 15 分钟锁，编辑永久可改）；
    /// 可见性只走 visibility 接口，不可经此接口改。
    /// 成功只返回 {ok: true}，调用方成功后自行重拉单篇。
    /// 图片须归属本人且存在，否则 400 'invalid image ownership' / 409 'image unavailable'。
    /// silentImageSwap：只给发布后后台自动换原图那一次（finishOriginalSwap）——
    /// 服务端收到后只换图片 key、不改 updated_at，刚发布的日记不凭空多出「编辑于」；
    /// 旧服务端不认识该字段会直接忽略、按老行为 bump 时间。编辑器保存是真编辑，
    /// 绝不传本标记，修改时间照常更新。
    func updateEntry(id: String, content: String, images: [String], weather: String?, quoteId: String?, title: String? = nil, mentionedUserId: Int? = nil, clearMentioned: Bool = false, locationName: String? = nil, locationDistrict: String? = nil, clearLocationName: Bool = false, clearLocationDistrict: Bool = false, locationLatitude: Double? = nil, locationLongitude: Double? = nil, clearLocationCoords: Bool = false, locationCountry: String? = nil, locationRegion: String? = nil, locationCity: String? = nil, locationStreet: String? = nil, clearLocationDetail: Bool = false, temperature: Int? = nil, liveVideos: [String: String]? = nil, tags: [String]? = nil, baselineUpdatedAt: Int? = nil, force: Bool = false, silentImageSwap: Bool = false, video: EntryVideo? = nil, clearVideo: Bool = false, completion: @escaping (Result<Void, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        var body: [String: Any] = ["content": content, "images": images]
        // 实况：调用方算清后才传——非空发映射；显式空映射 = 清掉原实况（删图/
        // 裁剪丢实况后用）；nil = 省略（纯静态编辑与旧版 body 一字相同）。
        if let live = liveVideos { body["live_videos"] = live }
        // 视频日记三态（与 liveVideos 同款口径）：非 nil 发对象（设置/替换）；
        // clearVideo 发显式 null（清除）；都无则省略、服务端保留原值。
        if let video = video {
            body["video"] = ["key": video.key, "poster_key": video.posterKey, "duration": video.duration]
        } else if clearVideo {
            body["video"] = NSNull()
        }
        // 批 E：编辑位置——未动时各值皆空、服务端保留原值；改选时调用方把各键都算清楚
        // （有值发值、无值发显式 null），不出现“只改名不改区、旧区残留”的半更新。
        // 清除整行时各 clear 皆真。经纬度随文本一起发／一起清，不单独改。
        if let loc = locationName { body["location_name"] = loc } else if clearLocationName { body["location_name"] = NSNull() }
        if let district = locationDistrict { body["location_district"] = district } else if clearLocationDistrict { body["location_district"] = NSNull() }
        if let lat = locationLatitude { body["location_lat"] = lat } else if clearLocationCoords { body["location_lat"] = NSNull() }
        if let lng = locationLongitude { body["location_lng"] = lng } else if clearLocationCoords { body["location_lng"] = NSNull() }
        // 2026-11-19 七组版：精度分级字段随地点一起发／一起清（改选地点时
        // 新地点缺哪档就清哪档，不留旧地点残留；未动地点时一概不发）。
        if let v = locationCountry { body["location_country"] = v } else if clearLocationDetail { body["location_country"] = NSNull() }
        if let v = locationRegion { body["location_region"] = v } else if clearLocationDetail { body["location_region"] = NSNull() }
        if let v = locationCity { body["location_city"] = v } else if clearLocationDetail { body["location_city"] = NSNull() }
        if let v = locationStreet { body["location_street"] = v } else if clearLocationDetail { body["location_street"] = NSNull() }
        // 标题透传，nil=省略不传（不改服务端标题）；非 nil 原样传。标题行已去掉后
        // 编辑调用方只传 preservedTitle（旧标题原样、无标题为 nil 即省略），不再发
        // 显式空串清标题；旧 R1“清空发空串清为 NULL”口径随标题行作废。新建不走本函数。
        if let t = title { body["title"] = t }
        if let w = weather { body["weather"] = w }
        // 气温清除须显式发 null：只「有值才发」时，用户在编辑器里清掉气温
        // （步进器「清除」/输入框留空）后 PUT 省略本键，服务端保留旧值，
        // 重进编辑器旧气温复活。天气类型在时气温恒发（值或 null），与位置
        // 清除同款三态；唯一调用方（编辑器编辑）恒传 selectedTemperature，
        // 不存在「没管气温却被误清」的调用点。
        if weather != nil { body["temperature_c"] = temperature ?? NSNull() }
        if let q = quoteId { body["quote_id"] = q }
        if clearMentioned {
            body["mentioned_user_id"] = NSNull()
        } else if let mentioned = mentionedUserId {
            body["mentioned_user_id"] = mentioned
        }
        // 标签完整版（2026-11-18）：非 nil 即整组替换（空数组 = 清掉全部标签）；
        // nil = 省略不传、服务端保留原值。编辑调用方只在标签改动时传值。
        if let tags = tags { body["tags"] = tags }
        // 编辑冲突（另一台设备先改过）：调用方传打开时记下的基线 updated_at
        // （毫秒）；服务端比对不上回 409 edit_conflict。缺基线（旧数据无值）
        // 即不发、服务端不比对；force 只由冲突提示里的“用这台的覆盖”带，绕过比对。
        if let baseline = baselineUpdatedAt { body["expected_updated_at"] = baseline }
        if force { body["force"] = true }
        // 静默换图：只换图片 key、不改 updated_at（见本函数文档）；默认 false 时
        // 本键省略，请求体与旧版一字相同。
        if silentImageSwap { body["silent_image_swap"] = true }
        requestVoid("/beary/api/entries/\(safe)", method: "PUT", jsonBody: body, completion: completion)
    }

    /// 当地天气：GET https://api.teddyhn.com/api/weather（cat-likes Worker 现成接口，open-meteo 取数，
    /// 前端不直连第三方）。不传经纬度时服务端按请求方 Cloudflare 边缘信息定位（IP 回落链路）；
    /// 传合法经纬度时服务端优先用之（GPS 链路）。经纬度只用于本次请求，不写入日记、不落库。
    /// 回包 {temp, code, city}：temp 为摄氏度整数，code 为 WMO 天气代码。code 映射见
    /// weatherKey(forWMOCode:)；未覆盖的代码只回气温、不改天气类型，绝不编一个类型填上。
    /// 取不到（网络错、非 200、字段缺失）即走 failure，调用方如实提示、不填假数据。
    /// 失败只重试一次（与全站 GET 网络错重试 1 次同口径，见 BearyAPI.request；
    /// 天气走 URLSession.shared 直连、无 request 的重试，之前失败即静默留空）。
    func fetchLocalWeather(latitude: Double? = nil, longitude: Double? = nil, completion: @escaping (Result<(weatherKey: String?, temperature: Int, city: String?), Error>) -> Void) {
        fetchLocalWeather(latitude: latitude, longitude: longitude, retried: false, completion: completion)
    }

    private func fetchLocalWeather(latitude: Double?, longitude: Double?, retried: Bool, completion: @escaping (Result<(weatherKey: String?, temperature: Int, city: String?), Error>) -> Void) {
        var urlString = "https://api.teddyhn.com/api/weather"
        if let lat = latitude, let lon = longitude, lat.isFinite, lon.isFinite {
            urlString += "?lat=\(lat)&lon=\(lon)"
        }
        guard let url = URL(string: urlString) else {
            completion(.failure(NSError(domain: "BearyWeather", code: -1, userInfo: nil)))
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 10
        URLSession.shared.dataTask(with: req) { data, response, error in
            func fail(_ err: Error) {
                if !retried {
                    self.fetchLocalWeather(latitude: latitude, longitude: longitude, retried: true, completion: completion)
                } else {
                    completion(.failure(err))
                }
            }
            if let error = error {
                fail(error)
                return
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                fail(NSError(domain: "BearyWeather", code: -2, userInfo: nil))
                return
            }
            let temp: Int?
            if let t = json["temp"] as? Int {
                temp = t
            } else if let t = json["temp"] as? Double {
                temp = Int(t.rounded())
            } else {
                temp = nil
            }
            guard let temp = temp else {
                fail(NSError(domain: "BearyWeather", code: -3, userInfo: nil))
                return
            }
            let code = json["code"] as? Int
            let key = code.flatMap { Self.weatherKey(forWMOCode: $0) }
            completion(.success((weatherKey: key, temperature: temp, city: json["city"] as? String)))
        }.resume()
    }

    /// WMO 天气代码 → beary 天气 key（网页 WX_DEFS 同集 9 种；wind 无对应代码、night
    /// 需昼夜信息而现成接口不回 is_day，故两者只走手动选，不由自动填产生）。
    static func weatherKey(forWMOCode code: Int) -> String? {
        switch code {
        case 0: return "sun"
        case 1, 2: return "cloud"
        case 3: return "cloudy"
        case 45, 48: return "fog"
        case 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82: return "rain"
        case 71, 73, 75, 77, 85, 86: return "snow"
        case 95, 96, 99: return "thunder"
        default: return nil
        }
    }

}

// MARK: - 图片压缩（与网页编辑器同口径：原图最长边 1600px、JPEG .85；缩略图最长边 480px）

enum BearyImagePrep {
    /// 最终像素尺寸：优先读 cgImage（权威），无 cgImage 时按 size × scale 换算。
    /// UIImage.size 是 pt，绝不能直接当像素用——那正是本处旧 bug 的根源。
    private static func pixelSize(of image: UIImage) -> (width: Int, height: Int) {
        if let cg = image.cgImage {
            // cgImage 是原始像素方向：竖拍图的 cgImage 常为横置，
            // 而 size / draw 是方向修正后的。左右向须换位，否则目标框
            // 宽高算反、draw 进去会拉伸变形。
            switch image.imageOrientation {
            case .left, .leftMirrored, .right, .rightMirrored:
                return (cg.height, cg.width)
            default:
                return (cg.width, cg.height)
            }
        }
        let s = image.scale > 0 ? image.scale : 1
        return (max(Int(round(image.size.width * s)), 1), max(Int(round(image.size.height * s)), 1))
    }

    /// 按像素缩放：maxSide 是像素长边。旧实现用 pt 算目标边、又不设
    /// format.scale（默认 = 屏 scale），3× 机上 1600pt 会画成 4800px、
    /// 480pt 缩略图画成 1440px；且输入图 scale ≠ 屏 scale 时还会反向失真
    ///（如 1600pt×3 的图旧实现直接原样返回 4800px）。
    /// 现一律按像素算目标边、取整到整像素、format.scale = 1 渲染，
    /// 返回图的 cgImage 像素即目标像素。resized 只作编码中间态，
    /// 调用方只取 data / w / h，不参与任何布局，故不改布局语义。
    static func resized(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let src = pixelSize(of: image)
        let longest = max(src.width, src.height)
        guard longest > 0, CGFloat(longest) > maxSide else { return image }
        let ratio = maxSide / CGFloat(longest)
        let target = CGSize(width: max(1, round(CGFloat(src.width) * ratio)),
                            height: max(1, round(CGFloat(src.height) * ratio)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
    }

    /// 正方形中心裁剪（像素口径）：边长取方向修正后的像素宽高之小者；
    /// scale = 1 渲染器按像素画，draw 按方向修正后的像素尺寸画，
    /// 取代调用方先 normalize 再按 pt 算裁剪框的旧路子。
    static func squareCropped(_ image: UIImage) -> UIImage? {
        let px = pixelSize(of: image)
        let side = min(px.width, px.height)
        guard side > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(x: CGFloat(-(px.width - side) / 2),
                                   y: CGFloat(-(px.height - side) / 2),
                                   width: CGFloat(px.width),
                                   height: CGFloat(px.height)))
        }
    }

    /// 返回 JPEG data 与最终像素宽高：宽高从最终图的 cgImage 像素读，
    /// 与 JPEG 实际像素一致（旧实现按 pt 换算，上报 1600×1200 时实际是 4800×3600）。
    /// 质量 0.92：仍是压缩图（长边仍压到 1600），但视觉上接近原图。
    static func jpegData(_ image: UIImage, maxSide: CGFloat = 1600, quality: CGFloat = 0.92) -> (data: Data, w: Int, h: Int)? {
        let img = resized(image, maxSide: maxSide)
        guard let data = img.jpegData(compressionQuality: quality) else { return nil }
        let px = pixelSize(of: img)
        return (data, px.width, px.height)
    }

    /// 缩略图：与 jpegData 共用 resized 像素路径，480 即 480px，
    /// 3× 机上不再生成 1440px。
    static func thumbData(_ image: UIImage, maxSide: CGFloat = 480) -> Data? {
        let img = resized(image, maxSide: maxSide)
        return img.jpegData(compressionQuality: 0.8)
    }

    static func dataURL(_ data: Data) -> String {
        return dataURL(data, mimeType: "image/jpeg")
    }

    /// mime 感知版：原图按实测格式发（HEIC 发 data:image/heic;base64,...），
    /// 压缩图仍走默认 image/jpeg。mimeType 由调用方用 mimeType(of:) 认出。
    static func dataURL(_ data: Data, mimeType: String) -> String {
        return "data:" + mimeType + ";base64," + data.base64EncodedString()
    }

    /// 按 magic bytes 认图片格式（与服务端 sniffImageFormat 同口径）：
    /// jpeg / png / webp / heic；认不出返 nil（调用方回落压缩）。
    static func mimeType(of data: Data) -> String? {
        guard data.count >= 12 else { return nil }
        let bytes = [UInt8](data.prefix(12))
        if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF { return "image/jpeg" }
        if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 { return "image/png" }
        if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 { return "image/webp" }
        if bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            let brand = String(bytes: bytes[8...11], encoding: .ascii) ?? ""
            if ["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs"].contains(brand) { return "image/heic" }
        }
        return nil
    }

    /// 原图上传可接受的格式集（与服务端 /beary/api/images/upload 允许集同口径：
    /// jpeg / png / webp / heic；TIFF/DNG 服务端不收、mimeType 也认不出，
    /// 仍走起传时回落压缩。编辑器与发布中心两处起传共用，改一处即同步）。
    static let originalUploadMimeTypes: Set<String> = ["image/jpeg", "image/png", "image/webp", "image/heic"]

    /// 原图像素尺寸（不解码像素，只读图片头；读不到返 nil）。
    static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    /// 原图剥 GPS（只删定位，保留其他元数据；无 GPS 原样返回；剥失败返 nil）。
    /// 口径同 #1426 实况视频（只删位置项、失败绝不发带 GPS 的原始字节）：
    /// 注意：旧实现用 AddImageFromSource 拷源数据、不重编码像素，但它会把源图
    /// 元数据原样合并进来，只删 key 删不掉 GPS（测试实证：剥完 GPS 字典原样还在）；
    /// 新实现改走先解码再 AddImage，只删 GPS 字典，其余元数据原样保留，增益图显式加回去。
    /// 代价是像素重编码（仅有 GPS 的图走这条路，无 GPS 原样返回），质量取 1.0。
    /// HEIC 剥不了 GPS 时返 nil——调用方回落压缩，绝不发带定位的原图。
    static func strippedGPSData(_ data: Data) -> Data? {
        // 实现见 BearyHDRGainMap.stripGPS：旧实现在这里既丢增益图
        // （AddImageFromSource 默认不带它），又没真删掉 GPS；
        // 新实现解码再写盘、增益图显式加回去，其余口径（只删 GPS、无 GPS 原样返回、
        // 剥失败返 nil）一字不动。
        BearyHDRGainMap.stripGPS(data)
    }
}

/// 网页版同款图标入口（一比一图标替换批）。
/// 资产为 Assets.xcassets 内 icon_<名>（网页 beary-* sprite 渲染的黑色描边 PNG，
/// 与 emote/crown 同款 @1x/@2x/@3x 三档）。必须走本函数取图：UIButton.setImage
/// 不缩放图片，原始 72px 图会按 72pt 显示；本函数按目标 pt 尺寸重绘，
/// 等价于旧 SF SymbolConfiguration(pointSize:) 的显示尺寸。
/// 一律 alwaysTemplate + 调用方 tintColor 着色（与旧 SF 行为一致）。
enum BearyIconImages {
    /// 审计-个人页设置：图标绘图结果缓存——旧口径每次调用都在主线程重绘
    /// （UIGraphicsImageRenderer），列表复用/重建时反复烧主线程；现按
    /// name#pointSize 缓存模板图（与卡片层既有 cache 同 key 口径）。
    /// 模板图颜色由使用方 tintColor 定，与深浅 trait 无关，缓存不跨 trait 失真。
    private static let cache = NSCache<NSString, UIImage>()

    static func image(named name: String, pointSize: CGFloat) -> UIImage? {
        let key = "\(name)#\(pointSize)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let base = UIImage(named: name) else { return nil }
        let size = CGSize(width: pointSize, height: pointSize)
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let drawn = renderer.image { _ in base.draw(in: CGRect(origin: .zero, size: size)) }
        let templated = drawn.withRenderingMode(.alwaysTemplate)
        cache.setObject(templated, forKey: key)
        return templated
    }
}
/// 关注钮四态共享配置（个人页＋搜索行共用；可复用资源第十七批第 4 项）。
/// 标题与无障碍名两处逐字一致，单源；图标因版式不同各留一 mapping——
/// 个人页 17pt 大钮：已关注 icon_user_check、互关 icon_users（双人）；
/// 搜索 13pt 行钮：已关注无图、互关 icon_user_check。只收重复，不改任一处视觉。
/// 骨架／失败「重试」／占位／切换动效／拒绝震动各留调用方自己的，本入口不管。
enum BearyFollowButton {

    /// 四态渲染配置：图标名（nil = 无图）、标题、无障碍名。
    struct Config {
        let imageName: String?
        let title: String
        let accessibilityLabel: String
    }

    /// 图标版式：点号作参数（个人页 17、搜索 13），图标 mapping 随版式走。
    enum IconStyle {
        case profile
        case search
    }

    /// 四态标题与无障碍名（两处逐字一致的单源表）。
    private static let sharedTexts: [BearyFollowState: (title: String, accessibilityLabel: String)] = [
        .none: (NSLocalizedString("follow.button.follow", comment: ""), NSLocalizedString("follow.button.follow", comment: "")),
        .following: (NSLocalizedString("follow.button.following", comment: ""), NSLocalizedString("follow.button.following.accessibility", comment: "")),
        .followedBy: (NSLocalizedString("follow.button.followedBy", comment: ""), NSLocalizedString("follow.button.followedBy", comment: "")),
        .mutual: (NSLocalizedString("follow.button.mutual", comment: ""), NSLocalizedString("follow.button.mutual.accessibility", comment: "")),
    ]

    /// 四态配置（标题／无障碍名走共享表，图标按版式取）。
    static func config(for state: BearyFollowState, iconStyle: IconStyle) -> Config {
        let texts = sharedTexts[state] ?? (NSLocalizedString("follow.button.follow", comment: ""), NSLocalizedString("follow.button.follow", comment: ""))
        return Config(imageName: imageName(for: state, iconStyle: iconStyle),
                      title: texts.title, accessibilityLabel: texts.accessibilityLabel)
    }

    /// 各版式图标 mapping（只此两处有别：已关注与互关的图标不同）。
    static func imageName(for state: BearyFollowState, iconStyle: IconStyle) -> String? {
        switch iconStyle {
        case .profile:
            switch state {
            case .none, .followedBy: return "icon_user_plus"
            case .following: return "icon_user_check"
            case .mutual: return "icon_users"
            }
        case .search:
            switch state {
            case .none, .followedBy: return "icon_user_plus"
            case .following: return nil
            case .mutual: return "icon_user_check"
            }
        }
    }

    /// 开发者模式关注态速切（仅内存，只改渲染）：0 未关注／1 已关注／2 被关注／3 互关；
    /// 无覆盖返回 nil，调用方走自己的主线态。
    static func devOverrideState() -> BearyFollowState? {
        switch BearyDevPreviewState.followStateOverride {
        case 0: return .none
        case 1: return .following
        case 2: return .followedBy
        case 3: return .mutual
        default: return nil
        }
    }

    /// 四态定宽：遍历四态（图标宽＋标题宽＋内外边距）取最大再 ceil。
    /// 与两处旧口径逐项同值：图标由 BearyIconImages 按点号重绘为整数宽，标题宽逐项 ceil、
    /// 内外边距与标题间隙均为整数，故 ceil(总和) 与旧口径（个人页 ceil 总和／搜索逐项 ceil）
    /// 算出的约束值一致；extraTitles 供搜索把失败态「重试」同钉宽度。
    static func fixedWidth(for button: UIButton, font: UIFont, pointSize: CGFloat,
                           iconStyle: IconStyle, extraTitles: [String] = []) -> CGFloat {
        var maxWidth: CGFloat = 0
        for state in [BearyFollowState.none, .following, .followedBy, .mutual] {
            let config = config(for: state, iconStyle: iconStyle)
            maxWidth = max(maxWidth, width(for: button, font: font, pointSize: pointSize,
                                           imageName: config.imageName, title: config.title))
        }
        for title in extraTitles {
            maxWidth = max(maxWidth, width(for: button, font: font, pointSize: pointSize,
                                           imageName: nil, title: title))
        }
        return ceil(maxWidth)
    }

    private static func width(for button: UIButton, font: UIFont, pointSize: CGFloat,
                              imageName: String?, title: String) -> CGFloat {
        var width = button.contentEdgeInsets.left + button.contentEdgeInsets.right
        if let name = imageName, let image = BearyIconImages.image(named: name, pointSize: pointSize) {
            width += image.size.width + button.titleEdgeInsets.left
        }
        width += ceil((title as NSString).size(withAttributes: [.font: font]).width)
        return width
    }
}


/// 图标 image view 工厂（可复用扫查第九遍第 4 条）：小图标 UIImageView 的懒构造
/// 五件套——关 autoresizing＋配图＋灰 tint＋scaleAspectFit，10 处共用。
/// 尺寸由各处约束定，不在构造内；配图各处自己传（无图时不传，之后再配）；
/// 初始隐藏的 3 处（详情／卡片天气、引用失效态）传 isHidden: true。
enum BearyIconImageView {
    static func make(image: UIImage? = nil, isHidden: Bool = false) -> UIImageView {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.image = image
        v.tintColor = BearyColors.gray
        v.contentMode = .scaleAspectFit
        v.isHidden = isHidden
        return v
    }
}

/// 下拉刷新官方图标视图：icon_refresh 32pt（BearyIconImages 模板渲染＋灰 tint，
/// 深浅随 BearyColors.gray 自动切换，无需深色变体）。
/// 只走 transform／layer 旋转动画，不动布局、不改刷新阈值与手势语义：
/// 下拉跟随旋转 progress 0...1 → 0...2π，刷新中连续旋转，结束复位。
final class BearyRefreshIconView: UIImageView {

    /// 渲染点尺寸，默认 32（下拉刷新与各页转圈同款）；BearyStateView 内 20×20
    /// 显示框传 20，避免 32pt 图塞进 20 框再缩（126 审计 C-8）。
    init(pointSize: CGFloat = 32) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        image = BearyIconImages.image(named: "icon_refresh", pointSize: pointSize)
        tintColor = BearyColors.gray
        contentMode = .scaleAspectFit
        isUserInteractionEnabled = false
        alpha = 0
        // 审计 15 项第 13 项：响应减动效设置变化，在转的动画要能停掉。
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        // 2026-11-05 转圈恢复：回前台时重加旋转动画（系统切后台会剥掉图层
        // 动画，spinning 仍为真时不补就会一直静态亮着）。
        NotificationCenter.default.addObserver(self, selector: #selector(foregroundResume), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(foregroundResume), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var spinning = false

    /// 下拉跟随：刷新中调用无效（连续旋转动画接管）。
    /// 审计 15 项第 13 项：减动效时不改旋转角，只保留显隐反馈。
    func setPullProgress(_ progress: CGFloat) {
        guard !spinning else { return }
        let p = min(1, max(0, progress))
        alpha = p
        transform = UIAccessibility.isReduceMotionEnabled ? .identity : CGAffineTransform(rotationAngle: p * 2 * .pi)
    }

    func startSpinning() {
        // 2026-11-05 转圈恢复：去掉“已在转就直接返回”的短路——动画丢了
        // （上屏前起转、切后台被剥）之后再调 startSpinning 也会被 guard 吞掉，
        // 图标永久静态。改成先清掉旧动画再重加（与 BearyIconMotion.startSpin
        // 同口径）；重复调 startSpinning 只会替换同 key 动画，不叠加。
        spinning = true
        isHidden = false
        alpha = 1
        transform = .identity
        layer.removeAnimation(forKey: "refresh-spin")
        // 审计 15 项第 13 项：减动效时只显静态图标，不加无限旋转
        //（与 BearyWebRingSpinnerView 的减动效处理同口径）。
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        addSpinAnimation()
    }

    /// 进窗口时若仍在转态，重加旋转动画：viewDidLoad 同步链路里起转时
    /// 视图还没进窗口，动画加不上且 spinning 已真，后续 startSpinning
    /// 也补不上；进窗口即补（灯箱页同款修法，全仓统一到类内部）。
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, spinning, !UIAccessibility.isReduceMotionEnabled else { return }
        layer.removeAnimation(forKey: "refresh-spin")
        addSpinAnimation()
    }

    /// 回前台时若仍在转态，重加旋转动画（与 didMoveToWindow 同理，
    /// 切后台/拉通知中心回来时系统会剥掉图层动画）。
    @objc private func foregroundResume() {
        guard spinning, !UIAccessibility.isReduceMotionEnabled else { return }
        layer.removeAnimation(forKey: "refresh-spin")
        addSpinAnimation()
    }

    /// 减动效开关变化：开→停掉在转的动画（静态图标仍可见）；
    /// 关→若仍在刷新中，恢复旋转动画。
    @objc private func reduceMotionChanged() {
        guard spinning else { return }
        if UIAccessibility.isReduceMotionEnabled {
            layer.removeAnimation(forKey: "refresh-spin")
            transform = .identity
            alpha = 1
        } else {
            addSpinAnimation()
        }
    }

    /// 与 BearyIconMotion.startSpin 同款本体：复用同一份旋转动画（通用档 1.0s），
    /// 不再各写一份 CABasicAnimation。
    private func addSpinAnimation() {
        BearyIconMotion.startSpin(on: self, duration: BearyIconMotion.spinDuration, key: "refresh-spin")
    }

    func stopSpinning() {
        spinning = false
        layer.removeAnimation(forKey: "refresh-spin")
        transform = .identity
        alpha = 0
    }
}

// MARK: - 自定义下拉刷新接线共享件
//
// 四页 begin／endCustomPullRefresh（Feed／Notifications／Profile／Timeline）的
// 同形骨架抽到一处：旗、开始时间、进场／收回动画、8pt 下拉位判定、指示器转圈。
// 各页自己的东西不进来，由调用方按调用传入：
//   - 基线算法（Feed feedPullBaselineTop／Profile profilePullBaselineTop／
//     Timeline 安全区顶＋60／Notifications 0）与底 inset（只 Timeline 有 90）
//   - 刷新调用（refreshAllInternal／loadFirstPage／loadProfile＋loadTab／reloadTimeline）
//   - 5 秒节流的有无（Feed／Timeline 有，Notifications／Profile 无）
//   - 收尾动作（Profile 的 resetCoverStretch／resumeCoverGyroAfterRefreshIfSettled）
// 手感数值一律不动：指示高 116、阻尼 0.48、拉入 84、下拉位容差 8pt、
// 进场／收回走 BearyMotion.screen（Profile 走 BearyMotion.normal）。
// 消息页不在内：下拉头在 Notifications／DMConversations 子页里。
@MainActor
final class CustomPullRefreshController {

    /// 收回时刷新旗的释放口径——四页原来就不一致，各留自己的：
    ///   - releaseImmediately（Profile）：end 一进就清旗，end 旗只做同步重入守卫；
    ///   - holdThroughRetract（Feed／Timeline／Notifications）：收回动画全程仍持刷新旗，
    ///     Feed 原为 releaseImmediately，主线后改为全程持旗（与 Timeline／Notifications 同款），故随之改档。
    ///     跟随侧不中途重写 pullView.frame，动画播完才清旗。
    enum EndBehavior {
        case releaseImmediately
        case holdThroughRetract
    }

    /// 基线：下拉头的复位内边距。top 为顶基线；bottom 只 Timeline 有
    /// （90＋安全区底），其余页不碰底 inset，传 nil。
    struct Baseline {
        var top: CGFloat
        var bottom: CGFloat?

        init(top: CGFloat, bottom: CGFloat? = nil) {
            self.top = top
            self.bottom = bottom
        }
    }

    /// 进场／收回动画档：screen 0.38s easeOut＋beginFromCurrentState
    /// （Feed／Timeline／Notifications），normal 0.26s 默认曲线（Profile）。
    struct Animation {
        var duration: TimeInterval
        var options: UIView.AnimationOptions

        static let screen = Animation(duration: BearyMotion.screen, options: [.curveEaseOut, .beginFromCurrentState])
        static let normal = Animation(duration: BearyMotion.normal, options: [])
    }

    /// 下拉头拉入高度（指示固定 84 高）与平时藏起高度（固定 116 高）。
    private static let pullInHeight: CGFloat = 84
    private static let hiddenHeight: CGFloat = 116
    /// 仍在下拉位的容差：offset 在 -(基线＋84) 上方 8pt 内算仍在下拉位。
    private static let pullPositionTolerance: CGFloat = 8

    private let endBehavior: EndBehavior
    /// 进行中标志：各页原 isCustomPullRefreshing，调用方以计算属性转发。
    private(set) var isRefreshing = false
    /// 本次下拉开始时间：四页原 customPullStartTime，只写不读，留作诊断。
    private(set) var startTime: Date?
    /// 收回在途旗：各页原 customPullEndScheduled／customPullEndInFlight。
    private var endInFlight = false

    init(endBehavior: EndBehavior) {
        self.endBehavior = endBehavior
    }

    /// 进入：旗＋开始时间＋转圈 → 掐断惯性（可选）→ 拉入动画 → onBegin（节流判断与刷新调用）。
    /// 调用方先做自己的额外守卫（如 Timeline 的 timelineState、Notifications 的 isLoadingFirstPage）。
    /// 已在刷新中时直接返回 false，不重复拉入、不重复发刷新。
    @discardableResult
    func begin(scrollView: UIScrollView, pullView: UIView, icon: BearyRefreshIconView,
               baseline: Baseline, killInertia: Bool, animation: Animation,
               onBegin: () -> Void) -> Bool {
        guard !isRefreshing else { return false }
        isRefreshing = true
        startTime = Date()
        icon.startSpinning()
        if killInertia {
            // 回程一次到位：先掐断松手后的表减速/回弹（位置不动、仅停掉动量）。
            // 否则表自带物理动画会与下面 easing 动画双路驱动 contentOffset：
            // 先随惯性多下一截、再被拉回 84 位，即“先下降一点再回去”；
            // 旧 0.32s 默认 easeInOut 零初速起手、与手指甩速脱节，手感发轻。
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        }
        let pullIn = {
            scrollView.contentInset.top = baseline.top + Self.pullInHeight
            if let bottom = baseline.bottom {
                scrollView.contentInset.bottom = bottom
            }
            scrollView.scrollIndicatorInsets.top = baseline.top + Self.pullInHeight
            if let bottom = baseline.bottom {
                scrollView.scrollIndicatorInsets.bottom = bottom
            }
            scrollView.contentOffset = CGPoint(x: 0, y: -(baseline.top + Self.pullInHeight))
            pullView.frame = CGRect(x: 0, y: -Self.pullInHeight, width: scrollView.bounds.width, height: Self.pullInHeight)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullIn()
        } else {
            UIView.animate(withDuration: animation.duration, delay: 0, options: animation.options, animations: pullIn)
        }
        onBegin()
        return true
    }

    /// 结束：只收指示器——若刷新在途用户已滑到深处（或仍按住拖动），
    /// 不再把 contentOffset 拽回 -基线顶部，只复位内边距、藏指示头，留在原位置；
    /// 仍停在下拉位的才按旧口径回到 -基线（指示区须收掉）。
    /// 下拉位 = -(基线＋84)；8pt 容差内算仍在下拉位。
    /// 未在刷新或收回已在途时直接返回。onEndCompleted 在停圈后跑（Profile 的封面复位）。
    func end(scrollView: UIScrollView, pullView: UIView, icon: BearyRefreshIconView,
             baseline: Baseline, animation: Animation,
             onEndCompleted: (() -> Void)? = nil) {
        guard isRefreshing, !endInFlight else { return }
        switch endBehavior {
        case .releaseImmediately:
            endInFlight = true
            isRefreshing = false
            endInFlight = false
        case .holdThroughRetract:
            endInFlight = true
        }
        // 下拉位 = -(基线＋84)（见 begin）；8pt 容差内算仍在下拉位。
        let stillAtPullPosition = !scrollView.isDragging
            && scrollView.contentOffset.y <= -(baseline.top + Self.pullInHeight) + Self.pullPositionTolerance
        // 动量截断（进入侧同款）：只在仍停在下拉位时——此时收回动画要接管
        // offset；松手后的表减速若还在跑，会与收回 easing 双路驱动
        // contentOffset，图标先往下掉一下再上去；先掐断再播动画。
        // 用户已滑走时 offset 不参与收回动画，不碰他的滚动。
        if stillAtPullPosition {
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        }
        let pullOut = {
            scrollView.contentInset.top = baseline.top
            if let bottom = baseline.bottom {
                scrollView.contentInset.bottom = bottom
            }
            scrollView.scrollIndicatorInsets.top = baseline.top
            if let bottom = baseline.bottom {
                scrollView.scrollIndicatorInsets.bottom = bottom
            }
            if stillAtPullPosition {
                scrollView.contentOffset = CGPoint(x: 0, y: -baseline.top)
            }
            pullView.frame = CGRect(x: 0, y: -Self.hiddenHeight, width: scrollView.bounds.width, height: Self.hiddenHeight)
        }
        switch endBehavior {
        case .releaseImmediately:
            if UIAccessibility.isReduceMotionEnabled {
                pullOut()
                icon.stopSpinning()
                onEndCompleted?()
            } else {
                UIView.animate(withDuration: animation.duration, delay: 0, options: animation.options, animations: pullOut, completion: { _ in
                    icon.stopSpinning()
                    onEndCompleted?()
                })
            }
        case .holdThroughRetract:
            if UIAccessibility.isReduceMotionEnabled {
                pullOut()
                isRefreshing = false
                endInFlight = false
                icon.stopSpinning()
                onEndCompleted?()
            } else {
                UIView.animate(withDuration: animation.duration, delay: 0, options: animation.options, animations: pullOut, completion: { _ in
                    self.isRefreshing = false
                    self.endInFlight = false
                    icon.stopSpinning()
                    onEndCompleted?()
                })
            }
        }
    }
}

// MARK: - NB 动态图标（网页 beary.html:1340 的 NB 定义 + :75-:99 关键帧口径）
//
// 48 盒、描边 2.2、圆头圆角；路径坐标均为 48 盒单位，buildLayers 时等比缩放到框宽。
// 注意网页实际渲染口径：mail 是循环动画（nb-fly + nb-spd）；pencil 是 nb-once
// （播一次后回到完成态——动画无 fill，结束后回到基础样式即画完的图）；
// heart/bookmark 在空态里是 nb-static（animation:none、填充与涟漪隐藏），
// 故此处 heart/bookmark 只画官方轮廓线、不播动画——“动态版”指 NB 资产家族，
// 空态渲染本身就是静态的；减动效 fallback 与常态相同。
// 圆弧统一走 appendArcSweep1（sweep=1，即屏幕顺时针），圆心由弦长精确反推，
// 避免手写圆心引入的端点误差。

private enum BearyNBPath {
    /// 追加一段 sweep=1 的圆弧（from→to，半径 radius），拆成 ≤90° 的三次贝塞尔。
    /// 调用方须已把路径当前点移到 from（与 from 的浮点误差在亚像素级，不可见）。
    static func appendArcSweep1(to path: UIBezierPath, from: CGPoint, to: CGPoint, radius: CGFloat) {
        let dx = Double(to.x - from.x)
        let dy = Double(to.y - from.y)
        let chord = hypot(dx, dy)
        guard chord > 0, chord <= 2 * Double(radius) else {
            path.addLine(to: to)
            return
        }
        let ux = dx / chord
        let uy = dy / chord
        let h = sqrt(max(0, Double(radius) * Double(radius) - (chord / 2) * (chord / 2)))
        // sweep=1 时圆心在弦方向 (-uy, ux) 一侧（经 pencil 两角与 heart 两瓣验算）。
        let cx = (Double(from.x) + Double(to.x)) / 2 + h * (-uy)
        let cy = (Double(from.y) + Double(to.y)) / 2 + h * ux
        let a0 = atan2(Double(from.y) - cy, Double(from.x) - cx)
        var a1 = atan2(Double(to.y) - cy, Double(to.x) - cx)
        while a1 <= a0 { a1 += 2 * Double.pi }
        var a = a0
        while a < a1 - 1e-6 {
            let step = min(Double.pi / 2, a1 - a)
            let b = a + step
            let k = 4.0 / 3.0 * tan(step / 4.0)
            let r = Double(radius)
            let p0 = CGPoint(x: CGFloat(cx + r * cos(a)), y: CGFloat(cy + r * sin(a)))
            let p3 = CGPoint(x: CGFloat(cx + r * cos(b)), y: CGFloat(cy + r * sin(b)))
            let c1 = CGPoint(x: CGFloat(Double(p0.x) + k * r * (-sin(a))), y: CGFloat(Double(p0.y) + k * r * cos(a)))
            let c2 = CGPoint(x: CGFloat(Double(p3.x) - k * r * (-sin(b))), y: CGFloat(Double(p3.y) - k * r * cos(b)))
            path.addCurve(to: p3, controlPoint1: c1, controlPoint2: c2)
            a = b
        }
    }
}

/// NB.mail：循环信封（nb-fly 2.2s + nb-spd 1.1s，sp2 延迟 0.4s）。
/// 信封描边走 envelopeColor（消息空态灰、信件框墨），速度线恒橙。
/// 减动效：信封静止、速度线可见（完成态）。
final class BearyMailView: UIView {
    var envelopeColor: UIColor = BearyColors.gray {
        didSet { updateStrokeColors() }
    }

    private let envelopeLayer = CALayer()
    private var envelopeBodyLayer: CAShapeLayer?
    private var speedLayers: [CAShapeLayer] = []
    private var builtSize: CGSize = .zero
    private var animating = false
    /// A10：减动效开关变化的订阅 token（矩阵部分 SceneDelegate.reduceMotionObserver 同口径）。
    private var reduceMotionObserver: NSObjectProtocol?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isAccessibilityElement = false
        backgroundColor = .clear
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.size != builtSize else { return }
        builtSize = bounds.size
        buildLayers()
        if animating {
            start()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateStrokeColors()
    }

    private func updateStrokeColors() {
        envelopeBodyLayer?.strokeColor = envelopeColor.resolvedColor(with: traitCollection).cgColor
    }

    private func buildLayers() {
        envelopeLayer.removeFromSuperlayer()
        envelopeLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        for layer in speedLayers {
            layer.removeFromSuperlayer()
        }
        speedLayers = []
        envelopeBodyLayer = nil
        let scale = bounds.width / 48
        let lineWidth = 2.2 * scale

        envelopeLayer.bounds = bounds
        envelopeLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        envelopeLayer.position = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        layer.addSublayer(envelopeLayer)

        // 信封：圆角矩形 (7,14)-(37,32) + 翻盖折线（NB.mail 的 ev 组）。
        let bodyPath = UIBezierPath(roundedRect: CGRect(x: 7, y: 14, width: 30, height: 18), cornerRadius: 2)
        bodyPath.move(to: CGPoint(x: 7.5, y: 16))
        bodyPath.addLine(to: CGPoint(x: 22, y: 26))
        bodyPath.addLine(to: CGPoint(x: 36.5, y: 16))
        bodyPath.apply(CGAffineTransform(scaleX: scale, y: scale))
        let bodyLayer = CAShapeLayer()
        bodyLayer.frame = bounds
        bodyLayer.path = bodyPath.cgPath
        bodyLayer.fillColor = UIColor.clear.cgColor
        bodyLayer.strokeColor = envelopeColor.resolvedColor(with: traitCollection).cgColor
        bodyLayer.lineWidth = lineWidth
        bodyLayer.lineCap = .round
        bodyLayer.lineJoin = .round
        envelopeLayer.addSublayer(bodyLayer)
        envelopeBodyLayer = bodyLayer

        // 速度线 sp1/sp2（NB.mail，恒橙）。
        let speedPaths: [UIBezierPath] = {
            let sp1 = UIBezierPath()
            sp1.move(to: CGPoint(x: 3, y: 20))
            sp1.addLine(to: CGPoint(x: 2.99, y: 20))
            sp1.move(to: CGPoint(x: 1, y: 27))
            sp1.addLine(to: CGPoint(x: 4, y: 27))
            let sp2 = UIBezierPath()
            sp2.move(to: CGPoint(x: 2, y: 33))
            sp2.addLine(to: CGPoint(x: 6, y: 33))
            return [sp1, sp2]
        }()
        for speedPath in speedPaths {
            speedPath.apply(CGAffineTransform(scaleX: scale, y: scale))
            let speedLayer = CAShapeLayer()
            speedLayer.frame = bounds
            speedLayer.path = speedPath.cgPath
            speedLayer.fillColor = UIColor.clear.cgColor
            speedLayer.strokeColor = BearyColors.orange.cgColor
            speedLayer.lineWidth = lineWidth
            speedLayer.lineCap = .round
            speedLayer.lineJoin = .round
            speedLayer.opacity = 0
            layer.addSublayer(speedLayer)
            speedLayers.append(speedLayer)
        }
    }

    /// 开始循环动画；减动效时只留静态信封 + 可见速度线。
    func start() {
        animating = true
        installReduceMotionObserver()
        guard bounds.width > 0 else { return }
        if builtSize != bounds.size {
            buildLayers()
            builtSize = bounds.size
        }
        let scale = bounds.width / 48
        envelopeLayer.removeAllAnimations()
        for speedLayer in speedLayers {
            speedLayer.removeAllAnimations()
        }
        if UIAccessibility.isReduceMotionEnabled {
            for speedLayer in speedLayers {
                speedLayer.opacity = 1
            }
            return
        }
        let bob = CAKeyframeAnimation(keyPath: "transform.translation")
        bob.values = [
            NSValue(cgSize: CGSize(width: 0, height: 2 * scale)),
            NSValue(cgSize: CGSize(width: 7 * scale, height: -3 * scale)),
            NSValue(cgSize: CGSize(width: 0, height: 2 * scale)),
        ]
        bob.keyTimes = [0, 0.5, 1]
        bob.duration = 2.2
        bob.repeatCount = .infinity
        envelopeLayer.add(bob, forKey: "bearyMailBob")
        let tilt = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        tilt.values = [-3 * CGFloat.pi / 180, 2 * CGFloat.pi / 180, -3 * CGFloat.pi / 180]
        tilt.keyTimes = [0, 0.5, 1]
        tilt.duration = 2.2
        tilt.repeatCount = .infinity
        envelopeLayer.add(tilt, forKey: "bearyMailTilt")
        for (index, speedLayer) in speedLayers.enumerated() {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 0]
            fade.keyTimes = [0, 0.4, 1]
            fade.duration = 1.1
            fade.beginTime = CACurrentMediaTime() + Double(index) * 0.4
            fade.repeatCount = .infinity
            speedLayer.add(fade, forKey: "bearyMailSpdFade")
            let slide = CAKeyframeAnimation(keyPath: "transform.translation.x")
            slide.values = [4 * scale, -5 * scale]
            slide.keyTimes = [0, 1]
            slide.duration = 1.1
            slide.beginTime = CACurrentMediaTime() + Double(index) * 0.4
            slide.repeatCount = .infinity
            speedLayer.add(slide, forKey: "bearyMailSpdSlide")
        }
    }

    deinit {
        if let observer = reduceMotionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// A10：订阅减动效开关变化（矩阵部分同口径）：开启停循环（信封回正、
    /// 速度线留可见静态态，与 start() 的减动效分支一致）；关闭且仍在播
    /// （animating）时重启动循环；已 stop 的不自动恢复。
    private func installReduceMotionObserver() {
        guard reduceMotionObserver == nil else { return }
        reduceMotionObserver = NotificationCenter.default.addObserver(forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.animating else { return }
            if UIAccessibility.isReduceMotionEnabled {
                self.envelopeLayer.removeAllAnimations()
                for speedLayer in self.speedLayers {
                    speedLayer.removeAllAnimations()
                    speedLayer.opacity = 1
                }
            } else {
                self.start()
            }
        }
    }

    /// 停动画：信封回正、速度线隐藏。
    func stop() {
        animating = false
        envelopeLayer.removeAllAnimations()
        for speedLayer in speedLayers {
            speedLayer.removeAllAnimations()
            speedLayer.opacity = 0
        }
    }
}

/// NB.pencil：nb-once 一次性描画（波浪线画出 + 铅笔右滑淡出，结束后回到完成态）。
/// 波浪线恒橙，铅笔描边走 strokeColor。减动效：直接显示完成态。
final class BearyPencilView: UIView {
    var strokeColor: UIColor = BearyColors.gray {
        didSet { updateStrokeColors() }
    }

    private let pencilLayer = CALayer()
    private var wavyLayer: CAShapeLayer?
    private var pencilBodyLayer: CAShapeLayer?
    private var builtSize: CGSize = .zero
    private var animating = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isAccessibilityElement = false
        backgroundColor = .clear
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.size != builtSize else { return }
        builtSize = bounds.size
        buildLayers()
        if animating {
            start()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateStrokeColors()
    }

    private func updateStrokeColors() {
        pencilBodyLayer?.strokeColor = strokeColor.resolvedColor(with: traitCollection).cgColor
    }

    private func buildLayers() {
        pencilLayer.removeFromSuperlayer()
        pencilLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        wavyLayer?.removeFromSuperlayer()
        wavyLayer = nil
        pencilBodyLayer = nil
        let scale = bounds.width / 48
        let lineWidth = 2.2 * scale

        pencilLayer.bounds = bounds
        pencilLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        pencilLayer.position = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        layer.addSublayer(pencilLayer)

        // 波浪线 wl：三段 smooth cubic（NB.pencil 原值，pathLength=1 语义即 strokeEnd）。
        let wavyPath = UIBezierPath()
        wavyPath.move(to: CGPoint(x: 8, y: 43))
        wavyPath.addCurve(to: CGPoint(x: 18, y: 42), controlPoint1: CGPoint(x: 12, y: 39), controlPoint2: CGPoint(x: 14, y: 46))
        wavyPath.addCurve(to: CGPoint(x: 28, y: 41), controlPoint1: CGPoint(x: 22, y: 38), controlPoint2: CGPoint(x: 24, y: 45))
        wavyPath.addCurve(to: CGPoint(x: 37, y: 40), controlPoint1: CGPoint(x: 32, y: 37), controlPoint2: CGPoint(x: 33, y: 43))
        wavyPath.apply(CGAffineTransform(scaleX: scale, y: scale))
        let wavy = CAShapeLayer()
        wavy.frame = bounds
        wavy.path = wavyPath.cgPath
        wavy.fillColor = UIColor.clear.cgColor
        wavy.strokeColor = BearyColors.orange.cgColor
        wavy.lineWidth = lineWidth
        wavy.lineCap = .round
        wavy.lineJoin = .round
        wavy.strokeEnd = 1
        layer.addSublayer(wavy)
        wavyLayer = wavy

        // 铅笔体 pn：两段 r=3 圆角走 appendArcSweep1 精确圆弧（其余为原值直线）。
        let bodyPath = UIBezierPath()
        bodyPath.move(to: CGPoint(x: 8, y: 42))
        bodyPath.addLine(to: CGPoint(x: 10, y: 35))
        bodyPath.addLine(to: CGPoint(x: 28, y: 17))
        BearyNBPath.appendArcSweep1(to: bodyPath, from: CGPoint(x: 28, y: 17), to: CGPoint(x: 32.2, y: 17), radius: 3)
        bodyPath.addLine(to: CGPoint(x: 34, y: 18.8))
        BearyNBPath.appendArcSweep1(to: bodyPath, from: CGPoint(x: 34, y: 18.8), to: CGPoint(x: 34, y: 23), radius: 3)
        bodyPath.addLine(to: CGPoint(x: 16, y: 41))
        bodyPath.close()
        bodyPath.move(to: CGPoint(x: 25, y: 20))
        bodyPath.addLine(to: CGPoint(x: 31, y: 26))
        bodyPath.apply(CGAffineTransform(scaleX: scale, y: scale))
        let body = CAShapeLayer()
        body.frame = bounds
        body.path = bodyPath.cgPath
        body.fillColor = UIColor.clear.cgColor
        body.strokeColor = strokeColor.resolvedColor(with: traitCollection).cgColor
        body.lineWidth = lineWidth
        body.lineCap = .round
        body.lineJoin = .round
        pencilLayer.addSublayer(body)
        pencilBodyLayer = body
    }

    /// 播一次（nb-once）：动画无 fill，结束后自动回到完成态（线画完、铅笔归位）。
    /// 减动效：直接显示完成态。重复调用即重播（Feed 空态每次重新出现时与网页同款重播）。
    func start() {
        animating = true
        guard bounds.width > 0 else { return }
        if builtSize != bounds.size {
            buildLayers()
            builtSize = bounds.size
        }
        guard let wavy = wavyLayer else { return }
        wavy.removeAllAnimations()
        pencilLayer.removeAllAnimations()
        wavy.strokeEnd = 1
        pencilLayer.transform = CATransform3DIdentity
        pencilLayer.opacity = 1
        if UIAccessibility.isReduceMotionEnabled {
            return
        }
        let draw = CAKeyframeAnimation(keyPath: "strokeEnd")
        draw.values = [0, 1, 1]
        draw.keyTimes = [0, 0.65, 1]
        draw.duration = 3.2
        wavy.add(draw, forKey: "bearyPencilDraw")
        let wavyFade = CAKeyframeAnimation(keyPath: "opacity")
        wavyFade.values = [1, 1, 1, 0]
        wavyFade.keyTimes = [0, 0.65, 0.88, 1]
        wavyFade.duration = 3.2
        wavy.add(wavyFade, forKey: "bearyPencilWavyFade")
        let scale = bounds.width / 48
        let slide = CAKeyframeAnimation(keyPath: "transform.translation.x")
        slide.values = [0, 30 * scale, 31 * scale, 31 * scale]
        slide.keyTimes = [0, 0.65, 0.8, 1]
        slide.duration = 3.2
        pencilLayer.add(slide, forKey: "bearyPencilSlide")
        let tilt = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        tilt.values = [0, -3 * CGFloat.pi / 180, -3 * CGFloat.pi / 180, -3 * CGFloat.pi / 180]
        tilt.keyTimes = [0, 0.65, 0.8, 1]
        tilt.duration = 3.2
        pencilLayer.add(tilt, forKey: "bearyPencilTilt")
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 1, 0]
        fade.keyTimes = [0, 0.65, 0.8, 1]
        fade.duration = 3.2
        pencilLayer.add(fade, forKey: "bearyPencilFade")
    }
}

/// NB.heart 空态口径（nb-static）：官方 icon_heart 资产，灰色描边、无填充、无动画。
/// 字形框取框宽 0.6（旧手绘路径字形约占框 0.6），居中显示，空态视觉不变。
/// tintColor 用动态 UIColor，深浅切换由系统自动重解，无需 traitCollectionDidChange。
final class BearyHeartView: UIView {
    var strokeColor: UIColor = BearyColors.gray {
        didSet { iconView.tintColor = strokeColor }
    }

    private let iconView = UIImageView()
    private var builtSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        backgroundColor = .clear
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = strokeColor
        addSubview(iconView)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isAccessibilityElement = false
        backgroundColor = .clear
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = strokeColor
        addSubview(iconView)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.size != builtSize else { return }
        builtSize = bounds.size
        let side = bounds.width * 0.6
        iconView.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        iconView.image = BearyIconImages.image(named: "icon_heart", pointSize: side)
    }
}

/// NB.bookmark 空态口径（nb-static）：官方 icon_bookmark 资产，灰色描边、无填充、无动画。
/// 字形框取框宽 0.6（旧手绘路径字形约占框 0.6），居中显示，空态视觉不变。
/// tintColor 用动态 UIColor，深浅切换由系统自动重解，无需 traitCollectionDidChange。
final class BearyBookmarkView: UIView {
    var strokeColor: UIColor = BearyColors.gray {
        didSet { iconView.tintColor = strokeColor }
    }

    private let iconView = UIImageView()
    private var builtSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        backgroundColor = .clear
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = strokeColor
        addSubview(iconView)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isAccessibilityElement = false
        backgroundColor = .clear
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = strokeColor
        addSubview(iconView)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.size != builtSize else { return }
        builtSize = bounds.size
        let side = bounds.width * 0.6
        iconView.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        iconView.image = BearyIconImages.image(named: "icon_bookmark", pointSize: side)
    }
}

// MARK: - 震动三件套（Li 2026-10-26 批准，只做点赞/发布成功/拒绝三处）
// UIKit 原生即跟随系统触感设置，不另设 App 内开关；不拿减动效门控（两者不是一回事）。
enum BearyHaptics {
    /// 审计动效组：生成器缓存复用——prepare() 只对同一实例有效，现建现扔
    /// 的旧写法使 prepare 永远落空（全仓 prepare() 为 0 处即源于此）。
    /// 全部调用方均为主线程 UI 调用，不另加锁。
    private static var lightGenerator: UIImpactFeedbackGenerator?
    private static var notificationGenerator: UINotificationFeedbackGenerator?
    private static func light() -> UIImpactFeedbackGenerator {
        if lightGenerator == nil { lightGenerator = UIImpactFeedbackGenerator(style: .light) }
        return lightGenerator!
    }
    private static func notification() -> UINotificationFeedbackGenerator {
        if notificationGenerator == nil { notificationGenerator = UINotificationFeedbackGenerator() }
        return notificationGenerator!
    }
    /// 高频触发点按下时调用：点赞确认、投票确认的轻震低延迟。
    static func prepareLike() { light().prepare() }
    /// 投票按下时调用：轻震与失败 warning 均先 prepare。
    static func prepareVote() { light().prepare(); notification().prepare() }
    /// 点赞 tap 瞬间（配描边先行画出的那一刻）；失败回滚时不调用。
    static func likeTap() {
        light().impactOccurred()
    }
    /// 通用按压轻震（80 包 W6 全量推广）：与点赞 tap 同款 .light，不自创档位；
    /// 不拿减动效门控（见本 enum 头注释：震动与减动效不是一回事）。
    static func press() {
        light().impactOccurred()
    }
    /// 发布成功：服务端确认、成功反馈出现时。
    /// 通用成功确认，不只用于发布日记——详情可见性翻转、留话／回复成功、
    /// 反馈邮件成功都在用；调用点一字未动。
    static func publishSuccess() {
        notification().notificationOccurred(.success)
    }
    /// 拒绝：摇头 + toast 的主要拒绝路径上。
    static func rejectionWarning() {
        notification().notificationOccurred(.warning)
    }
}

// MARK: - 左滑删除小工厂（Messages 通知行／会话行、DM 会话行三处同形骨架收一处）
// Notifications 变体（乐观删行＋失败回滚）与 Timeline 极简形（无震动／guard／a11y）各留，不收。
enum BearySwipeActions {
    /// 左滑删除：onDelete 回 false（宿主已释放）时 done(false)、不震动；
    /// 否则震动＋删动作＋done(true)。删动作本身由调用方给：
    /// 三处都是 main.async 延后一拍（等左滑收起再走后续动作；
    /// Messages 走快照 diff，DM 弹二次确认 sheet）。
    /// 与原地相比唯一时序差：震动与 done(true) 落在删动作发起之后（同一 tick 内）；
    /// Messages 的 dispatch 块仍在左滑收起后跑，语义不变。
    static func delete(accessibilityLabel: String, onDelete: @escaping () -> Bool) -> UIContextualAction {
        let action = UIContextualAction(style: .destructive, title: NSLocalizedString("dm.delete.confirm.delete", comment: "")) { _, _, done in
            guard onDelete() else { done(false); return }
            BearyHaptics.press()
            done(true)
        }
        action.accessibilityLabel = accessibilityLabel
        return action
    }
}

// MARK: - iCity 共享助手（可见性相对时间 / 已举报本地态 / 举报与拉黑流程）



/// 停留埋点共享 plumbing(第十三批第 8 项 App 部分)：计时＋上报收一处，门槛作参数。App 保持无门槛直报（minimumMs 默认 0），不要擅自统一门槛——网页 dwellBegin／dwellFlush 只报 ≥1000ms，与 App 已分叉。事件名 dwell／search_click／app_open 三枚两面共有，均走 BearyAPI.sendEvent 共享入口；网页无 app_open 事件，不补加。
enum BearyDwell {
    /// 计时：自 start 到 now 的毫秒数，负值钳 0。
    static func milliseconds(since start: Date, now: Date = Date()) -> Int {
        max(0, Int(now.timeIntervalSince(start) * 1000))
    }

    /// 上报：ms 未达 minimumMs 时不上报；达门槛即经共享入口 sendEvent 直报。
    /// 上报失败不得阻塞流程、不得弹 toast；游客 401 由 suppressUnauthorized 兜底。
    static func report(entryId: String, since start: Date, minimumMs: Int = 0, now: Date = Date()) {
        let ms = milliseconds(since: start, now: now)
        guard ms >= minimumMs else { return }
        BearyAPI.shared.sendEvent(eventType: "dwell", targetId: entryId, durationMs: ms, completion: nil)
    }
}

/// 审计 2026-11-02 第十节：可见性三档共享口径（已发布日记“修改权限”四处共用）。
/// 服务端 visibility 字段值：private / friends / public；旧行缺失时调用方按
/// isPublic 兜底（true=公开、其余=私密），绝不把缺失误标为仅好友。
enum BearyVisibility {
    static let all: [String] = ["private", "friends", "public"]

    static func title(for visibility: String) -> String {
        switch visibility {
        case "friends": return "仅好友"
        case "public": return "公开"
        default: return "私密"
        }
    }

    /// 当前档：显式 friends 优先；否则按公开态（公开／私密）。
    static func current(for entry: Entry) -> String {
        if entry.isFriendsOnly { return "friends" }
        return entry.isPublic == true ? "public" : "private"
    }

    static func isPublicValue(_ visibility: String?) -> Bool { visibility == "public" }

    /// 仅好友值判定（与 isPublicValue 同形）：只认显式 friends 值；nil／其他值一律不算。
    /// 供 Quote／SelectedQuote／RestoreResponse／裸字符串等非 Entry 接收方使用；Entry 直接走 isFriendsOnly。
    static func isFriendsOnlyValue(_ visibility: String?) -> Bool { visibility == "friends" }

    /// 同档判定（四处“修改权限”入口共用）：目标档等于当前档即无变化。
    static func isNoChange(target: String, for entry: Entry) -> Bool {
        return target == current(for: entry)
    }

    /// 三档选择器（底部弹窗形态，iPad 无需 popover 锚点）：当前档挂官方
    /// icon_check 图标＋标题加粗（r21-A13，文字勾号“✓”改官方图标）；
    /// 选同档时调用方按无变化处理（不发请求）。
    static func presentPicker(from vc: UIViewController, entry: Entry, onPick: @escaping (String) -> Void) {
        let currentValue = current(for: entry)
        let actions: [BearyConfirmSheet.Action] = all.map { value in
            return BearyConfirmSheet.Action(title: title(for: value), style: .default, handler: { onPick(value) }, isSelected: value == currentValue)
        }
        // 2026-11-17 底部弹窗取消行去掉：关闭走抓手下滑／点外收起，不再垫底放“取消”。
        BearyConfirmSheet.show(from: vc, title: "修改权限", message: nil, actions: actions)
    }
}

enum BearyVisibilityText {
    /// 2026-11-21 日期完全本地化：相对时间跟 App 语言（见 BearyLocalizedDate），
    /// 中文沿用既有词、输出与改前逐字节一致；非中文走 RelativeDateTimeFormatter
    /// （英文如 now／5 minutes ago／2 hours ago／yesterday／3 days ago，草稿待 Li 定稿）。
    /// 口径：7 天内相对、7 天外绝对（同年 M月d日 H:mm、跨年 yyyy年M月d日，规范 §12），
    /// 时区沿用既有口径。本函数现只供私信／通知等非日记时间用；日记时间走 diaryTimeString。
    static func publishedRelativeString(publishedAtMs: Int?) -> String? {
        publishedRelativeString(publishedAtMs: publishedAtMs, timeZone: nil)
    }
    /// timeZone：日记面传篇时区（entry.diaryTimeZone）；nil = 查看设备时区
    /// （私信/通知行，它们没有日记时区）。相对部分（刚刚/分钟前/小时前/天前）
    /// 是时长差，与时区无关；只有 7 天外绝对回落走时区。
    static func publishedRelativeString(publishedAtMs: Int?, timeZone: TimeZone?) -> String? {
        guard let ms = publishedAtMs, ms > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        let now = Date()
        let diff = now.timeIntervalSince1970 - TimeInterval(ms) / 1000.0
        // 未来时间戳（> 5 秒）：不显示“刚刚”，改走绝对时间；5 秒内仍算时钟偏差、走“刚刚”。
        // 与私信／会话／通知行本地守卫同口径（BearyText.timeString：今天 H:mm、昨天“昨天 H:mm”、其余绝对日期）。
        if diff < -5 { return BearyText.timeString(ms: ms) }
        if diff < 60 { return BearyLocalizedDate.justNowString(date: date) }
        if diff < 3600 { return BearyLocalizedDate.minutesAgoString(Int(diff / 60)) }
        // 满 1 小时按日历日判定（2026-11-21 Li 定，F1＝A；P3 24–48 小时按日历日）：
        // 今天 → X 小时前；昨天 → 昨天；前天 → 前天；3–6 天前 → X 天前；
        // 7 天外回落绝对时间：同年 M月d日 H:mm、跨年 yyyy年M月d日（规范 §12）。
        // 判定走北京日历，与 timeString／absoluteDateString 同口径；截断放在
        // 共用工具里，所有调用点（详情、卡片、私信、通知、我的页）自动跟这条
        // 口径，不用各处另处理。例：23:50 写的日记，次日 00:10 看是“20 分钟前”，
        // 次日 01:00 看是“昨天”。
        let calendar = BearyBeijingDay.calendar
        let startOfDate = calendar.startOfDay(for: date)
        let startOfToday = calendar.startOfDay(for: now)
        let dayDiff = calendar.dateComponents([.day], from: startOfDate, to: startOfToday).day ?? 0
        if dayDiff <= 0 { return BearyLocalizedDate.hoursAgoString(Int(diff / 3600)) }
        if dayDiff == 1 { return BearyLocalizedDate.yesterdayWord(timeZone: calendar.timeZone) }
        if dayDiff == 2 { return NSLocalizedString("date.relative.dayBeforeYesterday", comment: "") }
        if dayDiff < 7 { return BearyLocalizedDate.daysAgoString(dayDiff) }
        return BearyText.absoluteDateString(from: date)
    }

    /// 日记时间（2026-11-25 Li 定，取代日记各处对 publishedRelativeString 的调用）：
    /// 7 天内相对时间（刚刚／X 分钟／X 小时／X 天，跟 App 语言；2026-11-25 Li 定去“前”／"ago"），7 天外“/”
    /// 绝对日期（同年只写月日、跨年带年，月日顺序跟地区走），不带时分（时分只在详情页
    /// 显示，见 BearyLocalizedDate.slashDateTimeString）。时区：传入日记时区，
    /// nil = 设备时区（日记时区由 #2094 接线，在此之前按设备时区显示，不再写死北京）。
    /// 相对时间部分与 publishedRelativeString 同口径；#2108 的昨天／前天口径落地后同步改这里。
    /// 2026-11-30 Li 定：本函数只供广场用；广场外日记时间一律绝对，见 diaryAbsoluteTimeString。
    static func diaryTimeString(publishedAtMs: Int?, timeZone: TimeZone? = nil) -> String? {
        guard let ms = publishedAtMs, ms > 0 else { return nil }
        let date = Date(millisecondsSince1970: ms)
        let diff = Date().timeIntervalSince1970 - TimeInterval(ms) / 1000.0
        if diff < 60 { return BearyLocalizedDate.justNowString(date: date) }
        if diff < 3600 { return BearyLocalizedDate.diaryMinutesString(Int(diff / 60)) }
        if diff < 24 * 3600 { return BearyLocalizedDate.diaryHoursString(Int(diff / 3600)) }
        if diff < 7 * 24 * 3600 { return BearyLocalizedDate.diaryDaysString(Int(diff / (24 * 3600))) }
        return BearyLocalizedDate.slashDateString(from: date, timeZone: timeZone)
    }

    /// 广场外日记时间（2026-11-30 Li 定，覆盖 11-25「时间线 7 天内相对时间」）：
    /// 一律“/”绝对日期（同年只写月日、跨年带年，月日顺序跟地区走），不带时分
    /// （时分只在详情页显示，见 BearyLocalizedDate.slashDateTimeString）。
    /// 适用：时间线、个人页、搜索、引用、盲盒、地图、回收站、许愿墙、
    /// 写日记页引用面板；广场仍走 diaryTimeString（相对时间）。
    /// 时区：传入日记时区，nil = 设备时区。
    static func diaryAbsoluteTimeString(publishedAtMs: Int?, timeZone: TimeZone? = nil) -> String? {
        guard let ms = publishedAtMs, ms > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return BearyLocalizedDate.slashDateString(from: date, timeZone: timeZone)
    }

    /// 气泡/会话时间口径：相对时间（刚刚/X 分钟前/X 小时前/X 天前；2026-11-11 定版带空格）。
    /// 新一轮 01：几秒内的时钟偏差仍算"刚刚"；明显未来（> 5 秒）不误报为刚发送，改走绝对时间显示。
    static func relativeTimeText(ms: Int?) -> String {
        guard let msValue = ms else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(msValue) / 1000.0)
        let diff = Date().timeIntervalSince(date)
        if diff < -5 { return BearyText.timeString(ms: msValue) }
        // 相对档位复用带空格共享实现（规范 §12）；共享实现无未来分支，故未来守卫放这里。
        return publishedRelativeString(publishedAtMs: msValue) ?? ""
    }
}

/// 已举报日记 id 本地集（UserDefaults）：服务端“每人每篇一次”去重后，
/// 客户端据此在搜索结果与卡片菜单里显“已举报”置灰态。仅存 id，不存正文与理由。
/// 审计三轮第 6 项：按账号分桶。旧单键 beary.reportedEntryIds 混用全部账号，
/// A 举报后退出、B 登录同篇即被误判已举报；现键带账号后缀，内存同样按桶切换。
/// 旧单键无法归属到任一账号，故不迁移、不删除（残留即孤儿键，不再被读）；
/// 新桶由服务端确认后的首次举报重新播种，方向是放行而非误拦。
enum BearyReportedStore {
    private static let baseKey = "beary.reportedEntryIds"
    private static var cached: Set<String>?
    private static var cachedBucket: String?
    private static var accountChangeObserver: NSObjectProtocol?

    /// 当前桶：调用时现取 SessionManager.currentUser 的 id，不经调用点传 uid，
    /// 故旧调用点签名不动；无登录态（游客/退出）走独立 guest 桶，与任何登录
    /// 账号桶互不命中（uid 为数字串，guest 不可能撞号）。
    private static func currentBucket() -> String {
        if let id = SessionManager.shared.currentUser?.id {
            return String(id)
        }
        return "guest"
    }

    private static func key(for bucket: String) -> String {
        return baseKey + "." + bucket
    }

    /// 仅清内存（不碰 UserDefaults）：账号变化时与桶切换时复用；各桶落盘互不
    /// 干扰，绝不删其他账号的持久化记录。协调员如需在 SceneDelegate
    /// onUserChanged 里与 BearyDraftStore.setAccount / BearyImageLoader.shared.setAccount
    /// 并排显式调用，本方法已留作内部接口，但非必需（下行桶比对与通知观测已兜底）。
    static func clearMemory() {
        cached = nil
        cachedBucket = nil
    }

    /// 账号变化观测：bearyUserDidChange 由 SceneDelegate onUserChanged 在 id 真变
    /// 时才发（重复 /me 不误发）；收到即清内存，下次调用按新桶重读落盘。
    /// token 由静态变量持有，防 block 观察者随 token 释放而失效。
    private static func observeAccountChanges() {
        guard accountChangeObserver == nil else { return }
        accountChangeObserver = NotificationCenter.default.addObserver(forName: .bearyUserDidChange, object: nil, queue: .main) { _ in
            BearyReportedStore.clearMemory()
        }
    }

    /// 桶一致才复用内存：账号已变而内存仍是旧桶时直接丢弃旧集、按新桶重读，
    /// 换号后绝不沿用旧号结论；首次调用前尚未注册观测也不影响（此时内存为空）。
    private static func ensureLoaded() {
        observeAccountChanges()
        let bucket = currentBucket()
        if cached == nil || cachedBucket != bucket {
            cachedBucket = bucket
            cached = Set(UserDefaults.standard.stringArray(forKey: key(for: bucket)) ?? [])
        }
    }

    static func isReported(entryId: String) -> Bool {
        ensureLoaded()
        return cached?.contains(entryId) ?? false
    }

    static func markReported(entryId: String) {
        ensureLoaded()
        cached?.insert(entryId)
        if let bucket = cachedBucket {
            UserDefaults.standard.set(Array(cached ?? []), forKey: key(for: bucket))
        }
    }
}

/// 已举报用户 id 本地集（UserDefaults）：举报某用户后，其日记立刻从举报人
/// 眼前消失（列表／搜索／单篇／引用，与拉黑同口径：只查“我举报作者”，
/// 作者举报我不影响我看作者）。与 BearyReportedStore（按篇）同口径：
/// 按账号分桶、本地播种、无服务端拉取端点（服务端真相源是列表 SQL 过滤，
/// 见后端 diff；本集只用于即时隐藏与单点入口同步比对，点按路径不发网络）。
/// 旧单键不迁移、不删除；换号/退出靠桶切换防漏，guest 桶永不命中（举报须登录）。
enum BearyReportedUserStore {
    private static let baseKey = "beary.reportedUserIds"
    private static var cached: Set<Int>?
    private static var cachedBucket: String?
    private static var accountChangeObserver: NSObjectProtocol?

    private static func currentBucket() -> String {
        if let id = SessionManager.shared.currentUser?.id {
            return String(id)
        }
        return "guest"
    }

    private static func key(for bucket: String) -> String {
        return baseKey + "." + bucket
    }

    static func clearMemory() {
        cached = nil
        cachedBucket = nil
    }

    private static func observeAccountChanges() {
        guard accountChangeObserver == nil else { return }
        accountChangeObserver = NotificationCenter.default.addObserver(forName: .bearyUserDidChange, object: nil, queue: .main) { _ in
            BearyReportedUserStore.clearMemory()
        }
    }

    private static func ensureLoaded() {
        observeAccountChanges()
        let bucket = currentBucket()
        if cached == nil || cachedBucket != bucket {
            cachedBucket = bucket
            cached = Set(UserDefaults.standard.array(forKey: key(for: bucket)) as? [Int] ?? [])
        }
    }

    static func isReportedUser(_ userId: Int) -> Bool {
        ensureLoaded()
        return cached?.contains(userId) ?? false
    }

    static func markReportedUser(_ userId: Int) {
        ensureLoaded()
        cached?.insert(userId)
        if let bucket = cachedBucket {
            UserDefaults.standard.set(Array(cached ?? []), forKey: key(for: bucket))
        }
    }
}

/// 第六轮审计 02：写操作身份守卫（小机制，供举报/拉黑/解除拉黑等调用点复用）。
/// 发起时拍一张 (accountId, authEpoch)，回包时一行 stillValid 判断；
/// 任一变化（切号/退出/重登）即判定过期，旧回包不得再写本地状态、发广播、弹提示。
/// 只比对身份，不碰网络层、不做重试；不抽大一统 UIKit 异步框架。
/// 依据：authEpoch 只在权威登录态变迁时推进（SessionManager 登录/切号/退出/
/// 401 清态），日常 /me 成功不推进，故同一登录态内的正常回包不会被误判过期；
/// authAccountId 与 epoch 同步维护（见 BearyAPI.swift authEpoch 处注释）。
enum BearyIdentityGuard {
    struct Snapshot {
        let accountId: Int?
        let epoch: Int
    }

    static func capture() -> Snapshot {
        Snapshot(accountId: BearyAPI.shared.authAccountId, epoch: BearyAPI.shared.authEpoch)
    }

    static func stillValid(_ snapshot: Snapshot) -> Bool {
        snapshot.accountId == BearyAPI.shared.authAccountId
            && snapshot.epoch == BearyAPI.shared.authEpoch
    }
}

/// 审计三轮第 7 项：拉黑 id 按账号分桶缓存（UserDefaults 持久化 + 内存集）。
/// 服务端是拉黑真相源（列表/广场已由服务端过滤）；本缓存只用于详情/主页等
/// 单点入口的同步比对（点按路径不发网络）。登录时 refresh 拉全量，拉黑/解除
/// 成功时即时增删，退出/游客时 clear 只清内存（各桶落盘互不干扰，切回原号
/// 仍可复用；防漏靠桶切换而非删盘，与 BearyReportedStore 同口径）。
/// 旧单键 beary.blockedUserIds 无法归属到任一账号，故不迁移、不删除
/// （残留即孤儿键，不再被读）；新桶由登录后 refresh 重新播种。
/// 旧请求写回：refresh 发起时捕获发起桶 + 刷新代次，回包时桶或代次任一
/// 不匹配即丢弃——切号/退出夹在请求与回包之间时，旧号回包绝不写进新号
/// 桶；代次另防同号连续 refresh 时旧回包覆盖新回包。判断全在 NativeCommon
/// 内部自包含（现取 SessionManager.currentUser.id），不依赖 SceneDelegate
/// 调用点传参；单向语义不变：只查“我拉黑作者”，不查反向。
/// 第六轮审计 01：本地改动（markBlocked/removeBlocked）同样 bump refreshSeq，
/// 使在途旧刷新失效——本地改动本身就是比旧快照更新的真相，旧回包不得再把
/// 刚保存的新状态整表覆掉（内存和磁盘同时抹掉）；再拉一次服务端名单是可选
/// 加固，不是必需（服务端仍是真相源，下次登录重拉即对）。
/// R22-B7：补一次 refresh 向服务端对齐——服务端已确认本次操作，新回包必含
/// 它；补查询若被更晚的本地确认超前，同样由代次丢弃、由那次确认的补查询收尾。
enum BearyBlockedStore {
    private static let baseKey = "beary.blockedUserIds"
    private static var cached: Set<Int>?
    private static var cachedBucket: String?
    private static var refreshSeq = 0
    private static var accountChangeObserver: NSObjectProtocol?

    /// 当前桶：调用时现取 SessionManager.currentUser 的 id，不经调用点传 uid，
    /// 故旧调用点签名不动；无登录态（游客/退出）走独立 guest 桶，与任何登录
    /// 账号桶互不命中（uid 为数字串，guest 不可能撞号）。
    private static func currentBucket() -> String {
        if let id = SessionManager.shared.currentUser?.id {
            return String(id)
        }
        return "guest"
    }

    private static func key(for bucket: String) -> String {
        return baseKey + "." + bucket
    }

    /// 账号变化观测：bearyUserDidChange 由 SceneDelegate onUserChanged 在 id 真变
    /// 时才发（重复 /me 不误发）；收到即清内存，下次调用按新桶重读落盘。
    /// token 由静态变量持有，防 block 观察者随 token 释放而失效。非必需兜底：
    /// 即使广播未到，ensureLoaded 的桶比对与 refresh 的回包比对同样防漏。
    private static func observeAccountChanges() {
        guard accountChangeObserver == nil else { return }
        accountChangeObserver = NotificationCenter.default.addObserver(forName: .bearyUserDidChange, object: nil, queue: .main) { _ in
            BearyBlockedStore.clearMemory()
        }
    }

    /// 仅清内存（不碰 UserDefaults）：账号变化时与桶切换时复用；各桶落盘互不
    /// 干扰，绝不删其他账号的持久化记录。
    static func clearMemory() {
        cached = nil
        cachedBucket = nil
    }

    /// 桶一致才复用内存：账号已变而内存仍是旧桶时直接丢弃旧集、按新桶重读，
    /// 换号后绝不沿用旧号结论；首次调用前尚未注册观测也不影响（此时内存为空）。
    private static func ensureLoaded() {
        observeAccountChanges()
        let bucket = currentBucket()
        if cached == nil || cachedBucket != bucket {
            cachedBucket = bucket
            cached = Set(UserDefaults.standard.array(forKey: key(for: bucket)) as? [Int] ?? [])
        }
    }

    static func isBlocked(_ userId: Int) -> Bool {
        ensureLoaded()
        return cached?.contains(userId) ?? false
    }

    /// 缓存优先第 17 条：列出当前账号本地拉黑表的全部 id（排过序，
    /// 行序稳定）；已拉黑用户页进页先画这份本地表、再静默对齐服务端。
    static func allBlockedIds() -> [Int] {
        ensureLoaded()
        return (cached ?? []).sorted()
    }

    /// 共享拉黑作者判定（2026-11-22：详情／搜索／SceneDelegate 三处逐字相同实现合一处）。
    /// 口径：游客不承接拉黑表、无作者 id 不命中、作者本人永不命中；其余查拉黑表。
    /// 举报用户同口径（#2043）：已举报作者同样命中——举报后其日记立刻从举报人眼前消失。
    static func isBlockedAuthor(userId: Int?) -> Bool {
        if SessionManager.shared.isGuestMode { return false }
        guard let userId = userId else { return false }
        if let viewerId = SessionManager.shared.currentUser?.id, viewerId == userId { return false }
        return isBlocked(userId) || BearyReportedUserStore.isReportedUser(userId)
    }

    /// Entry 版便利入口（与 userId 版同口径）。
    static func isBlockedAuthor(_ entry: Entry) -> Bool {
        isBlockedAuthor(userId: entry.authorId)
    }

    static func markBlocked(_ userId: Int) {
        ensureLoaded()
        cached?.insert(userId)
        if let bucket = cachedBucket {
            UserDefaults.standard.set(Array(cached ?? []), forKey: key(for: bucket))
        }
        // 第六轮审计 01：本地拉黑即最新真相，使在途旧刷新失效，旧回包不得
        // 再把刚保存的状态整表覆掉（refresh 回包凭 seq == refreshSeq 守门）。
        refreshSeq += 1
        // R22-B7：补一次 refresh 向服务端对齐（服务端已确认本次拉黑，新回包
        // 必含它；补查询若被更晚的本地确认超前，同样由代次丢弃）。
        refresh()
    }

    static func removeBlocked(_ userId: Int) {
        ensureLoaded()
        cached?.remove(userId)
        if let bucket = cachedBucket {
            UserDefaults.standard.set(Array(cached ?? []), forKey: key(for: bucket))
        }
        // 第六轮审计 01：同 markBlocked，本地解除即最新真相，旧刷新回包失效。
        refreshSeq += 1
        // R22-B7：同 markBlocked，补一次 refresh，刚解除的人不因旧名单迟到
        // 被放回来。
        refresh()
    }

    /// 退出/游客时清内存（SceneDelegate applyLoginState 调用点不动）：
    /// 内存一清，下次调用即按当前桶重读落盘，旧号结论绝不漏到新身份；
    /// 各桶落盘保留，切回原号时 refresh 重拉前仍有旧表可用（服务端为真相源，
    /// 登录后 refresh 随即刷新）。旧单键残留不再被读，不在此删除。
    static func clear() {
        clearMemory()
    }

    static func refresh() {
        // 发起时捕获：发起桶 + 本次刷新代次。游客（无登录态）不拉——
        // 游客本无拉黑表，登录后 SceneDelegate applyLoginState 登录分支会再调一次 refresh。
        let requestBucket = currentBucket()
        guard SessionManager.shared.currentUser?.id != nil else { return }
        refreshSeq += 1
        let seq = refreshSeq
        BearyAPI.shared.fetchBlocks { result in
            DispatchQueue.main.async {
                guard case .success(let resp) = result, let ids = resp.blocked else { return }
                // 回包比对：桶已变（切号/退出）或已有更新的 refresh 在途
                // （代次已超前）时直接丢弃，绝不写进当前桶。
                guard seq == refreshSeq, currentBucket() == requestBucket else { return }
                cached = Set(ids)
                cachedBucket = requestBucket
                UserDefaults.standard.set(ids, forKey: key(for: requestBucket))
            }
        }
    }
}

extension Notification.Name {
    /// 举报成功后广播（object = entryId）：各列表页据此把该日记从举报人被动表面移除。
    static let bearyDidReportEntry = Notification.Name("bearyDidReportEntry")
    /// 拉黑成功后广播（object = blockedUserId Int）：各列表页据此过滤该作者条目。
    static let bearyDidBlockUser = Notification.Name("bearyDidBlockUser")
    /// 按用户举报成功后广播（object = reportedUserId Int）：各列表页据此过滤该作者条目，与拉黑同口径。
    static let bearyDidReportUser = Notification.Name("bearyDidReportUser")
    /// 补缺 P3-38：账号真变广播（SceneDelegate onUserChanged 去重后发，无 object）：通知页据此复位 seen 水印。
    static let bearyUserDidChange = Notification.Name("bearyUserDidChange")
    /// 秒开-启动瘦身：首页首屏网络回包已终结（广场首拉成功，或空表/有缓存时的失败终结），
    /// 本 VC 生命周期内只发一次；容器据此再发启动期 /me，不与首屏请求挤同一窗口。
    /// 注意：有缓存时缓存渲染本身不发——等静默刷新首拉终结再发，/me 恒在首屏回包之后。
    static let bearyFeedFirstScreenDone = Notification.Name("bearyFeedFirstScreenDone")
    /// P0-3：App 级可达性变化广播（object = BearyReachability.shared，
    /// userInfo["isOnline"] 为 Bool；恒在主队列发出）：离线横幅、预取器
    /// 与联网重试均据此驱动，不再各起 monitor。
    static let bearyReachabilityDidChange = Notification.Name("BearyReachabilityDidChange")
}

/// 举报理由：复用封禁五类（服务端 reasons 枚举同款文案）。
/// 显示与上报同值：all 既作选择 sheet 的标题、也原样发给服务端（见
/// BearyReportFlow.present）；“垃圾广告”即上报值，后端 REASONS 须
/// 同时接受该中文值与旧值 "spam"（防旧包断线，见后端部署记录）。
enum BearyReportReason {
    static let all = ["违规内容", "刷量", "人身攻击", "垃圾广告", "其他"]
}

/// 弹窗 present 统一守卫（审计 2026-11-02 弹窗组）：present 前须同时满足
/// presentedViewController == nil（无在途弹窗）与 view.window != nil（发起页
/// 仍在窗口内，异步回包时页已离线不得再弹）。调用方在 present 前调一次；
/// 异步路径（网络回包后才 present）在回包里再查一次，防期间状态变化。
enum BearyPresentGuard {
    static func canPresent(from vc: UIViewController) -> Bool {
        return vc.presentedViewController == nil && vc.view.window != nil
    }
}

/// 分享面板弹出接线（反馈／设置／个人页 ×2／标签页共用）：iPad popover 锚点＋
/// present 一次写好。锚点视图与矩形由调用方给——控件锚点传控件 bounds；
/// 无控件时传发起页 view＋中心零尺寸 rect、permittedArrowDirections = []（个人页
/// handleCellShare 口径，不一刀切）；completion 各留各的清理动作（清 zip／删临时文件／无）。
/// 详情／广场两处分享流程另有门控与组 items 整套，本 helper 只收锚点＋弹出，合流时锚点部分可走这里。
enum BearyShareSheet {
    static func present(
        _ activity: UIActivityViewController,
        from vc: UIViewController,
        sourceView: UIView,
        sourceRect: CGRect,
        permittedArrowDirections: UIPopoverArrowDirection = .any,
        completion: UIActivityViewController.CompletionWithItemsHandler? = nil
    ) {
        activity.completionWithItemsHandler = completion
        if let popover = activity.popoverPresentationController {
            popover.sourceView = sourceView
            popover.sourceRect = sourceRect
            popover.permittedArrowDirections = permittedArrowDirections
        }
        vc.present(activity, animated: BearyMotion.animated(true), completion: nil)
    }
}

/// 审计 E2 第 23 项：确认后请求期的忙碌态。举报/拉黑的确认入口是 UIAlertAction，
/// 点按后 sheet/alert 即消失、原按钮已不存在，无法在原按钮上挂 spinner；
/// 故在发起页中央显示既有加载图标（BearyRefreshIconView，旋转）。
/// 审计 2026-11-02 弹窗组补：在途防重入——spinner 外加一层全屏透明拦截层
/// （只拦触摸、不画任何东西），请求期内发起页的按钮点按一律被拦住，
/// 防用户在途重复打开举报/拉黑再发一次请求；请求终结（成功/失败）时
/// 连拦截层一起移除；不新增弹窗、不改文案、成功失败提示与确认步骤不变。
private final class BearyFlowBusyBlockerView: UIView {}

enum BearyFlowBusy {
    static func show(in view: UIView) -> BearyRefreshIconView {
        let blocker = BearyFlowBusyBlockerView()
        blocker.backgroundColor = .clear
        blocker.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(blocker)
        NSLayoutConstraint.activate([
            blocker.topAnchor.constraint(equalTo: view.topAnchor),
            blocker.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            blocker.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            blocker.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        let spinner = BearyRefreshIconView()
        blocker.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.widthAnchor.constraint(equalToConstant: 20),
            spinner.heightAnchor.constraint(equalToConstant: 20),
            spinner.centerXAnchor.constraint(equalTo: blocker.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: blocker.centerYAnchor),
        ])
        spinner.startSpinning()
        return spinner
    }

    static func hide(_ spinner: BearyRefreshIconView?) {
        guard let spinner = spinner else { return }
        spinner.stopSpinning()
        // spinner 挂在拦截层里：连层一起移除，恢复发起页触摸；旧路径
        // （spinner 直接挂发起页）则只移除 spinner 本身。
        if spinner.superview is BearyFlowBusyBlockerView {
            spinner.superview?.removeFromSuperview()
        } else {
            spinner.removeFromSuperview()
        }
    }
}

/// 举报流程（卡片菜单 / 他人主页“更多”共用）：理由单选 → 提交 → 服务端确认后
/// 才消失（失败只 toast、不消失；重复举报同样按已举报处理并消失）。
enum BearyReportFlow {
    /// 理由 sheet＋提交＋toast 的公共核：按日记举报与按用户举报共用。
    /// submit 由调用方传入具体的上报调用（reportEntry／reportUser）；
    /// onSuccess 在身份校验通过后调用，留给日记侧记账＋广播（duplicate 态亦然）。
    private static func presentReasonSheet(
        from vc: UIViewController,
        title: String,
        message: String?,
        submit: @escaping (String, @escaping (Result<ReportResponse, APIError>) -> Void) -> Void,
        onSuccess: ((Bool) -> Void)? = nil
    ) {
        var actions: [BearyConfirmSheet.Action] = BearyReportReason.all.map { reason in
            BearyConfirmSheet.Action(title: reason, style: .default) {
                let busy = BearyFlowBusy.show(in: vc.view)
                // 第六轮审计 02：发起时拍身份快照，成功回包先校验——切号/退出/
                // 重登夹在请求与回包之间时，旧回包不得写进新账号的举报缓存、
                // 不得发广播、不得弹提示（网络层成功回包无条件透传，守门在调用点）。
                let identity = BearyIdentityGuard.capture()
                submit(reason) { result in
                    DispatchQueue.main.async {
                        BearyFlowBusy.hide(busy)
                        switch result {
                        case .success(let resp):
                            guard BearyIdentityGuard.stillValid(identity) else { return }
                            // 补缺 P3-39：重复举报（服务端 duplicate 成功态）按已举报处理，
                            // 文案不谎称“谢谢反馈”，改“已举报”。
                            let duplicate = resp.duplicate == true
                            onSuccess?(duplicate)
                        case .failure:
                            BearyToast.show(in: vc.view, message: "举报失败，请重试")
                        }
                    }
                }
            }
        }
        BearyConfirmSheet.show(from: vc, title: title, message: message, actions: actions)
    }

    static func present(from vc: UIViewController, entryId: String, entryLabel: String? = nil) {
        guard !entryId.isEmpty else { return }
        // 审计 2026-11-02 弹窗组：present 前统一守卫（无在途弹窗＋发起页在窗口内），
        // 连点/异步回包后页已离线时不叠弹、不弹野弹窗。
        guard BearyPresentGuard.canPresent(from: vc) else { return }
        // 审计三轮第 6 项：本地集已按账号分桶（markReported 只在服务端成功/duplicate 后调用），
        // 故当前桶命中即等价于本账号服务端已确认，可直接返回“已举报”；跨号污染已由分桶消除，
        // 无需每次都走到理由选择与服务端往返。服务端仍是最终权威（换设备等本地未同步时走下行提交，duplicate 态同样按已举报处理）。
        if BearyReportedStore.isReported(entryId: entryId) {
            BearyToast.show(in: vc.view, message: NSLocalizedString("report.already_reported", comment: ""))
            return
        }
        let title = entryLabel == nil ? NSLocalizedString("report.confirm.title.diary", comment: "") : String(format: NSLocalizedString("report.confirm.title.entry", comment: ""), entryLabel!)
        presentReasonSheet(
            from: vc,
            title: title,
            message: NSLocalizedString("report.confirm.message", comment: ""),
            submit: { reason, completion in
                BearyAPI.shared.reportEntry(entryId: entryId, reason: reason, completion: completion)
            },
            onSuccess: { _ in
                BearyReportedStore.markReported(entryId: entryId)
                NotificationCenter.default.post(name: .bearyDidReportEntry, object: entryId)
            }
        )
    }

    /// 按用户举报（聊天页入口；对方无公开日记时也能举报）：与按日记举报同理由、
    /// 同成功态；后端备改动未部署前提交即 400，走“举报失败，请重试”。
    static func presentUser(from vc: UIViewController, userId: Int, userName: String? = nil) {
        guard BearyPresentGuard.canPresent(from: vc) else { return }
        let name = (userName ?? "").isEmpty ? "这位用户" : userName!
        let title = "举报\(name)？"
        presentReasonSheet(
            from: vc,
            title: title,
            message: nil,
            submit: { reason, completion in
                BearyAPI.shared.reportUser(userId: userId, reason: reason, completion: completion)
            },
            onSuccess: { duplicate in
                BearyReportedUserStore.markReportedUser(userId)
                NotificationCenter.default.post(name: .bearyDidReportUser, object: userId)
                BearyToast.show(in: vc.view, message: duplicate ? NSLocalizedString("report.already_reported", comment: "") : NSLocalizedString("report.thanks", comment: ""))
            }
        )
    }
}

/// 拉黑流程（他人主页“更多”共用）：确认 → 提交 → 成功后广播，调用方据此清理条目与离场。
/// 乐观更新（2026-11-28 Li 定做）：点按即最终态——先翻本地标记＋广播，调用方
/// 据此立即清条目；服务端回包只作确认，失败时撤标记＋toast，调用方可重试。
/// 只乐观翻标记，不乐观清条目：清条目仍走既有的 .bearyDidBlockUser 广播，
/// 本处不另写清行代码；失败时已清掉的行不再逐行插回（无反向广播），
/// 下次拉取时服务端真相（未拉黑）会把它们带回来。
enum BearyBlockFlow {
    /// 在途拉黑（userId 集）：替代旧 BearyFlowBusy 拦截层的防重入作用——
    /// 乐观更新后发起页不再转圈拦触摸，在途二次点按直接忽略，等首发终结。
    /// 全程主线程访问（点按动作与回包处理都在主线程）。
    private static var inFlight = Set<Int>()

    /// 可重试的失败：网络错误（未达／超时）与 5xx／408／429。
    /// 口径与 BearyAPI.isTransientPublishError 同款，另补 .server 的状态位
    /// （拉黑走 requestVoid，5xx 带标准错误体时会落 .server(code, status)）。
    /// 其余（4xx 业务错误、401／404、解析失败、取消）立刻回滚，不重试。
    private static func isRetryableBlockError(_ error: APIError) -> Bool {
        switch error {
        case .network:
            return true
        case .http(let status, _):
            return status >= 500 || status == 408 || status == 429
        case .server(_, let status):
            guard let status = status else { return false }
            return status >= 500 || status == 408 || status == 429
        case .decoding, .unauthorized, .authFailure, .notFound, .cancelled:
            return false
        }
    }

    static func block(from vc: UIViewController, userId: Int, userName: String?, onDone: ((Bool) -> Void)? = nil) {
        // 审计 2026-11-02 弹窗组：present 前统一守卫；守卫未过即未执行拉黑，
        // 按失败回调调用方（调用方只在 success 时清理，false 为空操作）。
        guard BearyPresentGuard.canPresent(from: vc) else { onDone?(false); return }
        let name = (userName ?? "").isEmpty ? "这位用户" : userName!
        BearyConfirmSheet.show(from: vc, title: "拉黑\(name)？", message: "拉黑后将不再看到 TA 的日记，可在设置页「已拉黑用户」里解除。", actions: [
            BearyConfirmSheet.Action(title: "拉黑", style: .destructive) {
                // 在途二次点按直接忽略，等首发终结再放行（防重复发请求）。
                guard !inFlight.contains(userId) else { return }
                inFlight.insert(userId)
                // 第六轮审计 02：发起时拍身份快照，回包先校验——旧账号的
                // 拉黑回包不得写进新账号的拉黑缓存、不得发广播、不得弹提示；
                // 身份已变时按未完成回调调用方（调用方只在 success 时清理）。
                let identity = BearyIdentityGuard.capture()
                // 乐观更新：先写新值——翻本地标记、清互关验证缓存、发广播，
                // 调用方据此立即清条目；再发请求等服务端确认。失败回滚时
                // 只撤标记（见 finish），不补发反向广播。
                // 已是拉黑态的人再点拉黑是空操作：标记本就存在，失败不撤标记。
                let wasAlreadyBlocked = BearyBlockedStore.isBlocked(userId)
                BearyBlockedStore.markBlocked(userId)
                // 跳动审计第 6 条：拉黑即断互关，该作者的仅好友引用验证标记同清。
                BearyDiaryCardCell.invalidateQuoteMutualAccess(forAuthorId: userId)
                // v15：仅好友回应互关验证结论同清。
                BearyDiaryCardCell.invalidateEmoteMutualAccess(forAuthorId: userId)
                NotificationCenter.default.post(name: .bearyDidBlockUser, object: userId)
                // 终结：成功调 onDone(true)；失败回滚标记＋toast＋onDone(false)。
                // onDone(true) 只在服务端确认后调——其唯一调用方（私信页）
                // 据此离场，乐观离场会把失败 toast 扔在已关的页面上、原地无法重试。
                let finish: (Bool) -> Void = { success in
                    _ = inFlight.remove(userId)
                    guard BearyIdentityGuard.stillValid(identity) else { onDone?(false); return }
                    if success {
                        onDone?(true)
                    } else {
                        // 失败回滚：只撤本次乐观翻的标记；已是拉黑态的不动。
                        // 撤标记自带一次 refresh 向服务端对齐（见 removeBlocked
                        // 注释），在途旧刷新由代次守门，不会把刚撤的标记再写回来。
                        if !wasAlreadyBlocked {
                            BearyBlockedStore.removeBlocked(userId)
                        }
                        BearyToast.show(in: vc.view, message: NSLocalizedString("block.toast.blockFailed", comment: ""))
                        onDone?(false)
                    }
                }
                // 后台重试一次：网络／5xx／408／429 才重发（立即重发，无退避，
                // 与 GET 读请求口径一致）；其余失败立刻终结回滚。
                // 重发前重比身份快照——期间切号即停，不拿新号 cookie 重发旧号请求。
                func attempt(retried: Bool) {
                    BearyAPI.shared.blockUser(userId: userId) { result in
                        DispatchQueue.main.async {
                            switch result {
                            case .success:
                                finish(true)
                            case .failure(let error):
                                if !retried, isRetryableBlockError(error), BearyIdentityGuard.stillValid(identity) {
                                    attempt(retried: true)
                                } else {
                                    finish(false)
                                }
                            }
                        }
                    }
                }
                attempt(retried: false)
            },
        ])
    }
}

// MARK: - 引用规则简化（2026-10-31 Li 定版，网页端+后端已部署，App 端本批落地）
// 无混合态：公开宿主含私密来源时先问是否一并公开原日记；一并公开后引用对所有人全文。
// 来源作者判定：quote.is_mine 优先，其次 author_id 与当前用户 id 比对；身份不明时按他人
// 处理（fail-closed：绝不给身份不明的来源挂“一并公开”项，杜绝 403 误触）。
// 改私密提醒只做提醒不做门控：quote-count 拉取失败时直接放行切换，不拦用户。
enum BearyQuoteGate {

    static func sourceIsMine(isMine: Bool?, authorId: Int?) -> Bool {
        if let mine = isMine { return mine }
        if let aid = authorId, let uid = SessionManager.shared.currentUser?.id { return aid == uid }
        return false
    }

    static func sourceIsMine(quote: Quote?) -> Bool {
        guard let q = quote else { return false }
        return sourceIsMine(isMine: q.isMine, authorId: q.authorId)
    }

    /// 私密来源：已删（gone）不算（已删引用另走已删除口径，不进公开门禁）；
    /// 其余非公开即私密（含 locked 占位体、正文直传的私密体、仅好友体；
    /// 审计第十节：判定一律走公开态，不用原始 isPublic）。
    static func sourceIsPrivate(quote: Quote?) -> Bool {
        guard let q = quote, q.gone != true else { return false }
        return q.isEffectivelyPublic == false
    }

    /// 审计 2026-11-02 第十节：引用全文 viewer 实时判定统一入口。
    /// 作者本人或当前有效公开 → 全文；仅好友 → 以服务端 /friends/state 的
    /// mutual 为准（App 侧不只认 isPublic）；其余 → 占位（fail-closed）。
    /// 同步可判时直接回 true/false；仅好友档需一次 state 请求，走 completion。
    static func resolveQuoteFullAccess(quote: Quote?, completion: @escaping (Bool) -> Void) {
        guard let q = quote, q.gone != true, q.locked != true else {
            completion(false)
            return
        }
        if sourceIsMine(quote: q) || q.isEffectivelyPublic {
            completion(true)
            return
        }
        if BearyVisibility.isFriendsOnlyValue(q.visibility), let authorId = q.authorId,
           SessionManager.shared.isLoggedIn {
            // r29-5：发起时拍查看者身份快照（authEpoch＋authAccountId），回包时复核；
            // 期间切号/登出/登录态变迁都会推代次或改账号，失配即 fail-closed 保持占位，
            // 不把旧号算出的 mutual 解锁给新号看（BearyAPI 成功回包本身无身份门控）。
            let requestEpoch = BearyAPI.shared.authEpoch
            let requestAccountId = BearyAPI.shared.authAccountId
            BearyAPI.shared.fetchFollowState(userId: authorId) { result in
                DispatchQueue.main.async {
                    guard requestEpoch == BearyAPI.shared.authEpoch,
                          requestAccountId == BearyAPI.shared.authAccountId else {
                        completion(false)
                        return
                    }
                    switch result {
                    case .success(let state):
                        let mutual = state.mutual ?? false
                            || ((state.following ?? false) && (state.followedBy ?? false))
                        completion(mutual)
                    case .failure:
                        completion(false)
                    }
                }
            }
            return
        }
        completion(false)
    }

    enum PublicToggleResult {
        case proceed
        case publishTogether(sourceId: String)
        case aborted
    }

    /// 卡片切公开门禁（详情/首页/时间线/个人页共用）。宿主无私密来源时直接 proceed；
    /// quote 体缺失但有 quoteId 时先 fetchEntry 补一次（补不到则 fail-closed 拦截公开，
    /// toast 提示重试后再公开，不因门禁拉取失败放行）；他人来源弹窗里只有“保持私密”一项，不给一并公开、
    /// 不弹 403 toast（调用方收到 aborted 时只做回滚/不发请求，不另 toast）。
    static func gatePublicToggle(from vc: UIViewController, entry: Entry, completion: @escaping (PublicToggleResult) -> Void) {
        if let quote = entry.quote, sourceIsPrivate(quote: quote), let sourceId = quote.id, !sourceId.isEmpty {
            // 审计 2026-11-02 弹窗组：守卫未过（已有弹窗/页已离线）按放弃处理，
            // 调用方清 busy 位、原态未动，用户可重试；绝不无提示直接公开。
            let presented = presentPublicGate(from: vc, sourceIsMine: sourceIsMine(quote: quote), sourceIsFriendsOnly: BearyVisibility.isFriendsOnlyValue(quote.visibility)) { publishTogether in
                completion(publishTogether ? .publishTogether(sourceId: sourceId) : .aborted)
            }
            if !presented { completion(.aborted) }
            return
        }
        if entry.quote == nil, let quoteId = entry.quoteId, !quoteId.isEmpty, let entryId = entry.id, !entryId.isEmpty {
            BearyAPI.shared.fetchEntry(id: entryId) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let fetched):
                        if let fetchedQuote = fetched.quote, sourceIsPrivate(quote: fetchedQuote), let sourceId = fetchedQuote.id, !sourceId.isEmpty {
                            // 异步回包时再查一次守卫：期间已有弹窗/页已离线则放弃，调用方清 busy。
                            let presented = presentPublicGate(from: vc, sourceIsMine: sourceIsMine(quote: fetchedQuote), sourceIsFriendsOnly: BearyVisibility.isFriendsOnlyValue(fetchedQuote.visibility)) { publishTogether in
                                completion(publishTogether ? .publishTogether(sourceId: sourceId) : .aborted)
                            }
                            if !presented { completion(.aborted) }
                        } else {
                            completion(.proceed)
                        }
                    case .failure:
                        // r29-3：拉取失败无法确认引用来源，fail-closed 拦截公开；
                        // 调用方收到 .aborted 只清 busy、不发请求，当前权限不变。
                        BearyToast.show(in: vc.view, message: NSLocalizedString("publish.quote_source_unconfirmed_retry_later", comment: ""))
                        completion(.aborted)
                    }
                }
            }
            return
        }
        completion(.proceed)
    }

    /// present 前统一守卫；返回是否真正弹出了（false = 未弹，调用方按放弃处理）。
    /// 文案按来源档位分私密／仅好友（门禁触发条件仍是“非有效公开”，含仅好友来源）。
    /// 本弹窗的否定动作一律是“放弃公开”：点按即放弃本次公开、原态未动——
    /// 不叫“保持私密”，以免与编辑器门禁的“保持私密发布”（本篇改回私密再发）、
    /// 存量提示的“原日记保持私密”（原日记不改、本篇已公开态不变）混淆。
    @discardableResult
    private static func presentPublicGate(from vc: UIViewController, sourceIsMine: Bool, sourceIsFriendsOnly: Bool = false, completion: @escaping (Bool) -> Void) -> Bool {
        guard BearyPresentGuard.canPresent(from: vc) else { return false }
        let sourceWord = sourceIsFriendsOnly ? "仅好友" : "私密"
        if sourceIsMine {
            // 审计 r16 第 16 项：改走共享确认底 sheet（原系统 UIAlertController
            // .alert，标题/正文/按钮文案一字不动）。叉叉/遮罩/下滑关闭与点
            // “放弃公开”同义（走 onDismissWithoutAction，见 BearyConfirmSheet）。
            BearyConfirmSheet.show(
                from: vc,
                title: "引用的日记还是\(sourceWord)",
                message: "公开本篇时，是否一并公开原日记？一并公开后，引用对所有人可见。",
                actions: [
                    BearyConfirmSheet.Action(title: "一并公开原日记", style: .default) { completion(true) },
                    BearyConfirmSheet.Action(title: "放弃公开", style: .cancel) { completion(false) },
                ],
                onDismissWithoutAction: { completion(false) }
            )
        } else {
            // 单行“放弃公开”：无 .cancel 动作，叉叉/遮罩/下滑关闭同样视为放弃公开
            // （onDismissWithoutAction），不另补一个同义的“取消”行。
            BearyConfirmSheet.show(
                from: vc,
                title: "引用的日记还是\(sourceWord)",
                message: "这篇日记引用了他人的\(sourceWord)日记，无法一并公开原日记。放弃公开可继续保留引用。",
                actions: [
                    BearyConfirmSheet.Action(title: "放弃公开", style: .default) { completion(false) },
                ],
                onDismissWithoutAction: { completion(false) }
            )
        }
        return true
    }

    /// 编辑器新发布门禁：宿主将公开且含私密引用时拦截。自己来源三选一
    /// （一并公开／删除引用并公开／保持私密发布），他人来源只剩两项
    /// （删除引用并公开／保持私密发布）；下滑／点外关闭仅关弹窗、不发请求
    /// （调 onCancel 解冻发布冻结）。
    static func gateEditorPublish(from vc: UIViewController, sourceIsMine: Bool, sourceIsFriendsOnly: Bool = false, onPublishTogether: @escaping () -> Void, onDeleteQuote: @escaping () -> Void, onKeepPrivate: @escaping () -> Void, onCancel: (() -> Void)? = nil) {
        // 审计 2026-11-02 弹窗组：present 前统一守卫；未过则不弹、不发请求，用户可重试。
        // “保持私密发布”含义固定：本篇改回私密再发（引用保留），与切公开门禁的
        // “放弃公开”（不发请求）不同；标题／正文按来源私密／仅好友分。
        // 第 25 轮 11 项：无选择关闭时调 onCancel（调用方据此解冻发布冻结）。
        guard BearyPresentGuard.canPresent(from: vc) else { return }
        let sourceWord = sourceIsFriendsOnly ? "仅好友" : "私密"
        // 审计 r16 第 16 项：改走共享确认底 sheet（原系统 UIAlertController
        // .alert，标题/正文/按钮文案一字不动）。叉叉/遮罩/下滑关闭仅关弹窗、
        // 不发请求（调 onCancel 解冻发布冻结）。
        var actions: [BearyConfirmSheet.Action] = []
        if sourceIsMine {
            actions.append(BearyConfirmSheet.Action(title: "一并公开原日记", style: .default) { onPublishTogether() })
        }
        actions.append(BearyConfirmSheet.Action(title: "删除引用并公开", style: .default) { onDeleteQuote() })
        actions.append(BearyConfirmSheet.Action(title: "保持私密发布", style: .default) { onKeepPrivate() })
        BearyConfirmSheet.show(
            from: vc,
            title: "引用的日记还是\(sourceWord)",
            message: "公开本篇时，引用的\(sourceWord)日记怎么办？",
            actions: actions,
            onDismissWithoutAction: onCancel
        )
    }

    /// 存量公开篇含私密引用：作者下次打开编辑器时的三选一。自己来源三项
    /// （一并公开／删除引用／原日记保持私密），他人来源只剩两项（删除引用／原日记保持私密）；
    /// 原日记保持私密即关弹窗、不改任何状态（下次打开编辑器仍会再提示，直至作者处理）。
    static func promptStoredPrivateQuote(from vc: UIViewController, sourceIsMine: Bool, sourceIsFriendsOnly: Bool = false, onPublishTogether: @escaping () -> Void, onDeleteQuote: @escaping () -> Void, onKeepPrivate: @escaping () -> Void) {
        // 审计 2026-11-02 弹窗组：present 前统一守卫；未过则不弹，下次打开编辑器仍会再提示。
        // 否定动作叫“原日记保持私密”：原日记不改、本篇已公开态不变，下次打开编辑器
        // 仍会再提示——与编辑器门禁的“保持私密发布”（本篇改回私密再发）后果不同。
        guard BearyPresentGuard.canPresent(from: vc) else { return }
        let sourceWord = sourceIsFriendsOnly ? "仅好友" : "私密"
        let detail = sourceIsFriendsOnly ? "原日记仍仅好友可见，非好友看这篇时引用只显示占位。" : "原日记仍是私密，他人看这篇时引用只显示占位。"
        // 审计 r16 第 16 项：改走共享确认底 sheet（原系统 UIAlertController
        // .alert，标题/正文/按钮文案一字不动）。“原日记保持私密”是 .cancel
        // 动作：点按与叉叉/遮罩/下滑关闭同义（原日记不改、本篇已公开态不变，
        // 下次打开编辑器仍会再提示；调用方 onKeepPrivate 本就是空回调）。
        var actions: [BearyConfirmSheet.Action] = []
        if sourceIsMine {
            actions.append(BearyConfirmSheet.Action(title: "一并公开原日记", style: .default) { onPublishTogether() })
        }
        actions.append(BearyConfirmSheet.Action(title: "删除引用", style: .default) { onDeleteQuote() })
        actions.append(BearyConfirmSheet.Action(title: "原日记保持私密", style: .cancel) { onKeepPrivate() })
        BearyConfirmSheet.show(
            from: vc,
            title: "这篇已公开的日记引用了\(sourceWord)日记",
            message: detail,
            actions: actions
        )
    }

    /// 改私密前提醒：本篇被 N 篇日记引用（N>0）时先弹确认，文案含改后口径；
    /// N=0 或拉取失败时直接放行（提醒不是门控，失败不拦切换）。
    static func confirmPrivateToggleIfQuoted(from vc: UIViewController, entryId: String, completion: @escaping (Bool) -> Void) {
        BearyAPI.shared.fetchQuoteCount(id: entryId) { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let resp):
                    if let count = resp.quoteCount, count > 0 {
                        // 审计 2026-11-02 弹窗组：异步回包时再查守卫；未过时按提醒
                        // 非门控的既有口径放行（与拉取失败同款），不把用户卡在 busy。
                        guard BearyPresentGuard.canPresent(from: vc) else { completion(true); return }
                        // 审计 r16 第 16 项：改走共享确认底 sheet（原系统
                        // UIAlertController .alert，标题/正文/按钮文案一字不动；
                        // “改私密”为危险动作红底）。叉叉/遮罩/下滑关闭与点
                        // “取消”同义（走 onDismissWithoutAction，不改态）。
                        // 原 alert 无标题，show 的 title 传空串（空标题行不占高）。
                        BearyConfirmSheet.show(
                            from: vc,
                            title: "",
                            message: "这篇日记被 \(count) 篇日记引用，改私密后这些引用将显示“该日记已设为私密”。",
                            actions: [
                                BearyConfirmSheet.Action(title: "改私密", style: .destructive) { completion(true) },
                            ],
                            onDismissWithoutAction: { completion(false) }
                        )
                    } else {
                        completion(true)
                    }
                case .failure:
                    completion(true)
                }
            }
        }
    }
}

extension BearyQuoteGate {
    /// 引用卡可见性共享判定表（第十三批第 10 项；App 先用，网页侧按同一表收）。
    /// 判定顺序（与详情／卡片／时间线原口径逐项对过）：
    /// gone → 已删除；locked → 锁定占位；正文空（去空白后）→ 有效公开则已删除、否则锁定占位；
    /// 作者本人或当前有效公开 → 全文；仅好友 → 先占位、互关确认后再补全文；其余 → 锁定占位。
    /// 与网页 quoteVisible（beary.html:1688–1696）同顺序、同终态，分叉处不硬合：
    /// 网页“无 author_id＋非公开＋有正文即显全文”是以后端裁剪为前提的形状推断，
    /// App 一律 fail-closed（作者身份只认 isMine／authorId，不凭正文反推）；
    /// 加载中／加载失败是 App 卡片异步拉取才有的态，不进本表；
    /// 时间线与个人主页不接异步互关补刷，friendsPending 在该两处即终态占位。
    /// 异步互关补刷仍由调用方接（详情 renderQuote／卡片 presentQuoteCard），
    /// 展开态忘掉（BearyQuoteExpandState.forget）只发生在终态占位分支，调用方按态处理。
    enum Visibility: Equatable {
        case full
        case deleted
        case lockedPlaceholder(locked: Bool)
        case friendsPending
    }

    /// 共享判定表（Quote 体入口；作者身份走 sourceIsMine，isMine 优先）。
    static func quoteVisibility(quote: Quote) -> Visibility {
        quoteVisibility(
            gone: quote.gone,
            locked: quote.locked,
            content: quote.content ?? "",
            isEffectivelyPublic: quote.isEffectivelyPublic,
            viewerIsAuthor: sourceIsMine(quote: quote),
            visibility: quote.visibility
        )
    }

    /// 共享判定表（分解入参入口，供只有分解字段的调用方，如卡片 presentQuoteCard；
    /// 其 isPublic 入参调用方已折算为有效公开态，见该函数注释）。
    static func quoteVisibility(gone: Bool?, locked: Bool?, content: String, isEffectivelyPublic: Bool, viewerIsAuthor: Bool, visibility: String?) -> Visibility {
        if gone == true { return .deleted }
        if locked == true { return .lockedPlaceholder(locked: true) }
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return isEffectivelyPublic ? .deleted : .lockedPlaceholder(locked: false)
        }
        if viewerIsAuthor || isEffectivelyPublic { return .full }
        if visibility == "friends" { return .friendsPending }
        return .lockedPlaceholder(locked: false)
    }

    /// 10a 定版（2026-11-02 Li 定）：仅好友来源占位——服务端在 locked 体里
    /// 透传 visibility=friends 时，非好友 viewer 走本句；好友 viewer 服务端应直传
    /// 全文而不走 locked，App 不凭本地好友关系反推（无 per-entry 好友判定接口）。
    /// visibility 缺失/其他值时回落旧两档文案（fail-closed，不漏出）。
    static func placeholderTextForQuote(publishedAt: Int?, locked: Bool, visibility: String?) -> (main: String, detail: String?) {
        if BearyVisibility.isFriendsOnlyValue(visibility) {
            return ("该日记仅好友可见", nil)
        }
        return placeholderText(publishedAt: publishedAt, locked: locked)
    }
    /// 引用占位文案（Li 最新决定：统一用“该日记已设为私密”，覆盖 2026-10-31 引用简化注释方向）：
    /// published_at 非 nil 即曾公开 → “该日记已设为私密”＋提醒句；
    /// locked 体且 published_at 为 nil 即从未公开 → “该日记未公开”（不谎称已转私密）；
    /// 非 locked 体且 published_at 缺失（旧形状/占位单篇回包）→ 曾公开与否未知，
    /// 只给主句“该日记已设为私密”、不加“已转”提醒句，绝不编造已转事实。
    static func placeholderText(publishedAt: Int?, locked: Bool) -> (main: String, detail: String?) {
        if publishedAt != nil {
            return ("该日记已设为私密", "原日记已转私密，引用内容已隐藏")
        }
        if locked {
            return ("该日记未公开", nil)
        }
        return ("该日记已设为私密", nil)
    }
}

// MARK: - 折叠行高批更新（收起锚定）

extension UITableView {

    /// 展开/收起行高批更新。展开时行高向下伸、行顶不动，走原口径。
    /// 收起时锚定折叠钮的屏幕位置：展开的 cell 可能比一屏高，用户为点「收起」
    /// 已滚进 cell 中部；行高骤缩后旧 offset 落在收起后的行之外，批更新会把
    /// 行顶贴到视口顶，日记被顶到上面。按新旧行高差同步回补 offset，与行高
    /// 伸缩同事务同 dur，钮在屏上不动、日记留在原地。
    /// - foldButtonContentY：折叠钮中心在表内容坐标系里的 Y（cell.foldButtonCenterY(in:)）。
    ///   拿不到、或行高没变矮时回落原口径。
    func performFoldHeightUpdate(collapsing: Bool, cell: UITableViewCell, at indexPath: IndexPath, foldButtonContentY: CGFloat?) {
        guard collapsing, let buttonY = foldButtonContentY else {
            performBatchUpdates(nil)
            return
        }
        let oldHeight = rectForRow(at: indexPath).height
        let newHeight = cell.systemLayoutSizeFitting(
            CGSize(width: bounds.width, height: 0),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        let delta = newHeight - oldHeight
        guard delta < -0.5, newHeight > 0 else {
            performBatchUpdates(nil)
            return
        }
        // 钮在 cell 内的相对位置不变：行高缩 delta，钮的内容坐标同向移 delta；
        // offset 跟着移，钮的屏幕位置就不动。
        let oldOffsetY = contentOffset.y
        let buttonScreenY = buttonY - oldOffsetY
        let newButtonY = buttonY + delta
        let targetOffsetY = newButtonY - buttonScreenY
        let minOffsetY = -contentInset.top
        let maxOffsetY = contentSize.height + delta - bounds.height + contentInset.bottom
        let clampedTargetY = min(max(targetOffsetY, minOffsetY), max(maxOffsetY, minOffsetY))
        let targetOffset = CGPoint(x: 0, y: clampedTargetY)
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState], animations: {
            self.performBatchUpdates(nil, completion: { _ in
                // 兜底：若批更新内系统又动了 offset，这里一次复位（与目标一致时 no-op）。
                self.contentOffset = targetOffset
            })
            self.contentOffset = targetOffset
        })
    }

    /// 泛型出队：identifier 与 cell 类型一一对应，取不到同类型时新建一个同类型 cell 兜底，不崩。
    /// 审计 §一-4：五处 `as!` 强转收敛于此；注册点与类型当前一致，正常路径仍是复用池出队。
    func dequeueReusableCell<T: UITableViewCell>(ofType type: T.Type, withIdentifier identifier: String, for indexPath: IndexPath) -> T {
        if let cell = dequeueReusableCell(withIdentifier: identifier, for: indexPath) as? T {
            return cell
        }
        return T(style: .default, reuseIdentifier: identifier)
    }
}

// MARK: - 游标翻页累积去重（可复用资源第十六批第 8 项）

/// 游标翻页三处（标签页 / 回收站 / 盲盒池）累积时的同款去重：返回 items 里 id 未见过的项，
/// id 为空（nil）的项照常返回；新 id 记进 seen。调用方按自己的口径把“空 id”折成 nil
/// （盲盒把 "" 也当空；标签只把 nil 当空；回收站 id 非空）。
/// 游标推导与满页递归各留自己的——三处守卫刻意不同（回收站账号／鉴权代际、盲盒页数上限＋
/// 合格数目标、标签页去重过滤），不抽通用递归驱动。
enum BearyCursorPageLoad {
    static func fresh<Item>(_ items: [Item], id: (Item) -> String?, seen: inout Set<String>) -> [Item] {
        var out: [Item] = []
        out.reserveCapacity(items.count)
        for item in items {
            guard let itemId = id(item) else {
                out.append(item)
                continue
            }
            guard !seen.contains(itemId) else { continue }
            seen.insert(itemId)
            out.append(item)
        }
        return out
    }
}

// MARK: - 在途写落盘（数据同步审阅 #7）
// 删除与改资料的在途写落盘：确认／保存开始时记一笔，落定（收到服务端
// 回包）时清掉；被杀或断网时记录留着，下次启动／回前台续传（删除）
// 或进页恢复填回（改资料）。与 #3 的 outbox 是两套独立存储：删除要
// 按条续传＋404/409 算成功，改资料是整份文字快照、按基线比对恢复，
// 两者语义不同；各支基于 main 独立开，合入后可统一，本支不依赖 #3。

/// 磁盘小文件读写（DM 待发文件同款：Application Support 下按账号分文件，
/// JSON 编解码、原子写；读失败按缺失处理，不抛错）。
private enum BearyInflightPersistIO {
    static func fileURL(name: String, accountId: Int) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        }
        return base.appendingPathComponent("\(name)_\(accountId).json")
    }

    static func save<T: Encodable>(_ value: T, name: String, accountId: Int) {
        guard let url = fileURL(name: name, accountId: accountId),
              let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func load<T: Decodable>(_ type: T.Type, name: String, accountId: Int) -> T? {
        guard let url = fileURL(name: name, accountId: accountId),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func remove(name: String, accountId: Int) {
        guard let url = fileURL(name: name, accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// 删除在途落盘：确认删除即记一笔，收到回包再清。被杀／断网时记录留着，
/// 下次启动或回前台逐条重发 DELETE；404（.notFound）／409（已在回收站）
/// 都算删了，清条并做界面清理；传输层失败（.network）／鉴权失效／5xx
/// 保留记录并停链，等下次再续；其余确定性失败清条（行已回滚，用户在
/// 界面可重删）。同一账号同时多条按记入顺序串行续传。
enum BearyPendingDelete {
    struct Record: Codable {
        var entryId: String
        var accountId: Int
        var atMs: Int
    }

    private static let fileName = "beary_pending_delete"
    private static var resuming = false

    static func record(entryId: String, accountId: Int) {
        var list = load(accountId: accountId)
        guard !list.contains(where: { $0.entryId == entryId }) else { return }
        list.append(Record(entryId: entryId, accountId: accountId, atMs: Int(Date().timeIntervalSince1970 * 1000)))
        BearyInflightPersistIO.save(list, name: fileName, accountId: accountId)
    }

    static func clear(entryId: String, accountId: Int) {
        var list = load(accountId: accountId)
        list.removeAll { $0.entryId == entryId }
        if list.isEmpty {
            BearyInflightPersistIO.remove(name: fileName, accountId: accountId)
        } else {
            BearyInflightPersistIO.save(list, name: fileName, accountId: accountId)
        }
    }

    static func load(accountId: Int) -> [Record] {
        return BearyInflightPersistIO.load([Record].self, name: fileName, accountId: accountId) ?? []
    }

    /// 续传：当前账号的未落定删除逐条重发。cleanup 在某条确认删了之后
    /// 调（调用方按 id 摘行＋清缓存）；主线程调用，链内串行。
    static func resume(cleanup: @escaping (String) -> Void) {
        guard !resuming, let accountId = SessionManager.shared.currentUser?.id else { return }
        let list = load(accountId: accountId)
        guard !list.isEmpty else { return }
        resuming = true
        resumeNext(list, accountId: accountId, cleanup: cleanup)
    }

    private static func resumeNext(_ remain: [Record], accountId: Int, cleanup: @escaping (String) -> Void) {
        guard let first = remain.first else {
            resuming = false
            return
        }
        let rest = Array(remain.dropFirst())
        BearyAPI.shared.deleteEntry(id: first.entryId) { result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    clear(entryId: first.entryId, accountId: accountId)
                    cleanup(first.entryId)
                    resumeNext(rest, accountId: accountId, cleanup: cleanup)
                case .failure(let err):
                    if isAlreadyDeleted(err) {
                        clear(entryId: first.entryId, accountId: accountId)
                        cleanup(first.entryId)
                        resumeNext(rest, accountId: accountId, cleanup: cleanup)
                    } else if isRetryLater(err) {
                        resuming = false
                    } else {
                        clear(entryId: first.entryId, accountId: accountId)
                        resumeNext(rest, accountId: accountId, cleanup: cleanup)
                    }
                }
            }
        }
    }

    /// 404 不存在／409 已在回收站：服务端态已是“删了”，算成功。
    private static func isAlreadyDeleted(_ err: APIError) -> Bool {
        switch err {
        case .notFound:
            return true
        case .http(let status, _):
            return status == 404 || status == 409
        case .server(_, let status):
            return status == 409
        default:
            return false
        }
    }

    /// 稍后再续：传输层失败、鉴权失效、取消、5xx——记录保留，停链等下次。
    private static func isRetryLater(_ err: APIError) -> Bool {
        switch err {
        case .network, .unauthorized, .authFailure, .cancelled:
            return true
        case .http(let status, _):
            return (500...599).contains(status)
        case .server(_, let status):
            return status.map { (500...599).contains($0) } ?? false
        default:
            return false
        }
    }
}

/// 改资料在途落盘：保存开始时记一份文字快照（名字／用户名／签名＋改动
/// 标记＋提交前基线），不记图片 dataURL；只有保存成功才清。进页时若
/// 服务端基线仍等于记录时的基线，把未同步的文字填回输入框并提示；
/// 基线已变（别处已改过）则丢弃记录，不覆盖新值。一次只留最新一份。
enum BearyPendingProfileEdit {
    struct Record: Codable {
        var displayName: String
        var handle: String
        var signature: String
        var nameChanged: Bool
        var handleChanged: Bool
        var signatureChanged: Bool
        var baseDisplayName: String
        var baseHandle: String
        var baseSignature: String
        var accountId: Int
        var atMs: Int
    }

    private static let fileName = "beary_pending_profile_edit"

    static func record(_ record: Record) {
        BearyInflightPersistIO.save(record, name: fileName, accountId: record.accountId)
    }

    static func load(accountId: Int) -> Record? {
        return BearyInflightPersistIO.load(Record.self, name: fileName, accountId: accountId)
    }

    static func clear(accountId: Int) {
        BearyInflightPersistIO.remove(name: fileName, accountId: accountId)
    }
}

// MARK: - 防重复点按节流（TapThrottle）
// 导航 0.8s 点按节流与 2 处 5s 首拉节流共用：判过＋记时只此一处。
// 点按入口各持一个实例（各页导航分开计时）；首拉两处的时间戳归首拉成功
// 逻辑所有，只读判过，不在此记时。看图 0.8s 节流已收进共享
// presentImageViewer 内部（BearyEntryImageViewerViewController 持表），不在此转。
final class TapThrottle {
    private var lastFireAt: Date?

    /// 距上次放行不足 interval 时返回 false（调用方直接 return / return false）；
    /// 否则记下此刻并返回 true。
    func tryFire(interval: TimeInterval) -> Bool {
        let now = Date()
        if let last = lastFireAt, now.timeIntervalSince(last) < interval { return false }
        lastFireAt = now
        return true
    }

    /// 只读判过：距 last 不足 interval 时为 true（不记时，供首拉节流用，
    /// 其时间戳由加载成功处维护）。
    static func isThrottled(since last: Date?, interval: TimeInterval) -> Bool {
        guard let last = last else { return false }
        return Date().timeIntervalSince(last) < interval
    }
}

// MARK: - 未登录加载拦截（DM 聊天／DM 会话列表／好友列表三处同形三联共用）

extension UIViewController {

    /// 加载前未登录拦截：停下拉刷新、调登录门。返回 true 表示已拦截，调用方直接 return。
    /// 三处原先各写一份 guard 块（收下拉刷新＋onRequireLogin＋return），收成一处；
    /// 收刷新走调用方传入的闭包（各页自定义下拉刷新收法不同，见 endCustomPullRefresh）。
    func requireLoginOrEndRefreshing(endRefreshing: () -> Void, onRequireLogin: (() -> Void)?) -> Bool {
        guard SessionManager.shared.isLoggedIn else {
            endRefreshing()
            onRequireLogin?()
            return true
        }
        return false
    }
}

// MARK: - 空态 label（六处手写空态的共用接线）
//
// 五件套：14 档＋BearyColors.gray＋居中＋0 行＋默认隐藏；各页只留自己的文案与字号。
// 14 档是默认字号（DMChat／PlusPage 现行值）；字号不同的页传 font
// （TagPicker／LocationPicker 传 smallBodyFont 15 档、Snapshot 传 secondaryFont 13 档、
// ProfilePhotos 传 15 档 scaled）。adjustsFontForContentSizeCategory 统一 true
// （14 档两处与 ProfilePhotos 现行值；其余三处此前没设，字体值不变，只跟随系统
// 字号档实时变）。PlusPage 的“暂无发放记录”是条件创建即显，传 isHidden: false
// （并由工厂居中，原先是默认左对齐，见 PR 说明）。
enum BearyEmptyLabel {
    static func make(text: String? = nil, font: UIFont? = nil, isHidden: Bool = true) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = font ?? BearyDynamicType.buttonRegularFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.textAlignment = .center
        label.numberOfLines = 0
        label.text = text
        label.isHidden = isHidden
        return label
    }
}
