import UIKit

// O-2 拆分：折叠（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

extension BearyDiaryCardCell {

    // MARK: - 折叠（首页实测溢出，各保各的）

    /// F5：只按行判定折叠——实测行数：≤6 行摘按钮（网页 pruneFolds 同口径；
    /// 网页 .txt-fold 10.5em ÷ 1.6 行高 ≈ 6 行）。展示审计 G4-07：
    /// 旧 300 字前置门槛已去掉，短文超 6 行也折叠（规范：超 6 行折叠＋展开全文）。
    /// 行高取实测（17pt、正文统一行距段落样式），不硬编码 pitch，避免字体度量偏差。
    func measuredFoldOverflow(contentWidth: CGFloat) -> Bool {
        guard !isLockFoamActive else { return false }
        let fullText = currentEntry?.content ?? ""
        if fullText.isEmpty || contentWidth <= 0 { return false }
        // 折叠量算与显示同字号（仅表情放大时也用放大字号量，缓存键带字号）。
        let foldCacheKey = "\(currentEntry?.id ?? "")|\(Int(contentWidth.rounded()))|\(currentBodyFontSize)|\(traitCollection.preferredContentSizeCategory.rawValue)|\(fullText.count)|\(fullText.hashValue)"
        if let cached = foldOverflowCache[foldCacheKey] { return cached }
        let full = attributedBody(fullText, fontSize: currentBodyFontSize)
        let fullHeight = full.boundingRect(
            with: CGSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
        let singleHeight = attributedBody("X", fontSize: currentBodyFontSize).boundingRect(
            with: CGSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
        if singleHeight <= 0 { return false }
        // lineSpacing 口径：行间距离只加在行与行之间，单行高不含间距；
        // 直接 full/single 会把 (n−1) 份间距算进行数（6 行量成 9 行），
        // 须按 (full + spacing) / (single + spacing) 计（与 estimatedCardHeight 同口径）。
        let spacing = BearyDynamicType.bodyLineSpacing(for: BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: currentBodyFontSize)))
        let lines = Int(ceil((fullHeight + spacing) / (singleHeight + spacing) - 0.01))
        let overflow = lines > 6
        if foldOverflowCache.count > 200 { foldOverflowCache.removeAll() }
        foldOverflowCache[foldCacheKey] = overflow
        return overflow
    }

