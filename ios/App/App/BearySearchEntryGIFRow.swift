import UIKit

// O-2 拆分：搜索行内联 GIF 覆盖层持有者（自 BearySearchViewController.swift 纯搬移，零行为变化）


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
