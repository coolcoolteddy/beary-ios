import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// O-2 拆分：编辑器键盘（自 BearyComposerViewController.swift 纯搬移，零行为变化）

extension BearyComposerViewController {

    // MARK: - 键盘


    /// 2026-10-29 第 28 项：焦点切换时（键盘已在上、无键盘通知）立即做最小滚动修正；
    /// 键盘刚弹出时的修正走 applyKeyboard 动画完成回调（inset 落定后再算，不与
    /// 系统自动 caret 滚动打架；已在位时修正为 no-op）。
    func textViewDidBeginEditing(_ textView: UITextView) {
        // Restore the real typing viewport before keyboard/focus layout begins.
        // This only retires the sticker shelf and its pending work, not placed art.
        if textView === headlineField || textView === self.textView { stampBoard.closeForTextInput() }
        if textView === headlineField {
            headlineDidBeginEditing()
            return
        }
        lastFocusedComposerInput = .body
        if currentKeyboardHeight > 0 && canApplyKeyboardLayout() {
            // 键盘动画在途时不另起一路滚动：系统 caret 滚动＋键盘 inset
            // 动画＋本回调三路抢偏移正是闪回的来源之一；只记 pending，
            // 由 applyKeyboard 完成回调统一做一次带键盘曲线的修正。
            if keyboardAnimationInFlight {
                pendingFocusScrollAfterKeyboard = true
                return
            }
            _ = scrollFocusedFieldIntoView(animated: BearyMotion.animated(true))
        }
    }

    // 标题行已去掉：ensureTitleRowVisibleOnEntry（进页拉回）已整段删除，
    // 不再为不存在的标题行做进页滚动；焦点滚动只剩正文 caret 口径（见下）。
    // 2026-11-01：标题行已退出滚动口径（点标题只聚焦、不滚动），
    // 焦点滚动只剩正文口径（见 scrollFocusedFieldIntoView）。

    /// 可见性滚动留白：目标离可视区顶的距离（2026-10-30 滚动留白口径，
    /// 贴边改留白；已完整可见时仍不动）。
    private static let focusVisibleTopMargin: CGFloat = 16