    /// 折叠箭头旋转：点按展开/收起时与正文淡化、行高同钟 normal；
    /// configure/复用路径直设不播（防滚动中箭头自己转）。变换未变不播。
    func animateFoldArrow(expanded: Bool, animated: Bool = false) {
        let target = expanded ? CGAffineTransform(rotationAngle: CGFloat.pi) : .identity
        guard foldButton.imageView?.transform != target else { return }
        if animated, BearyMotion.animated(true) {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.foldButton.imageView?.transform = target
            }
        } else {
            foldButton.imageView?.transform = target
        }
    }

    func applyFoldVisibility(overflow: Bool, animatedArrow: Bool = false) {
        contentLabel.numberOfLines = isExpanded ? 0 : (overflow ? 6 : 0)
        if overflow {
            foldButton.isHidden = false
            foldButton.setTitle(isExpanded ? NSLocalizedString("memory.collapse", comment: "") : NSLocalizedString("common.expand_full", comment: ""), for: .normal)
            animateFoldArrow(expanded: isExpanded, animated: animatedArrow)
        } else {
            foldButton.isHidden = true
        }
    }

    func updateContentAndFold(animatedArrow: Bool = false) {
        let fullText = currentEntry?.content ?? ""
        // 上锁未揭示：正文不赋原文，空白行撑高（行数按字数估、封顶 6），泡泡替代。
        if let entry = currentEntry, BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            let rows = BearyDiaryLock.bubbleBodyFractions(content: fullText, seed: 1).count
            contentLabel.attributedText = NSAttributedString(
                string: fullText.trimmed.isEmpty
                    ? "" : BearyDiaryLock.blankLines(max(1, rows)),
                attributes: [.font: BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: currentBodyFontSize))])
            foldOverflow = false
            foldButton.isHidden = true
            contentLabel.numberOfLines = 0
            return
        }
        contentLabel.attributedText = attributedBody(fullText, fontSize: currentBodyFontSize)
        let width = contentLabel.bounds.width > 0 ? contentLabel.bounds.width : bodyColumnWidthEstimate()
        let overflow = measuredFoldOverflow(contentWidth: width)
        foldOverflow = overflow
        applyFoldVisibility(overflow: overflow, animatedArrow: animatedArrow)
    }

    /// 收起锚点：折叠钮中心在指定视图坐标系里的 Y（传表即内容坐标）。
    /// 控制器在收起时用它锚定滚动——钮在屏幕上的位置不动，日记就不被顶到上面。
    /// 钮隐藏时返回 nil，调用方回落原口径。
    func foldButtonCenterY(in view: UIView) -> CGFloat? {
        guard !foldButton.isHidden else { return nil }
        let center = CGPoint(x: foldButton.bounds.midX, y: foldButton.bounds.midY)
        return foldButton.convert(center, to: view).y
    }

    /// L21（91 包，个人主页模式）：展开/收起显示切换（标题/箭头/行数三件与 configure 原口径一致）。
    /// animated 时正文 0.22s 交叉淡入，行高由控制器 performBatchUpdates 平滑伸缩。
    func setFoldDisplay(expanded: Bool, animated: Bool) {
        guard foldApplies else { return }
        let apply = {
            self.foldButton.setTitle(expanded ? NSLocalizedString("memory.collapse", comment: "") : NSLocalizedString("common.expand_full", comment: ""), for: .normal)
            self.foldButton.imageView?.transform = expanded ? CGAffineTransform(rotationAngle: CGFloat.pi) : .identity
            self.contentLabel.numberOfLines = expanded ? 0 : 6
        }
        if animated, BearyMotion.animated(true) {
            UIView.transition(with: contentLabel, duration: BearyMotion.normal, options: .transitionCrossDissolve, animations: apply)
        } else {
            apply()
        }
    }

    @objc func foldButtonTapped() {
        if cardMode == .profile {
            onFoldToggle?()
            return
        }
        // 展开/收起单钟 normal：正文交叉淡化、箭头旋转、行高伸缩同起
        // 同长。行高不再靠 onNeedsFoldAnimation 回调（全仓无赋值、行高
        // 一直瞬跳）：cell 沿 superview 自找表（同引用卡 notify 写法），
        // 折叠前先捕获钮的内容坐标 Y 供收起锚定，切换后直接驱动行高。
        guard let entryIdValue = cellEntryId else { return }
        var tableView: UITableView?
        var ancestor = superview
        while let current = ancestor {
            if let table = current as? UITableView { tableView = table; break }
            ancestor = current.superview
        }
        let foldButtonY = tableView.flatMap { foldButtonCenterY(in: $0) }
        let collapsing = isExpanded
        if isExpanded {
            BearyDiaryCardCell.expandedEntryIds.remove(entryIdValue)
            isExpanded = false
        } else {
            BearyDiaryCardCell.expandedEntryIds.insert(entryIdValue)
            isExpanded = true
        }
        if BearyMotion.animated(true) {
            UIView.transition(with: contentLabel, duration: BearyMotion.normal,
                              options: [.transitionCrossDissolve, .allowUserInteraction], animations: {
                self.updateContentAndFold(animatedArrow: true)
            })
        } else {
            updateContentAndFold()
        }
        updateDiaryStackSpacing()
        if let tableView, let indexPath = tableView.indexPath(for: self) {
            tableView.performFoldHeightUpdate(collapsing: collapsing, cell: self,
                                              at: indexPath, foldButtonContentY: foldButtonY)
        }
        // 专家包 D 组 18-M18-02：钮题翻转读屏不自动重读，补播报展开态。
        UIAccessibility.post(notification: .announcement, argument: NSLocalizedString(isExpanded ? "settings.faq.expanded" : "settings.faq.collapsed", comment: "Fold: expanded state"))
    }
}
