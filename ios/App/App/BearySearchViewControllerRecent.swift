import UIKit

// O-2 拆分：最近搜索（含桶迁移）（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    /// 未登录桶升级迁移（一次性、幂等，仅未登录态）：旧单键与旧 guest 桶仍有
    /// 记录时，把旧记录并入 local 桶后（去重、上限 8 条），清旧键；旧记录不擅自
    /// 删除——合并后才清键，local 桶已有记录时旧记录排在桶记录之后。登录态不调用，
    /// 未登录记录永不进入账号桶。
    func migrateLegacyToGuestBucketIfNeeded() {
        guard SessionManager.shared.currentUser?.id == nil else { return }
        let legacy = UserDefaults.standard.stringArray(forKey: legacyRecentSearchesKey) ?? []
        let oldGuest = UserDefaults.standard.stringArray(forKey: oldGuestRecentSearchesKey) ?? []
        guard !legacy.isEmpty || !oldGuest.isEmpty else { return }
        var merged = UserDefaults.standard.stringArray(forKey: localRecentSearchesKey) ?? []
        for item in legacy + oldGuest where !merged.contains(item) {
            merged.append(item)
        }
        if merged.count > 8 {
            merged = Array(merged.prefix(8))
        }
        UserDefaults.standard.set(merged, forKey: localRecentSearchesKey)
        UserDefaults.standard.removeObject(forKey: legacyRecentSearchesKey)
        UserDefaults.standard.removeObject(forKey: oldGuestRecentSearchesKey)
    }

    /// Q9 最近搜索：读本机记录，重建标题 + 行；点行直接搜（不走服务端）。
    func loadRecentSearches() -> [String] {
        migrateLegacyToGuestBucketIfNeeded()
        return UserDefaults.standard.stringArray(forKey: recentSearchesKey) ?? []
    }

    func recordRecentSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return }
        var list = loadRecentSearches().filter { $0 != trimmed }
        list.insert(trimmed, at: 0)
        if list.count > 8 {
            list = Array(list.prefix(8))
        }
        UserDefaults.standard.set(list, forKey: recentSearchesKey)
    }

    /// A9（第 22 轮）：最近搜索改增量刷新——已显示行复用原视图，不重建、
    /// 不重播；只建新露出的行（新行走回收站同款错峰滑入），只删不再显示
    /// 的行；整块淡入只在整区由隐藏变可见时播一次，展开／收起不再闪现。
    func renderRecentSearches() {
        let terms = loadRecentSearches()
        if terms.isEmpty {
            for view in recentStack.arrangedSubviews {
                recentStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            recentButtons = []
            recentTermButtons = [:]
            recentHeaderRow = nil
            recentExpandButton = nil
            recentWrap.isHidden = true
            recentWrap.alpha = 1
            return
        }
        let wasHidden = recentWrap.isHidden
        let staggerEnabled = UIAccessibility.isReduceMotionEnabled == false
        // 标题行只建一次，复用（清除钮目标与热区随行保留）。
        if recentHeaderRow == nil {
            recentHeaderRow = makeRecentHeaderRow()
        }
        if let headerRow = recentHeaderRow,
           recentStack.arrangedSubviews.contains(where: { $0 === headerRow }) == false {
            recentStack.insertArrangedSubview(headerRow, at: 0)
        }
        // R13 (c)：默认只展最近 3 条，展开后看全部；上限 8 条不变，每条仍 44pt。
        let visibleTerms = isRecentSearchesExpanded ? terms : Array(terms.prefix(3))
        // 不再显示的词条行摘掉（收起时多出的 3 条、被新搜索顶掉的旧条）。
        for (term, button) in recentTermButtons where visibleTerms.contains(term) == false {
            recentStack.removeArrangedSubview(button)
            button.removeFromSuperview()
            recentTermButtons[term] = nil
        }
        // 按新顺序落位：已显示行只移位不重建；新露出的行新建并错峰滑入。
        var staggerIndex = 0
        for (index, term) in visibleTerms.enumerated() {
            if let existing = recentTermButtons[term] {
                if let current = recentStack.arrangedSubviews.firstIndex(where: { $0 === existing }),
                   current != index + 1 {
                    recentStack.removeArrangedSubview(existing)
                    recentStack.insertArrangedSubview(existing, at: index + 1)
                }
                continue
            }
            let button = makeRecentTermButton(term: term)
            recentTermButtons[term] = button
            recentStack.insertArrangedSubview(button, at: index + 1)
            // 首次出现（整区刚由隐藏变可见）时整块淡入已覆盖新行，此处直设终值，
            // 不叠加错峰；展开时整区已在屏上，新行才错峰滑入。
            if staggerEnabled && wasHidden == false {
                let delay = min(Double(staggerIndex) * 0.03, 0.24)
                button.alpha = 0
                button.transform = CGAffineTransform(translationX: 0, y: 6)
                UIView.animate(withDuration: BearyMotion.normal, delay: delay, options: .curveEaseOut, animations: {
                    button.alpha = 1
                    button.transform = .identity
                }, completion: nil)
            }
            staggerIndex += 1
        }
        recentButtons = visibleTerms.compactMap({ recentTermButtons[$0] })
        // R13 (c)：超过 3 条时加展开/收起钮（与词条同款 44pt 行），点按只改展示。
        if terms.count > 3 {
            if recentExpandButton == nil {
                recentExpandButton = makeRecentExpandButton()
            }
            if let expandButton = recentExpandButton {
                expandButton.setTitle(isRecentSearchesExpanded ? "收起最近搜索" : "展开最近搜索", for: .normal)
                expandButton.accessibilityLabel = isRecentSearchesExpanded ? "收起最近搜索" : "展开最近搜索"
                if recentStack.arrangedSubviews.contains(where: { $0 === expandButton }) == false {
                    recentStack.addArrangedSubview(expandButton)
                }
            }
        } else if let expandButton = recentExpandButton,
                  recentStack.arrangedSubviews.contains(where: { $0 === expandButton }) {
            recentStack.removeArrangedSubview(expandButton)
            expandButton.removeFromSuperview()
            recentExpandButton = nil
        }
        recentWrap.isHidden = false
        // 整块淡入只在整区由隐藏变可见时播一次；已在屏上时不动 alpha，
        // 已显示行不闪现。
        if wasHidden {
            if staggerEnabled {
                recentWrap.alpha = 0
                UIView.animate(withDuration: BearyMotion.micro, animations: {
                    self.recentWrap.alpha = 1
                })
            } else {
                recentWrap.alpha = 1
            }
        } else {
            recentWrap.alpha = 1
        }
    }

    func makeRecentHeaderRow() -> UIView {
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "最近搜索"
        titleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold)) // beary-lint: allow
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.gray
        // A7：一键清除入口（标题行右侧弱化文字钮；只清当前桶记录（登录为账号桶、未登录为 local 桶），
        // 记录机制与 8 条上限不动；清除后同步重建本区，无记录时整区隐藏）。
        // 113：钮改 BearyHit44Button（视觉帧不动，热区扩到 44）+ 标题行用
        // BearySearchRecentHeaderRow 转发扩后热区，行高不撑高。
        let clearButton = BearyHit44Button(type: .system)
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.setTitle("清除", for: .normal)
        clearButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13)) // beary-lint: allow
        clearButton.titleLabel?.adjustsFontForContentSizeCategory = true
        clearButton.setTitleColor(BearyColors.gray, for: .normal)
        clearButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 8, bottom: 6, right: 8) // beary-lint: allow
        clearButton.addTarget(self, action: #selector(clearRecentSearchesTapped), for: .touchUpInside)
        clearButton.bearyAddPressFeedback()
        clearButton.accessibilityLabel = "清除最近搜索"
        let headerSpacer = UIView()
        headerSpacer.translatesAutoresizingMaskIntoConstraints = false
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let headerRow = BearySearchRecentHeaderRow(arrangedSubviews: [titleLabel, headerSpacer, clearButton])
        headerRow.clearButton = clearButton
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        return headerRow
    }

    /// 最近搜索词条行（与展开/收起钮同款 44pt 行）。
    func makeRecentTermButton(term: String) -> UIButton {
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(term, for: .normal)
        button.setTitleColor(BearyColors.ink, for: .normal)
        button.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 15)) // beary-lint: allow
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.backgroundColor = BearyColors.surface2
        button.layer.cornerRadius = BearyCorners.single
        button.layer.masksToBounds = true
        button.contentHorizontalAlignment = .left
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpacing.wideHorizontalInset, bottom: 0, right: BearySpacing.wideHorizontalInset)
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.accessibilityLabel = "搜索" + term
        button.addTarget(self, action: #selector(recentSearchTapped(_:)), for: .touchUpInside)
        button.bearyAddPressFeedback()
        return button
    }

    /// 最近搜索展开/收起钮（与词条同款 44pt 行）。
    func makeRecentExpandButton() -> UIButton {
        let expandButton = UIButton(type: .custom)
        expandButton.translatesAutoresizingMaskIntoConstraints = false
        expandButton.setTitle(isRecentSearchesExpanded ? "收起最近搜索" : "展开最近搜索", for: .normal)
        expandButton.setTitleColor(BearyColors.ink, for: .normal)
        expandButton.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 15)) // beary-lint: allow
        expandButton.titleLabel?.adjustsFontForContentSizeCategory = true
        expandButton.backgroundColor = BearyColors.surface2
        expandButton.layer.cornerRadius = BearyCorners.single
        expandButton.layer.masksToBounds = true
        expandButton.contentHorizontalAlignment = .left
        expandButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpacing.wideHorizontalInset, bottom: 0, right: BearySpacing.wideHorizontalInset)
        expandButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        expandButton.accessibilityLabel = isRecentSearchesExpanded ? "收起最近搜索" : "展开最近搜索"
        expandButton.addTarget(self, action: #selector(toggleRecentSearchesExpanded), for: .touchUpInside)
        expandButton.bearyAddPressFeedback()
        return expandButton
    }

    /// R13 (c)：展开/收起最近搜索，只改展示，不改存储；复用已有行，只增删变化的词条，高度变化一次协调布局。
    @objc func toggleRecentSearchesExpanded() {
        isRecentSearchesExpanded.toggle()
        updateRecentSearchesExpanded()
    }

    /// 展开/收起只动变化的词条行，不重建整区、不重播整区淡入。
    func updateRecentSearchesExpanded() {
        let terms = loadRecentSearches()
        // 行未建好、词条不足、整区隐藏或行数对不上时，回落到全量重建。
        let expectedCurrentCount = isRecentSearchesExpanded ? 3 : terms.count
        guard terms.count > 3,
              !recentWrap.isHidden,
              let expandButton = recentExpandButton,
              let expandIndex = recentStack.arrangedSubviews.firstIndex(of: expandButton),
              recentButtons.count == expectedCurrentCount else {
            renderRecentSearches()
            return
        }
        let applyChange = {
            if self.isRecentSearchesExpanded {
                // 只补展开后新增的词条，依次插在展开/收起钮之前，顺序不变。
                var insertIndex = expandIndex
                for term in terms.dropFirst(3) {
                    let button = self.makeRecentTermButton(term: term)
                    self.recentStack.insertArrangedSubview(button, at: insertIndex)
                    insertIndex += 1
                    self.recentButtons.append(button)
                }
            } else {
                // 只摘展开后多出的词条，保留前 3 条与标题行。
                for button in self.recentButtons.dropFirst(3) {
                    self.recentStack.removeArrangedSubview(button)
                    button.removeFromSuperview()
                }
                self.recentButtons = Array(self.recentButtons.prefix(3))
            }
            expandButton.setTitle(self.isRecentSearchesExpanded ? "收起最近搜索" : "展开最近搜索", for: .normal)
            expandButton.accessibilityLabel = self.isRecentSearchesExpanded ? "收起最近搜索" : "展开最近搜索"
        }
        if UIAccessibility.isReduceMotionEnabled {
            applyChange()
            view.layoutIfNeeded()
        } else {
            applyChange()
            UIView.animate(withDuration: BearyMotion.normal, animations: {
                self.view.layoutIfNeeded()
            })
        }
    }

    @objc func recentSearchTapped(_ sender: UIButton) {
        guard let term = sender.title(for: .normal), !term.isEmpty else { return }
        searchField.text = term
        updateClearButtonVisibility()
        searchDebouncer.cancel()
        runSearch(query: term)
    }

    /// A7：一键清除最近搜索（当前桶：登录为账号桶、未登录为 local 桶），随后同步重建本区。
    @objc func clearRecentSearchesTapped() {
        UserDefaults.standard.removeObject(forKey: recentSearchesKey)
        isRecentSearchesExpanded = false
        renderRecentSearches()
    }
}
