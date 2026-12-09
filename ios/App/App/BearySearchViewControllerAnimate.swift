import UIKit

// O-2 拆分：入场动画＋分区头（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    /// 审计三轮 09：入场终值按业务状态恢复——已举报行终值 0.6（置灰数值不动），
    /// 其余行终值 1；否则新批入场动画会把置灰抹掉。
    func entranceTargetAlpha(forEntryId entryId: String?) -> CGFloat {
        guard let entryId = entryId, BearyReportedStore.isReported(entryId: entryId) else { return 1 }
        return 0.6
    }

    func animateResultRows(query: String, newEntryIds: [String]? = nil) {
        let isNewBatch = lastResultQuery != query
        // 快路只在同批且调用方给了本批新行 key 时走；新批一律全量。
        var fastEntryIds: [String]? = nil
        var nextKeys: Set<String> = []
        if isNewBatch == false, let entryIds = newEntryIds {
            fastEntryIds = entryIds
        } else {
            for entryId in rowEntryIds {
                nextKeys.insert("entry:" + entryId)
            }
        }
        if UIAccessibility.isReduceMotionEnabled {
            lastResultQuery = query
            if let fastEntryIds = fastEntryIds {
                lastResultRowKeys.formUnion(fastEntryIds.map { "entry:" + $0 })
            } else {
                lastResultRowKeys = nextKeys
            }
            return
        }
        if isNewBatch {
            // 审计：新批错峰延迟封顶 0.24s（此前 48 行末行约 1.41s＋0.26s，与同批分支同口径）。
            let rowViews: [UIView] = entryButtons
            for (index, rowView) in rowViews.enumerated() {
                // 审计三轮 09：终值按业务状态恢复，已举报行 0.6、其余行 1。
                let targetAlpha: CGFloat = index < entryButtons.count && index < rowEntryIds.count
                    ? entranceTargetAlpha(forEntryId: rowEntryIds[index]) : 1
                rowView.alpha = 0
                rowView.transform = CGAffineTransform(translationX: 0, y: 8)
                let delay = min(Double(index) * 0.03, 0.24)
                UIView.animate(withDuration: BearyMotion.normal, delay: delay, options: .curveEaseOut, animations: {
                    rowView.alpha = targetAlpha
                    rowView.transform = .identity
                })
            }
        } else {
            // 同批（5-20 / 6-6 / 6-9）：按行身份 key 查视图，不按下标配对；
            // 仅新行错峰滑入（alpha + y+8、0.26s、0.03 步进封顶 0.24s，与新批同口径），
            // 已有行不动；查表不到（nil 跳过行）即跳过，不会把动画落到旧行。
            // 新旧区分走 lastResultRowKeys（Profile animatedRowIds 同款集合口径），
            // 故 6-9 不需“无法区分则不加”的兜底：区分在静态上已证实。
            var order = 0
            let staggerIn: (UIView, CGFloat) -> Void = { rowView, targetAlpha in
                rowView.alpha = 0
                rowView.transform = CGAffineTransform(translationX: 0, y: 8)
                let delay = min(Double(order) * 0.03, 0.24)
                order += 1
                UIView.animate(withDuration: BearyMotion.normal, delay: delay, options: .curveEaseOut, animations: {
                    rowView.alpha = targetAlpha
                    rowView.transform = .identity
                })
            }
            if let fastEntryIds = fastEntryIds {
                for entryId in fastEntryIds {
                    let key = "entry:" + entryId
                    if lastResultRowKeys.contains(key) == false, let rowView = entryRowById[entryId] {
                        staggerIn(rowView, self.entranceTargetAlpha(forEntryId: entryId))
                    }
                }
            } else {
                for entryId in rowEntryIds {
                    let key = "entry:" + entryId
                    if !lastResultRowKeys.contains(key), let rowView = entryRowById[entryId] {
                        staggerIn(rowView, self.entranceTargetAlpha(forEntryId: entryId))
                    }
                }
            }
        }
        lastResultQuery = query
        if let fastEntryIds = fastEntryIds {
            lastResultRowKeys.formUnion(fastEntryIds.map { "entry:" + $0 })
        } else {
            lastResultRowKeys = nextKeys
        }
    }

    /// 第十一轮 05（短期）：进程常驻内存 MB（task_info），供分页追加的耗时日志
    /// 对照行数看内存增长趋势；精确值以 Instruments Allocations 为准。
    func searchResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Double(info.resident_size) / 1024 / 1024
    }

    /// 分区头：网页 .srch-sec——13 bold gray、padding 12/6/4。
    func makeSectionHeader(title: String) -> UIView {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.scaledFont(for: UIFont.boldSystemFont(ofSize: 13)) // beary-lint: allow
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.text = title
        wrap.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -16),
            label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -4),
        ])
        return wrap
    }
}
