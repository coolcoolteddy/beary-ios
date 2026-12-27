import UIKit

/// Root of a presented reading list. A single Close button, never a synthetic Back + Close pair.
final class BearyReviewDayViewController: UITableViewController {
    var ids: [String] = []
    var resolve: ((String) -> Entry?)?
    var open: ((String) -> Void)?
    var place: ((Entry) -> String?)?

    func refreshPlaces() {
        guard isViewLoaded, !ids.isEmpty else { return }
        for cell in tableView.visibleCells {
            cell.contentConfiguration = nil
            cell.accessibilityLabel = nil
        }
        UIView.performWithoutAnimation { tableView.reloadData() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearyReviewPaper.apply(to: self)
        BearyReviewPaper.keepTopClear(tableView)
        tableView.separatorStyle = .none
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 116
        tableView.cellLayoutMarginsFollowReadableWidth = true
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "page")
        let close = BearyButton.closeButton()
        close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: BearyMotion.animated(true)) },
                        for: .touchUpInside)
        navigationItem.leftBarButtonItem = UIBarButtonItem(customView: close)
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss(animated: BearyMotion.animated(true))
        return true
    }

    func withdraw() {
        title = nil
        ids.removeAll()
        resolve = nil
        place = nil
        open = nil
        guard isViewLoaded else { return }
        tableView.layer.removeAllAnimations()
        for cell in tableView.visibleCells {
            cell.contentConfiguration = nil
            cell.accessibilityLabel = nil
        }
        tableView.reloadData()
        if presentedViewController == nil, !isBeingDismissed {
            navigationController?.dismiss(animated: false)
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { ids.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "page", for: indexPath)
        cell.backgroundColor = .clear
        cell.contentConfiguration = nil
        cell.accessibilityTraits = .button
        guard ids.indices.contains(indexPath.row), let entry = resolve?(ids[indexPath.row]) else { return cell }
        let time = entry.createdAt.map {
            BearyLocalizedDate.timeStringPadded(from: Date(millisecondsSince1970: $0), timeZone: entry.diaryCalendar.timeZone)
        }
        let context = [time, place?(entry)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let title = entry.title?.trimmed ?? ""
        let body = entry.content?.trimmed ?? ""
        let summary = title.isEmpty ? String(body.prefix(160)) : title
        var config = UIListContentConfiguration.subtitleCell()
        config.text = summary.isEmpty ? context : summary
        config.textProperties.font = BearyDynamicType.reviewExcerptTitleFont()
        config.textProperties.numberOfLines = 3
        config.textProperties.color = BearyColors.ink
        config.secondaryText = summary.isEmpty ? nil : context
        config.secondaryTextProperties.font = BearyDynamicType.secondaryFont()
        config.secondaryTextProperties.numberOfLines = 0
        config.secondaryTextProperties.color = BearyColors.gray
        config.textToSecondaryTextVerticalPadding = BearySpace.sm
        config.directionalLayoutMargins = NSDirectionalEdgeInsets(top: BearySpace.lg, leading: BearySpace.lg,
                                                                   bottom: BearySpace.lg, trailing: BearySpace.lg)
        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard ids.indices.contains(indexPath.row), !isBeingDismissed,
              navigationController?.isBeingDismissed == false else { return }
        let id = ids[indexPath.row]
        guard resolve?(id) != nil, let open else { withdraw(); return }
        dismiss(animated: BearyMotion.animated(true)) { open(id) }
    }
}
