import UIKit

// O-2 拆分：搜索行内联 GIF 覆盖层持有者（自 BearySearchViewController.swift 纯搬移，零行为变化）

// MARK: - 图片失败重试槽位（日记首图用；用户头像已改走 BearyAvatarView）
//
// 首图加载与重试已走共享 bearyFeedLoadImage／bearyFeedPerformRetry
// （BearyDiaryCardCell.swift 的 BearyFeedRetryButton），本页不再自带
// BearySearchImageRetry 小类与 imageRetryHolders 表；重试态（目标图／URL／
// BlurUp 标志）存在重试钮自身上，随行摘除而丢弃。形态（用户定）不变：
// 纯图标 icon_refresh 24pt，无背景无描边，ink 色，44×44 居中压图；
// 仅失败态亮重试图标，点它重新加载，成功后图标消失。
// 代次守卫不需要：load 只在建行与点重试时调，两次调用严格串行（重试钮只在
// 失败后才可见、在途时不可点）；bearySetImage／bearySetImageWithBlurUp 自身
// 已有同 URL 守卫（在途重配直接返回）、换图取消旧任务、取消回调不进 onFailure、
// 回包按当前 URL 比对丢弃——旧类的 generation 挡不住任何共享层已挡住的情况。
// blurUp: true 与 #2183（图片去转圈）改走 BlurUp 后的 load() 同口径。

/// 搜索行内联 GIF 覆盖层持有者（卡片同款，标题＋正文各一）：行弱引用，
/// 行离栈／释放后由 pruneDetachedEntryGIFRows 剪掉。
final class BearySearchEntryGIFRow {

    weak var row: UIButton?
    let body = BearyInlineGIFOverlay()
    let title = BearyInlineGIFOverlay()

    init(row: UIButton) {
        self.row = row
    }
}
