import UIKit

// O-2 拆分：UICollectionView 数据源与代理（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

extension BearyProfilePhotosViewController: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        // 体验检查第 11 项：照片按月份分节，末尾一节只在翻页失败或
        // 翻页加载中时存在（重试入口／三点脚部共用一节，下标即照片节数）。
        return photoSections.count + ((photosPageLoadFailed || photosFooterLoadingShown) ? 1 : 0)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        if section == photosRetrySectionIndex, photosPageLoadFailed || photosFooterLoadingShown {
            return 1
        }
        guard section < photoSections.count else { return 0 }
        return photoSections[section].count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if indexPath.section == photosRetrySectionIndex, photosPageLoadFailed || photosFooterLoadingShown {
            guard let footerValue = collectionView.dequeueReusableCell(withReuseIdentifier: "BearyProfilePhotosLoadMoreFooterCell", for: indexPath) as? BearyProfilePhotosLoadMoreFooterCell else {
                return UICollectionViewCell()
            }
            footerValue.configure(isLoading: photosFooterLoadingShown && !photosPageLoadFailed)
            footerValue.onRetry = { [weak self] in self?.retryNextPage() }
            return footerValue
        }
        guard let cellValue = collectionView.dequeueReusableCell(withReuseIdentifier: "BearyProfilePhotoCell", for: indexPath) as? BearyProfilePhotoCell else {
            return UICollectionViewCell()
        }
        guard photoSourceIsCurrent, let index = flatIndex(for: indexPath) else {
            cellValue.discardPhoto()
            return cellValue
        }
        let item = presentation.items[index]
        cellValue.configure(imageKey: item.imageKey, index: index + 1, photoID: item.id) { [weak self] in
            self?.photoSourceIsCurrent == true
        }
        bindPrintDate(cellValue, at: indexPath)
        return cellValue
    }

    func renewPrintDates() {
        guard isViewLoaded else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.photoSourceIsCurrent else { return }
            for case let cell as BearyProfilePhotoCell in self.collectionView.visibleCells {
                guard let path = self.collectionView.indexPath(for: cell) else { continue }
                self.bindPrintDate(cell, at: path)
            }
        }
    }

    private func bindPrintDate(_ cellValue: BearyProfilePhotoCell, at indexPath: IndexPath) {
        guard let source = photoSource, source.isCurrent, let index = flatIndex(for: indexPath) else { return }
        let item = presentation.items[index]
        guard cellValue.configuredPhotoID == item.id else { return }
        let startsDay = printDay(for: item.entry).flatMap { day -> Int? in
            if indexPath.item > 0, printDay(for: presentation.items[index - 1].entry) == day { return nil }
            return day
        }
        let date = item.entry.createdAt.map {
            BearyLocalizedDate.yearMonthDayString(from: Date(millisecondsSince1970: $0), timeZone: item.entry.diaryCalendar.timeZone)
        }
        let id = item.id
        let ticket = source.ticketOnly
        let intent = BearyReviewDateIntent(generation: photosGeneration, id: id, day: BearyReviewDateIntent.civil(item.entry))
        cellValue.configurePrint(day: startsDay, date: date) { [weak self, weak cellValue, weak source] in
            guard let self, let cellValue, let source, self.presentedViewController == nil,
                  ticket.isCurrent, source === self.photoSource, self.photosGeneration == intent.generation,
                  self.photoSourceIsCurrent, let path = self.collectionView.indexPath(for: cellValue),
                  let flat = self.flatIndex(for: path), self.presentation.pages.matches(id, at: flat),
                  cellValue.configuredPhotoID == id, cellValue.configuredImageKey == id.imageKey,
                  let entry = self.currentPhotoEntry(id), let open = self.onOpenEntry,
                  intent.accepts(sameSource: ticket.isCurrent && source === self.photoSource,
                                 current: self.photosGeneration, occurrence: cellValue.configuredPhotoID, row: entry) else { return false }
            self.detailPhotoID = id
            open(entry)
            return true
        }
    }

    private func printDay(for entry: Entry) -> Int? {
        guard let ms = entry.createdAt, ms > 0 else { return nil }
        return entry.diaryCalendar.component(.day, from: Date(millisecondsSince1970: ms))
    }

    func printedMonth(_ section: Int) -> NSAttributedString {
        let month = photoSections[section]
        let line = NSMutableAttributedString(string: month.title, attributes: [
            .font: BearyDynamicType.reviewExcerptTitleFont(), .foregroundColor: BearyColors.ink,
        ])
        let count = String(format: NSLocalizedString("profile.photos.count_title", comment: ""), month.count)
        line.append(NSAttributedString(string: "   " + count, attributes: [
            .font: BearyDynamicType.captionFont(), .foregroundColor: BearyColors.gray,
        ]))
        return line
    }
    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        if kind == UICollectionView.elementKindSectionFooter {
            guard let footer = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "BearyProfilePhotosEndFooter", for: indexPath) as? BearyProfilePhotosEndFooterView else {
                return UICollectionReusableView()
            }
            footer.configureEnd()
            return footer
        }
        guard kind == UICollectionView.elementKindSectionHeader,
              indexPath.section < photoSections.count,
              let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "BearyProfilePhotosMonthHeader", for: indexPath) as? BearyProfilePhotosMonthHeaderView else {
            return UICollectionReusableView()
        }
        header.configure(title: printedMonth(indexPath.section))
        return header
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> CGSize {
        guard section < photoSections.count else { return .zero }
        // UI 审查二轮第 27 项：节头最小 36，按标题实测高长（上下各留 8）；
        let textHeight = printedMonth(section).boundingRect(
            with: CGSize(width: max(collectionView.bounds.width - BearySpace.lg * 2, 0), height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height.rounded(.up)
        return CGSize(width: collectionView.bounds.width, height: max(36, textHeight + 16))
    }

    /// 到底结束标记只挂最后一月节：无更多页、有照片、且不在失败／加载脚部态时亮。
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, referenceSizeForFooterInSection section: Int) -> CGSize {
        guard section == photoSections.count - 1, !photosValue.isEmpty,
              !photosHasMore, !photosPageLoadFailed, !photosFooterLoadingShown else { return .zero }
        return CGSize(width: collectionView.bounds.width, height: BearyLoadMoreFooterView.height)
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        if indexPath.section == photosRetrySectionIndex, photosPageLoadFailed || photosFooterLoadingShown {
            // 加载中三点走共享脚部 height；失败重试格保持 44。
            let height: CGFloat = (photosFooterLoadingShown && !photosPageLoadFailed) ? BearyLoadMoreFooterView.height : 44
            return CGSize(width: collectionView.bounds.width, height: height)
        }
        // 横向扣 48：原 40 + 16 = 56 与布局对不上（本页 sectionInset 左右各 16，合计 32）。
        let side = bearyGridSide(width: collectionView.bounds.width, fallbackWidth: view.bounds.width, horizontalDeduction: 48)
        return CGSize(width: side, height: (side * 1.12).rounded(.down) + ReviewPrintCaption.height)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if let printCell = cell as? BearyProfilePhotoCell { bindPrintDate(printCell, at: indexPath) }
        // 只看最后一月节末项；尾部重试节的出现不触发自动翻页。
        guard !photoSections.isEmpty else { return }
        let lastSection = photoSections.count - 1
        if indexPath.section == lastSection, indexPath.item == photoSections[lastSection].count - 1 {
            fetchNextPageIfNeeded()
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        // 月份分节后重试节下标即照片节数（photosRetrySectionIndex），
        // 不再是写死的 section 1。
        if indexPath.section == photosRetrySectionIndex, photosPageLoadFailed {
            retryNextPage()
            return
        }
        // 失败格点按只重试本格图片，不进灯箱（灯箱是成功图的另一条路）。
        guard photoSourceIsCurrent,
              let cell = collectionView.cellForItem(at: indexPath) as? BearyProfilePhotoCell,
              let id = cell.configuredPhotoID, cell.configuredImageKey == id.imageKey,
              let index = flatIndex(for: indexPath), presentation.pages.matches(id, at: index),
              currentPhotoEntry(id) != nil else { return }
        if cell.isFailed {
            cell.retryLoading()
            return
        }
        presentLightbox(id: id, originFrame: cell.printFrame, thumbnail: cell.displayedThumbnail)
    }
}