    /// 2026-10-29 第 28 项：只滚到刚好让焦点框完整可见的最小滚动——焦点框在可视区
    /// 上方时上滚到其顶离可视区顶留 16pt（绝不顶出顶部），在可视区下方时下滚到其底恰贴
    /// 键盘顶；已完整可见时不动。109 改口径（见函数内注释）：焦点框改取正文帧
    /// 本身（不再取 caretRect），可视底不再减键盘 inset；目标偏移 clamp 到
    /// 内容合法范围。
    /// duration/curveRaw 非空时按给定键盘曲线做动效（applyKeyboard 完成
    /// 回调专用）；否则走默认 UIView 动画。animated:false 的瞬时修正是
    /// 闪回的另一来源——键盘动画刚把内容顶上去，完成回调又无动效地
    /// 把偏移改回去，看起来就是“上滑后闪回来”，故此处不再有无动效修正。
    /// 返回值：是否实际动了外层偏移（标题聚焦的默认滚动抵消逻辑凭它判定 no-op）。
    func scrollFocusedFieldIntoView(animated: Bool, duration: TimeInterval? = nil, curveRaw: UInt? = nil) -> Bool {
        // 109：输入时去掉外层自动上滑。根因两处重复计算（2026-10-31 真机报
        // “输入上滑就看不到光标和打的文字”）：
        // ① 旧口径以 caretRect（内层 textView 内容坐标，长文时内层已滚动）
        //    直接换算到外层 contentView——内层滚动被重复计入外层偏移，
        //    长文末行时外层被多滚一段，正文整体被顶出顶栏上方，光标与
        //    正在打的字随之出可视区。
        // ② 外层 scrollView 底已锚工具栏顶（工具栏底锚键盘顶，即滚动区帧底
        //    本就在键盘上方），旧口径又在可视底再减一份 contentInset.bottom
        //    （= 键盘高），可视底被低估约一个键盘高——正文帧底恒被判定
        //    “在可视区下方”，键盘弹起完成回调几乎每次都触发一次外层上滑。
        // 修法（只改本函数，不动键盘 inset 动画、可见性三态、字数圆环等）：
        // 外层只负责“正文帧本身是否在可视区内”，光标在帧内的可见性交
        // 给内层 textView 自身滚动（isScrollEnabled=true、高度封顶在键盘
        // 上方，系统标准 caret 滚动只在打到帧内可视区外时动内层）。
        // 正常输入时正文帧恒在可视区内 → 本函数 no-op，外层不再上滑，
        //    光标与文字始终留在帧内可见；手动把外层滑走后，焦点/键盘
        //    事件仍按帧顶/帧底最小量把帧拉回可视区，不丢光标。
        // 2026-11-01 Li 定：标题聚焦不滚动——本函数只守正文，
        // 标题为焦点方时直接返回 false（键盘完成回调、焦点回调
        // 走到这里都不再为标题动外层偏移）。
        guard !headlineField.isFirstResponder else { return false }
        let fieldFrameInContent: CGRect
        if textView.isFirstResponder {
            // textView 是 contentStack 的 arranged 子视图：frame 在 contentStack
            // 坐标系内，经 superview 换算到 contentView 才是外层滚动的坐标口径；
            // 不直接用 caretRect，避免内层滚动被重复计入外层偏移。
            fieldFrameInContent = contentView.convert(textView.frame, from: textView.superview ?? contentView)
        } else {
            return false
        }
        let topInset = scrollView.contentInset.top
        let bottomInset = scrollView.contentInset.bottom
        let visibleTop = scrollView.contentOffset.y + topInset
        // 滚动区帧底已在键盘上方（底锚工具栏顶），可视底不再减键盘 inset；
        // bottomInset 只保留在下方 maxY 合法范围计算里，不参与可见判定。
        let visibleBottom = scrollView.contentOffset.y + scrollView.bounds.height
        var targetY = scrollView.contentOffset.y
        if fieldFrameInContent.minY < visibleTop {
            targetY = fieldFrameInContent.minY - topInset - Self.focusVisibleTopMargin
        } else if fieldFrameInContent.maxY > visibleBottom {
            targetY = fieldFrameInContent.maxY - scrollView.bounds.height
        } else {
            return false
        }
        let minY = -topInset
        let maxY = max(minY, scrollView.contentSize.height + bottomInset - scrollView.bounds.height)
        targetY = min(max(targetY, minY), maxY)
        // 2pt 死区：目标与现偏移差不到 2pt 时不动，防键盘帧微变、
        // 内层 caret 微移引发的反复微跳（视觉上也是闪）。
        if abs(targetY - scrollView.contentOffset.y) < 2 { return false }
        if animated, let duration = duration, let curveRaw = curveRaw {
            let options = UIView.AnimationOptions(rawValue: curveRaw << 16)
            UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState], animations: {
                self.scrollView.setContentOffset(CGPoint(x: self.scrollView.contentOffset.x, y: targetY), animated: false)
            })
        } else if animated {
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: targetY), animated: BearyMotion.animated(true))
        } else {
            // 仅内部调用方明确要求时才瞬时改（现行调用方已全部改为动效，
            // 本分支保留作兜底，不再是键盘路径的默认行为）。
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: targetY), animated: false)
        }
        return true
    }

    // 只有用户接管外层滚动才废弃原位。正文和标题有各自的滚动区。
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        keyboardSavedContentOffset = nil
    }

    @objc func keyboardWillShow(_ notification: Notification) {
        BearyLog.debug(tag: "Diag", message: "composer-keyboard-willShow")
        applyKeyboard(notification, showing: true)
    }

    @objc func keyboardWillHide(_ notification: Notification) {
        applyKeyboard(notification, showing: false)
    }

    @objc func keyboardWillChangeFrame(_ notification: Notification) {
        // 旋转、表情/听写键盘高度变化、悬浮键盘拖动只发 WillChangeFrame，不发 WillShow：
        // 同一套 inset 计算跟随最终帧；出现时与 WillShow 同值、beginFromCurrentState 保证幂等，不叠加；
        // 键盘收起时最终帧在屏外，算出的高度为 0，与 WillHide 一致。
        applyKeyboard(notification, showing: true)
    }

    /// 52 批收键盘：点编辑器空白处收键盘（手势挂在 scrollView 上；正文区点按由下方代理排除，不干扰聚焦）。
    @objc func dismissKeyboardTap() {
        view.endEditing(true)
    }

    /// 手势代理：落在正文 textView（含占位 label 子视图）内的点按
    /// 不触发收键盘，交给输入框正常聚焦/选区；其余空白与控件点按照常收键盘
    /// （cancelsTouchesInView=false，控件自身点按不受影响）。
    /// 109：标题输入框（headlineField）点按同样排除，见函数内分支。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === toolbarDismissTap && toolbarEditor != nil { return false }
        if let touchedView = touch.view, touchedView.isDescendant(of: textView) || touchedView === textView {
            return false
        }
        // 109：标题输入框点按同样不触发收键盘，交给输入框正常聚焦。
        if let touchedView = touch.view, touchedView.isDescendant(of: headlineWrap) || touchedView === headlineField {
            return false
        }
        // 标签浮条点选插入 #标签、撤销条点按要保键盘接着写，不收；
        // 图片条/meta 行（地点/天气/标签）/工具栏/顶栏点按都收键盘
        // （2026-12-21 Li 定：点地点或其他地方键盘自动收起），
        // cancelsTouchesInView=false 原点按照常开选择器。
        if let touchedView = touch.view, touchedView.isDescendant(of: transientBarContainer) {
            return false
        }
        return true
    }

    private func canApplyKeyboardLayout() -> Bool {
        return !keyboardPageSuspended && !toolbarReanchoredForDismiss
            && !isBeingDismissed && !isMovingFromParent
            && parent?.isBeingDismissed != true && navigationController?.isBeingDismissed != true
            && viewIfLoaded?.window != nil && viewIfLoaded?.isHidden == false
    }

    private func ownsKeyboardTransition(_ ticket: UInt64) -> Bool {
        return keyboardTransitionTicket == ticket && keyboardAnimationInFlight && canApplyKeyboardLayout()
    }

    // 离页、分栏隐藏或退场冻结后，即使同一实例回来且高度相同，旧回调也不能恢复执行。
    func invalidateKeyboardTransition() {
        keyboardTransitionTicket &+= 1
        keyboardAnimationInFlight = false
        lastAppliedKeyboardHeight = -1
        pendingFocusScrollAfterKeyboard = false
        keyboardSavedContentOffset = nil
        if !isBeingDismissed && !toolbarReanchoredForDismiss {
            currentKeyboardHeight = 0
            keyboardVisible = false
        }
    }

    func applyKeyboard(_ notification: Notification, showing: Bool) {
        var height: CGFloat = 0
        if !showing { weatherKeyboardScreenFrame = nil }
        if showing {
            if let userInfo = notification.userInfo {
                if let frameValue = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue {
                    weatherKeyboardScreenFrame = frameValue.cgRectValue
                    let frame = view.convert(frameValue.cgRectValue, from: nil)
                    // iPad 浮动键盘：键盘框底未贴到视图底边时，底部并未被遮挡，
                    // 旧口径 view 底减键盘顶会把键盘下方的空隙也算成遮挡，工具栏
                    // 被多顶一截；只有键盘贴底（框底到达或超出视图底边）时，才按
                    // 旧口径算遮挡高度，贴底键盘行为与现行一致；1pt 容差防浮点
                    // 舍入把贴底误判成浮动（真浮动悬空都是几十 pt 以上的间隙）。
                    if frame.maxY >= view.bounds.maxY - 1 {
                        height = max(0, view.bounds.maxY - frame.minY)
                    } else {
                        height = 0
                    }
                }
            }
        }
        var duration: TimeInterval = 0.25
        var curveRaw: UInt = 0
        if let userInfo = notification.userInfo {
            if let d = userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double {
                duration = d
                if d > 0 { lastKeyboardAnimationDuration = d }
            }
            if let c = userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber {
                curveRaw = c.uintValue
            }
        }
        // 键盘跟随是例外：减动效也保留系统时长与键盘同步升起，
        // 时长归零会让工具栏比键盘先到位错一拍（动效续查 2026-12-18）。
        // 先冻结再去重。退场取消时保留最新通知目标，不把未布局的高度记作已完成。
        if !canApplyKeyboardLayout() {
            invalidateKeyboardTransition()
            if isBeingDismissed || toolbarReanchoredForDismiss {
                currentKeyboardHeight = height
                keyboardVisible = showing && height > 0
            }
            return
        }
        // WillShow / WillChangeFrame 只合并同一目标。A 已落定、B 在途时，回到 A 是新一步。
        if height == currentKeyboardHeight && (keyboardAnimationInFlight || height == lastAppliedKeyboardHeight) {
            return
        }
        keyboardTransitionTicket &+= 1
        let ticket = keyboardTransitionTicket
        keyboardAnimationInFlight = true
        // 编辑器批第 5 项：键盘高度存属性供 updateTextViewHeight 封顶扣减。
        currentKeyboardHeight = height
        // 2026-10-29 第 28 项：弹出跃迁（此前不可见 → 现在有高度）时保存原位；
        // 帧变化不重复保存；收起时在同一动画周期内恢复原位（clamp 到收起后的
        // 合法范围；键盘显示期间用户主动拖动后快照作废、不恢复）。
        let wasVisible = keyboardVisible
        let isHiding = !showing || height == 0
        if isHiding { pendingFocusScrollAfterKeyboard = false }
        if showing && height > 0 && !wasVisible {
            keyboardSavedContentOffset = scrollView.contentOffset
            keyboardVisible = true
        } else if isHiding && wasVisible {
            keyboardVisible = false
            // .onDrag 的收起通知也可能在拖动开始的同一轮送达。
            if scrollView.isDragging { keyboardSavedContentOffset = nil }
        }
        // 2026-11-01：标题抵消逻辑已随标题滚动链删除，弹出前原位
        // 不再单独取一份；收起恢复仍走 keyboardSavedContentOffset 原逻辑。
        let options = UIView.AnimationOptions(rawValue: curveRaw << 16)
        UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState], animations: { [weak self] in
            guard let self = self, self.ownsKeyboardTransition(ticket) else { return }
            // 2026-11-10 审计 A3：不再手动加键盘底 inset——scrollView 底已锚
            // 工具栏顶、工具栏底锚 keyboardLayoutGuide 顶，滚动区帧底本就在
            // 键盘上方；再加一份等于键盘高的底 inset 只会多出一段空白可滚
            // 区、指示条上抬。contentInset.bottom / scrollIndicatorInsets.bottom
            // 恒为 0（contentInsetAdjustmentBehavior = .never，系统也不补）。
            // 封顶重算走同一键盘曲线；layoutIfNeeded 使高度约束变化随键盘动画走，
            // 而非下一布局帧跳变。
            // 6-3 例外：本 layoutIfNeeded 在键盘动画内、duration/curve 均取键盘通知，
            // 属系统曲线同步，保留不重写（不要当作通用约束动画口径扩散）。
            // 审计 7-9：先布局、再算高——工具栏底锚 keyboardLayoutGuide，键盘帧变后
            // 须先跑一轮 layoutIfNeeded 让滚动区帧落到新高，updateTextViewHeight 读到的
            // scrollView.bounds.height 才是新视口高；旧顺序（先算高、后布局）读到旧高，
            // 正文先按旧高撑开、下一布局帧再缩回。曲线/时长不动，两次 layoutIfNeeded
            // 同在键盘动画块内、随同一曲线走。
            self.view.layoutIfNeeded()
            guard self.ownsKeyboardTransition(ticket) else { return }
            self.updateTextViewHeight()
            guard self.ownsKeyboardTransition(ticket) else { return }
            self.view.layoutIfNeeded()
            guard self.ownsKeyboardTransition(ticket) else { return }
            // 2026-11-16 跳动审计第三批第 3 条：收起恢复并进同一动画周期——
            // 按收起后合法范围 clamp 弹出前存的旧位置，随键盘动画一起回位，
            // 不再在完成回调里另起一段动画（收起时内容先跟布局走、动画结束
            // 后再动一次，就是报的“又移动一次”）。键盘显示期间用户主动拖过，
            // 快照已在 scrollViewWillBeginDragging 里作废，这里不恢复。
            if isHiding, let saved = self.keyboardSavedContentOffset {
                self.keyboardSavedContentOffset = nil
                let minY = -self.scrollView.contentInset.top
                let maxY = max(minY, self.scrollView.contentSize.height + self.scrollView.contentInset.bottom - self.scrollView.bounds.height)
                let restoredY = min(max(saved.y, minY), maxY)
                if abs(restoredY - self.scrollView.contentOffset.y) >= 2 {
                    self.scrollView.setContentOffset(CGPoint(x: self.scrollView.contentOffset.x, y: restoredY), animated: false)
                }
            }
            // 64 包反馈修（第 13 项）：不再给 textView 内层加键盘底 inset——旧代码内外两层
            // 同加 keyboardHeight，空态下内层可视高 =  bounds 高 − 键盘高成负值，caret
            // 可见性计算退化、contentOffset 自己往上跳（占位 label 随之下滑），即 Li 报的
            // “什么都没写也会往上滑一下”。滚动区帧底已在键盘上方，内层 inset
            // 是冗余的；去掉后空态 caret 本就在可视区内，打开与空态 contentOffset 全程不动，
            // 长文 caret 仍走系统标准 caret 可见滚动（只在用户打到可视区外时动）。
        }, completion: { [weak self] finished in
            guard let self = self, self.ownsKeyboardTransition(ticket) else { return }
            self.keyboardAnimationInFlight = false
            // 当前动画被打断时允许同高通知重试，不能以先前完成的 A 代替本次 A。
            guard finished else {
                self.lastAppliedKeyboardHeight = -1
                return
            }
            if showing && height > 0 {
                self.lastAppliedKeyboardHeight = height
            } else if isHiding {
                self.lastAppliedKeyboardHeight = -1
            }
            // 2026-10-31：inset 落定后的修正只做一次、且一律带键盘曲线
            // 动效——旧代码这里是 animated:false 的瞬时修正，键盘动画刚
            // 把内容顶上去、完成回调又无动效改回去，就是“上滑后闪回来”。
            // 2026-11-16 跳动审计第三批第 3 条：收起恢复已并进键盘动画
            // 本身（见动画块），完成回调不再另起一段滚动；这里只剩弹出
            // 后的焦点滚动消化。
            if !isHiding {
                // 光标已在可视区时 scrollFocused 内部 no-op；键盘在途
                // 中点按记下的 pending 在此统一消化，只做一次。
                self.pendingFocusScrollAfterKeyboard = false
                // 2026-11-01：标题抵消与守卫复查已随标题滚动链删除；
                // 标题为焦点方时 scrollFocusedFieldIntoView 直接返回 false，
                // 这里只剩正文路径。
                _ = self.scrollFocusedFieldIntoView(animated: BearyMotion.animated(true), duration: duration, curveRaw: curveRaw)
            }
        })
    }

    // MARK: - 通用


    /// 关编辑器后仍可见的 toast：挂在 presenting 方视图上（网页 toast 在页面层、
    /// 不随编辑器关闭而消失的等价处理），调用方随后走 onCancelled 关闭本页。
    /// 若无 presenting 方（如已被 dismiss），退回本页 toast。落点由组件按
    /// 呈现方实际 chrome 算：呈现方是 Chrome 容器时落 FAB／底栏之上，
    /// 其他呈现方（详情等）落 -32。
    func showToastAfterClose(message: String) {
        if let parent = presentingViewController {
            BearyToast.show(in: parent.view, message: message)
        } else {
            showToast(message: message)
        }
    }

    func showAlert(message: String) {
        // 原 alert 无标题，底 sheet 标题传空（只显说明＋按钮，不另起文案）。
        BearyConfirmSheet.show(from: self, title: "", message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("common.confirm", comment: ""), style: .default),
        ])
    }
}
