import UIKit
import MapKit
import CoreLocation

// O-2 拆分：UITableViewDataSource / Delegate（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

extension BearyDiaryMapViewController {

    func numberOfSections(in tableView: UITableView) -> Int {
        return diaryMapSections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard mapSource.isCurrent else { return 0 }
        if let selected = selectedGroup { return selected.entries.count }
        // 纯本地直接显示（Li 2026-12-16）：加载中不出骨架行。
        // 未选中时 main 区是地点列表（每行一地点）；无组时 0 行——空态
        // 只走状态行那一句（2026-12-01 改版：删掉与状态行重复的空态卡片）。
        if groups.isEmpty { return 0 }
        return listedGroups.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard mapSource.isCurrent else { return nil }
        if let selected = selectedGroup { return String(format: NSLocalizedString("map.group_header_format", comment: ""), selected.key, selected.count) }
        return nil
    }

    /// 选中组时 main 区头：标题（组名＋篇数）旁给「所有地点」返回入口；
    /// 未选中与其他区走默认标题头（返回 nil 即用 titleForHeaderInSection）。
    /// r17-m3：点地图标记选中某地点组时，对应地点标题立即高亮（墨色
    /// 加粗），帮助视线从地图接到列表；选中态在，标题高亮就在，组切走
    /// 即恢复默认标题头。
    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard mapSource.isCurrent, diaryMapSections.indices.contains(section), diaryMapSections[section] == .main, let selected = selectedGroup else { return nil }
        let container = UIView()
        container.backgroundColor = BearyReviewPaper.page
        let titleLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.titleBoldFont(), color: BearyColors.ink, lines: 0, alignment: .natural, lineBreakMode: .byWordWrapping)
        titleLabel.accessibilityTraits.insert(.header)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.text = String(format: NSLocalizedString("map.group_header_format", comment: ""), selected.key, selected.count)
        let backButton = UIButton(type: .system)
        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 16), for: .normal)
        backButton.tintColor = BearyColors.ink
        backButton.setTitle(NSLocalizedString("map.all_places", comment: ""), for: .normal)
        backButton.titleLabel?.numberOfLines = 0
        backButton.bearyAddPressFeedback()
        backButton.setTitleColor(BearyColors.ink, for: .normal)
        backButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        backButton.titleLabel?.adjustsFontForContentSizeCategory = true
        backButton.accessibilityLabel = NSLocalizedString("map.all_places", comment: "")
        backButton.addTarget(self, action: #selector(didTapShowAllLocations), for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [titleLabel, backButton])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.spacing = BearySpace.sm
        let vertical = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            || tableView.bounds.width < 350 || backButton.intrinsicContentSize.width > tableView.bounds.width * 0.4
        row.axis = vertical ? .vertical : .horizontal
        row.alignment = vertical ? .leading : .center
        backButton.setContentCompressionResistancePriority(vertical ? .defaultHigh : .required, for: .horizontal)
        container.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: BearySpace.lg),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -BearySpace.lg),
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: BearySpace.sm),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -BearySpace.sm),
            backButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            backButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        // 组头自适应高：长地名／大字号多行不截断（标题上下各 8，
        // 单行时约 44，与旧写死高一致）。
        return UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, estimatedHeightForHeaderInSection section: Int) -> CGFloat {
        return 44
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard mapSource.isCurrent else { return UITableViewCell() }
        if let selected = selectedGroup {
            guard selected.entries.indices.contains(indexPath.row) else { return UITableViewCell() }
            let cell = tableView.dequeueReusableCell(withIdentifier: "DiaryMapCell", for: indexPath)
            cell.selectionStyle = .none
            let entry = selected.entries[indexPath.row]
            var config = reviewMapConfiguration(for: cell, group: false)
            cell.accessibilityLabel = nil
            let title = (entry.title ?? "").trimmed
            if !title.isEmpty {
                // 标题里的记号同样转回熊脸附件（与卡片标题同款）。
                config.attributedText = BearyText.inlineAttributedText(from: title, font: config.textProperties.font, color: config.textProperties.color, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
            } else {
                let body = (entry.content ?? "").trimmed
                if body.isEmpty {
                    // 无标题无正文（纯图篇）：主行用日期占位，不留空行
                    // 像坏行；副行只剩地点（下方 secondary 组装时去重）。
                    if let created = entry.createdAt, created > 0 {
                        config.text = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: created, timeZone: entry.diaryTimeZone) ?? BearyDiaryCardCell.feedTimeString(ms: created, timeZone: entry.diaryTimeZone)
                    } else {
                        config.text = BearyLocationDisplay.display(entry: entry) ?? ""
                    }
                } else {
                    // 先全文渲染再取前 24 个可见字：记号已是单个附件格，
                    // 不会在记号中间截断（先截 24 字再渲染会把记号切一半、原文露出）。
                    // 按字素簇取前 24 字再换算 UTF-16 长度：原生 Emoji（代理对、
                    // ZWJ 序列、旗帜、肤色修饰）按整个可见字符计，不会被切一半。
                    let bodyParagraph = NSMutableParagraphStyle()
                    bodyParagraph.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
                    let rendered = BearyText.inlineAttributedText(from: body, font: config.textProperties.font, color: config.textProperties.color, paragraphStyle: bodyParagraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
                    let prefixLength = rendered.string.prefix(24).utf16.count
                    config.attributedText = rendered.attributedSubstring(from: NSRange(location: 0, length: prefixLength))
                }
            }
            var secondary = ""
            // 主行已用日期占位时副行不再重复日期，只留地点。
            let primaryIsDate = (entry.title ?? "").trimmed.isEmpty
                && (entry.content ?? "").trimmed.isEmpty
            if !primaryIsDate, let created = entry.createdAt, created > 0 {
                secondary = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: created, timeZone: entry.diaryTimeZone) ?? BearyDiaryCardCell.feedTimeString(ms: created, timeZone: entry.diaryTimeZone)
            }
            if let line = BearyLocationDisplay.display(entry: entry) {
                // 2026-11-14 存经纬度：有坐标的篇按当前语言重取位置行，解析出后只刷该行。
                let shown = (entry.id.flatMap { selectedEntryDisplayLines[$0] }) ?? line
                secondary = secondary.isEmpty ? shown : "\(secondary) · \(shown)"
                resolveSelectedEntryDisplayLine(for: entry)
            }
            config.secondaryText = secondary.nilIfEmpty
            cell.contentConfiguration = config
            if let printCell = cell as? BearyReviewMapCell {
                bindReviewMapPrint(to: printCell, entry: entry)
            }
            return cell
        }
        // 未选中：地点列表行——地点名＋篇数，点行与点地图标记进同一组日记。
        // 编码失败的行留在原位，行内标出状态：暂时失败可点按重试，
        // 未定位仍可点进日记；行不搬组，异步回包不再推走下方内容。
        guard listedGroups.indices.contains(indexPath.row) else { return UITableViewCell() }
        let cell = tableView.dequeueReusableCell(withIdentifier: "DiaryMapGroupCell", for: indexPath)
        cell.selectionStyle = .none
        let group = listedGroups[indexPath.row]
        var config = reviewMapConfiguration(for: cell, group: true)
        // 2026-11-14 存经纬度：有坐标的组按当前语言重取过展示名时用它，否则用组键（存量文本）。
        config.text = groupDisplayNames[group.id] ?? group.key
        if transientFailedGroups.contains(where: { $0.id == group.id }) {
            config.secondaryText = NSString.localizedStringWithFormat(NSLocalizedString("map.group_row.locate_failed_format", comment: "") as NSString, group.count) as String
        } else if pendingGeocodeGroupIds.contains(group.id) {
            config.secondaryText = NSString.localizedStringWithFormat(NSLocalizedString("map.group_row.locating_format", comment: "") as NSString, group.count) as String
        } else if unlocatedGroups.contains(where: { $0.id == group.id }) {
            config.secondaryText = NSString.localizedStringWithFormat(NSLocalizedString("map.group_row.unlocated_format", comment: "") as NSString, group.count) as String
        } else {
            config.secondaryText = NSString.localizedStringWithFormat(NSLocalizedString("books.count", comment: "") as NSString, group.count) as String
        }
        cell.contentConfiguration = config
        if transientFailedGroups.contains(where: { $0.id == group.id }) {
            // 暂时失败行点按是重试编码、不是进列表：箭头换重试图标，
            // 不撒谎。
            cell.accessoryType = .none
            let retryIcon = UIImageView(image: BearyIconImages.image(named: "icon_refresh", pointSize: 16))
            retryIcon.tintColor = BearyColors.gray
            retryIcon.isAccessibilityElement = false
            cell.accessoryView = retryIcon
        } else {
            cell.accessoryType = .none
            cell.accessoryView = BearyReviewMapCell.arrow()
        }
        return cell
    }

    /// 新行淡入的复用兜底：滚动中新露出的行 alpha 落终值，
    /// 不把上一行淡入未跑完的残值带进新行（淡入只作用于淡入
    /// 开始时已可见的行）。
    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        cell.contentView.alpha = 1
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        if let selected = selectedGroup {
            guard indexPath.row < selected.entries.count else { return }
        } else {
            guard indexPath.row < listedGroups.count else { return }
        }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard mapSource.isCurrent else { return }
        if let selected = selectedGroup {
            guard indexPath.row < selected.entries.count else { return }
            // r17-m3：记住进入详情的地点组 ID 与列表位置、该组篇快照；
            // 返回时在 viewWillAppear 当场消费恢复（只读返回保留选中组
            // 与列表位置）；详情有改动时容器扇出的 regroup 也会消费，
            // 旗标只生效一次。按 id 记，不按 key（同名不同区 key 会撞）。
            returnGroupId = selected.id
            returnTableOffset = tableView.contentOffset
            returnGroupEntryIds = selected.entries.compactMap { $0.id }
            pendingMapReturnRestore = true
            // 新一次进入详情：旧恢复的异步补设（若有在途）随代次作废。
            returnRestoreGeneration += 1
            let id = selected.entries[indexPath.row].id
            let generation = returnRestoreGeneration
            let openCurrent = { [weak self] in
                guard let self, generation == self.returnRestoreGeneration,
                      let row = self.selectedGroup?.entries.first(where: { $0.id == id }),
                      let current = self.mapSource.project([row]).first else { return }
                self.onOpenEntry?(current)
            }
            // 底部弹窗盖着导航栈：先收起 sheet 再进详情，否则详情会被
            // 盖在 sheet 下面看不见；返回时 viewDidAppear 按
            // listSheetWasOpenBeforeDetail 重新弹出。
            if presentedViewController === listSheetViewController {
                listSheetWasOpenBeforeDetail = true
                dismissListSheet(completion: openCurrent)
            } else {
                openCurrent()
            }
        } else {
            // 地点列表行：与点地图标记同一入口（selectGroup），进同一组日记。
            // 暂时失败的行点按重试整轮编码：缓存组仍即时成图，代次换代后
            // 旧链丢弃；不做单组链（会与在途整轮链抢代次与标记）。
            guard indexPath.row < listedGroups.count else { return }
            let group = listedGroups[indexPath.row]
            if transientFailedGroups.contains(where: { $0.id == group.id }) {
                regroupAndGeocode()
            } else {
                selectGroup(group)
            }
        }
    }
}
