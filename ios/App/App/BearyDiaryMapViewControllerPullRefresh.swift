import UIKit
import MapKit
import CoreLocation

// O-2 拆分：滚动代理＋滑到底续拉（自定义下拉刷新已删，见 fix/remove-unused-pull-refresh）

extension BearyDiaryMapViewController {

    /// 跳动审计第八轮第 1 项：用户开始拖动，旧的返回恢复即失效——
    /// 代次递增，下一轮异步补设偏移时对不上代次就丢弃，不覆盖拖动后的新位置。
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        returnRestoreGeneration += 1
    }


    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        // 广场同款：滑到离底部一屏时自动续拉下一批（脚部亮三点）；
        // 加载中／失败／无游标时守卫拦住，失败态只走脚部重试。
        guard !isLoadingMore, !isLoadingEntries, !fetchFailedWithData,
              fetchResumeBefore != nil, (fetchCapped || fetchInterrupted),
              !allEntries.isEmpty else { return }
        let remaining = tableView.contentSize.height - (scrollView.contentOffset.y + tableView.bounds.height - tableView.adjustedContentInset.bottom)
        if remaining <= tableView.bounds.height {
            loadMoreEntries()
        }
    }
}
