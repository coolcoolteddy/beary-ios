import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// O-2 拆分：编辑器引用（自 BearyComposerViewController.swift 纯搬移，零行为变化）

extension BearyComposerViewController {

    // MARK: - 引用 lite 卡（网页 diaryCardLite：头像 40 + 名 + 正文 + 图片 +






    // 卡内右上 ×（fixall-composer：卡已复用共享卡，× 在 wrap 层叠卡内）；
    // 编辑模式引用可改可删，× 同样显示）

    func buildQuoteSection() {
        quoteSection.axis = .vertical
        quoteSection.spacing = 0
        // 2-4+8-10：引用区复用共享 BearyQuoteCardView，自绘卡（圆角 14 单线框、
        // 正文 16.5、日期 14、图条高 118）已删；字号 13.5 / 图高 42 / 圆角 8 /
        // 左 3pt 线 / surface2 底随共享卡走。头像/名不加回（lite 卡去头像名口径不变）。
        // 移除钮作为外层叠加：放在 wrap 层、不进共享卡内部；编辑模式引用仍可删
        // （PUT 清 quote_id，见 didTapRemoveQuote），引用面板入口在编辑态仍锁定
        // （见工具栏守卫），不动。2026-12-21 Li 定：× 进卡内右上角、与图片删除
        // 叉同款（22pt 深色半透明圆 + 白叉，44 热区全收进卡内），卡恢复全宽；
        // 卡内容右避让 32（12 内边距 + 32 = 44，内容右缘与热区左缘齐平），来源行/正文/图条
        // 不钻到 × 圆与热区底下。
        // 编辑器内引用卡不导航：卡本身交互关闭（onTapped/onRetryTapped 均不接），
        // 移除钮是 wrap 的兄弟视图，故关卡交互不影响移除点按。
        quoteCard.isUserInteractionEnabled = false
        quoteCard.reservedTrailingWidth = 32 // beary-lint: allow
        quoteCardRemoveButton.accessibilityLabel = NSLocalizedString("composer.quote.remove", comment: "")
        quoteCardRemoveButton.accessibilityUserInputLabels = [NSLocalizedString("composer.quote.remove", comment: "")]
        let removeCircle = UIView()
        removeCircle.translatesAutoresizingMaskIntoConstraints = false
        removeCircle.backgroundColor = BearyColors.imageScrim
        removeCircle.layer.cornerRadius = 11 // beary-lint: allow
        removeCircle.layer.masksToBounds = true
        removeCircle.isUserInteractionEnabled = false
        let removeIcon = UIImageView(image: BearyIconImages.image(named: "icon_close", pointSize: 12))
        removeIcon.translatesAutoresizingMaskIntoConstraints = false
        removeIcon.tintColor = UIColor.white
        removeIcon.contentMode = .scaleAspectFit
        removeCircle.addSubview(removeIcon)
        quoteCardRemoveButton.addSubview(removeCircle)
        NSLayoutConstraint.activate([
            removeCircle.topAnchor.constraint(equalTo: quoteCardRemoveButton.topAnchor, constant: 4),
            removeCircle.trailingAnchor.constraint(equalTo: quoteCardRemoveButton.trailingAnchor, constant: -4),
            removeCircle.widthAnchor.constraint(equalToConstant: 22),
            removeCircle.heightAnchor.constraint(equalToConstant: 22),
            removeIcon.centerXAnchor.constraint(equalTo: removeCircle.centerXAnchor),
            removeIcon.centerYAnchor.constraint(equalTo: removeCircle.centerYAnchor),
            removeIcon.widthAnchor.constraint(equalToConstant: 12),
            removeIcon.heightAnchor.constraint(equalToConstant: 12),
        ])
        quoteCardRemoveButton.addTarget(self, action: #selector(didTapRemoveQuote), for: .touchUpInside)
        quoteCardRemoveButton.bearyAddPressFeedback()
        for v in [quoteSection, quoteCardWrap, quoteCard, quoteCardRemoveButton, quoteDeletedRow, quoteDeletedLabel, quoteDeletedRemoveButton, quoteUnavailableRow, quoteUnavailableLabel, quoteUnavailableRemoveButton, quoteFetchFailedRow, quoteFetchFailedLabel, quoteFetchFailedRetryButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        // 已删态行（恢复用）：灰字 + “移除”钮，默认隐藏；见 refreshQuoteSection。
        quoteDeletedRow.axis = .horizontal
        quoteDeletedRow.spacing = BearySpace.sm // beary-lint: allow
        quoteDeletedRow.alignment = .center
        quoteDeletedRow.isLayoutMarginsRelativeArrangement = true
        quoteDeletedRow.layoutMargins = UIEdgeInsets(top: 16, left: 2, bottom: 14, right: 2) // beary-lint: allow
        quoteDeletedLabel.text = BearyRepeatedCopy.quotedEntryDeleted
        quoteDeletedLabel.font = BearyDynamicType.secondaryFont()
        quoteDeletedLabel.adjustsFontForContentSizeCategory = true
        quoteDeletedLabel.textColor = BearyColors.gray
        quoteDeletedRemoveButton.setTitle(NSLocalizedString("composer.quote.remove", comment: ""), for: .normal)
        quoteDeletedRemoveButton.setTitleColor(BearyColors.ink, for: .normal)
        // 按钮普查：裸 13pt 改 scaledFont，跟随系统字号。
        quoteDeletedRemoveButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13)) // beary-lint: allow
        quoteDeletedRemoveButton.titleLabel?.adjustsFontForContentSizeCategory = true
        quoteDeletedRemoveButton.addTarget(self, action: #selector(didTapRemoveQuote), for: .touchUpInside)
        quoteDeletedRemoveButton.bearyAddPressFeedback()
        quoteDeletedRow.addArrangedSubview(quoteDeletedLabel)
        let deletedSpacer = UIView()
        quoteDeletedRow.addArrangedSubview(deletedSpacer)
        quoteDeletedRow.addArrangedSubview(quoteDeletedRemoveButton)
        BearyMotion.setHidden(true, on: quoteDeletedRow)
        // 暂时看不到行（B6，已删行同款布局）：灰字 + “移除”钮，默认隐藏；见 refreshQuoteSection。
        quoteUnavailableRow.axis = .horizontal
        quoteUnavailableRow.spacing = BearySpace.sm // beary-lint: allow
        quoteUnavailableRow.alignment = .center
        quoteUnavailableRow.isLayoutMarginsRelativeArrangement = true
        quoteUnavailableRow.layoutMargins = UIEdgeInsets(top: 16, left: 2, bottom: 14, right: 2) // beary-lint: allow
        quoteUnavailableLabel.text = NSLocalizedString("composer.quote.unavailable", comment: "")
        quoteUnavailableLabel.font = BearyDynamicType.secondaryFont()
        quoteUnavailableLabel.adjustsFontForContentSizeCategory = true
        quoteUnavailableLabel.textColor = BearyColors.gray
        quoteUnavailableRemoveButton.setTitle(NSLocalizedString("composer.quote.remove", comment: ""), for: .normal)
        quoteUnavailableRemoveButton.setTitleColor(BearyColors.ink, for: .normal)
        quoteUnavailableRemoveButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13)) // beary-lint: allow
        quoteUnavailableRemoveButton.titleLabel?.adjustsFontForContentSizeCategory = true
        quoteUnavailableRemoveButton.addTarget(self, action: #selector(didTapRemoveQuote), for: .touchUpInside)
        quoteUnavailableRemoveButton.bearyAddPressFeedback()
        quoteUnavailableRow.addArrangedSubview(quoteUnavailableLabel)
        let unavailableSpacer = UIView()
        quoteUnavailableRow.addArrangedSubview(unavailableSpacer)
        quoteUnavailableRow.addArrangedSubview(quoteUnavailableRemoveButton)
        BearyMotion.setHidden(true, on: quoteUnavailableRow)
        // 补拉失败行（已删行同款布局）：灰字 + “重试”钮，默认隐藏；见 refreshQuoteSection。
        quoteFetchFailedRow.axis = .horizontal
        quoteFetchFailedRow.spacing = BearySpace.sm // beary-lint: allow
        quoteFetchFailedRow.alignment = .center
        quoteFetchFailedRow.isLayoutMarginsRelativeArrangement = true
        quoteFetchFailedRow.layoutMargins = UIEdgeInsets(top: 16, left: 2, bottom: 14, right: 2) // beary-lint: allow
        quoteFetchFailedLabel.text = NSLocalizedString("composer.quote.load_failed", comment: "")
        quoteFetchFailedLabel.font = BearyDynamicType.secondaryFont()
        quoteFetchFailedLabel.adjustsFontForContentSizeCategory = true
        quoteFetchFailedLabel.textColor = BearyColors.gray
        quoteFetchFailedRetryButton.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
        quoteFetchFailedRetryButton.setTitleColor(BearyColors.ink, for: .normal)
        quoteFetchFailedRetryButton.titleLabel?.font = BearyDynamicType.captionFont()
        quoteFetchFailedRetryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        quoteFetchFailedRetryButton.addTarget(self, action: #selector(didTapRetryEditQuoteFetch), for: .touchUpInside)
        quoteFetchFailedRetryButton.bearyAddPressFeedback()
        quoteFetchFailedRow.addArrangedSubview(quoteFetchFailedLabel)
        let fetchFailedSpacer = UIView()
        quoteFetchFailedRow.addArrangedSubview(fetchFailedSpacer)
        quoteFetchFailedRow.addArrangedSubview(quoteFetchFailedRetryButton)
        BearyMotion.setHidden(true, on: quoteFetchFailedRow)
        // 引用区放图片块后面（2026-11-27 Li 定：图片是自己的内容在前，引用是外部的在后，
        // 与发布后卡片顺序一致——卡片栈：标题、正文、图片、九宫格、引用卡、定位、标签）。
        // 改以图片块定位插入点，不依赖固定下标；图片块不在栈内时兜底追加。
        if let imageIndex = contentStack.arrangedSubviews.firstIndex(of: imageScrollView) {
            contentStack.insertArrangedSubview(quoteSection, at: imageIndex + 1)
        } else {
            contentStack.addArrangedSubview(quoteSection)
        }
        quoteSection.addArrangedSubview(quoteCardWrap)
        quoteSection.addArrangedSubview(quoteDeletedRow)
        quoteSection.addArrangedSubview(quoteUnavailableRow)
        quoteSection.addArrangedSubview(quoteFetchFailedRow)
        quoteCardWrap.addSubview(quoteCard)
        quoteCardWrap.addSubview(quoteCardRemoveButton)
        NSLayoutConstraint.activate([
            quoteCard.topAnchor.constraint(equalTo: quoteCardWrap.topAnchor),
            quoteCard.leadingAnchor.constraint(equalTo: quoteCardWrap.leadingAnchor),
            // 卡全宽，× 叠卡内右上（44 热区全收进卡内，与图片删除叉同款）。
            quoteCard.trailingAnchor.constraint(equalTo: quoteCardWrap.trailingAnchor),
            quoteCard.bottomAnchor.constraint(equalTo: quoteCardWrap.bottomAnchor),
            quoteCardRemoveButton.topAnchor.constraint(equalTo: quoteCardWrap.topAnchor),
            quoteCardRemoveButton.trailingAnchor.constraint(equalTo: quoteCardWrap.trailingAnchor),
            quoteCardRemoveButton.widthAnchor.constraint(equalToConstant: 44),
            quoteCardRemoveButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        refreshQuoteSection()
        // 卡片在标题与正文之间：卡后留 12pt（与正文后间距同节奏），不贴正文。
        contentStack.setCustomSpacing(12, after: quoteSection)
    }

    /// 引用区状态：stack 内的隐藏项高塌掉，但区后自定义间距不塌
    /// （见 applyQuoteSectionVisibility），空区时须把间距归 0，
    /// 否则正文被多顶下 12pt（2026-11-22 纵向位置修）。
    /// 新建未选 → 挑按钮；新建已选 → 共享卡 + 卡内右上 × 圆（与图片删除叉同款，点即清除引用）；
    /// 编辑 → 锁定的共享卡（面板入口锁定，× 仍可删）或都不显示。
    /// 共享卡口径变化（相对原自绘卡）：正文 13.5 且最多 3 行（原不限行 16.5）、
    /// 图条 42（原 118）、日期走共享卡 feedTimeString（原 BearyText.timeString）。
    func refreshQuoteSection() {
        let quote = isEditMode ? lockedQuote : selectedQuote
        // C6：编辑模式引用可改可删（有引用露共享卡 + ×，无引用则本区塌掉）；
        // 引用改走工具栏引用钮；@ 改走工具栏 @ 钮。
        // 先算目标显隐、卡先 configure 再亮起：旧写法先 setHidden(false) 起动画、
        // 后 configure 改卡高，高度变化落在动画块外、下一帧布局直接跳到新高。
        var showCard = false
        var showDeleted = false
        var showUnavailable = false
        var showFetchFailed = false
        if let shown = quote {
            if shown.isDeleted {
                // 已删态：不画共享卡（无作者/正文/图片可信），只留灰字行 + “移除”钮；
                // 已删引用仍占槽位（清除后才可经工具栏引用钮再选）。
                showDeleted = true
            } else if shown.isUnavailable || shown.isPendingVerification {
                // B6 暂时看不到 / 审计 26-2 未验权占位：不画共享卡（旧预览正文/缩略图
                // 不渲染），只留灰字行 + “移除”钮；isUnavailable 是旧预览已清，
                // isPendingVerification 是快照未验权（旧正文/缩略图在内存里、验权
                // 通过前不显示，验权失败也不误判丢失）；两种态引用 ID 都仍占槽位
                // （清除后才可经工具栏引用钮再选；下次恢复重新校验，可恢复）。
                showUnavailable = true
            } else {
                showCard = true
                // 审计 26-2：allowThumbs 不再恒 true——与列表/详情同门（D8c）：
                // 只当来源公开或本人时出图；非公开的引用不再出旧缩略图。未验权快照到不了这里（占位分支先返回）。
                quoteCard.configure(authorName: shown.authorName ?? "", authorAvatar: shown.authorAvatar, content: shown.content, images: shown.images, dims: shown.imgDims, createdAt: shown.createdAt, allowThumbs: shown.isPublic == true || shown.isMine == true || shown.authorId == SessionManager.localAccountId, authorHandle: shown.authorHandle, sourceTappable: false, quoteId: shown.entryId)
            }
        } else {
            // 补拉失败态（lockedQuote 尚未回填）才露失败行；在途时暂隐防重复点按，
            // 非失败态（新建未选 / 编辑已删引用已清）本行塌掉不留空位。
            showFetchFailed = editQuoteFetchFailed && !editQuoteFetchInFlight
        }
        applyQuoteSectionVisibility(card: showCard, deleted: showDeleted, unavailable: showUnavailable, fetchFailed: showFetchFailed)
        updatePreferredContentSize()
    }

    /// 引用区高度生长／收起＋淡入（预览②落位，2026-12-15）：选引用落卡、
    /// 点 × 移除、编辑补拉／验权回包、已删／不可见状态行互换，全走同一时钟——
    /// 四行显隐、区后 12pt 间距、正文区高度（撑满口径下卡高多少正文矮多少，
    /// 见 updateTextViewHeight）同在 normal 动画块里 layoutIfNeeded，下方
    /// 元信息／标签行随之平滑让位，不再间距与正文高在动画外瞬跳。
    /// 旧写法四行各调 BearyMotion.setHidden（micro）＋ defer 里改间距／正文高，
    /// 三个时钟对不齐；此处收成一个，不改面板内四态的 setHidden 口径。
    /// 减动效／未进窗口（建视图、编辑初载）直设终值；快速连点移除／重选靠
    /// beginFromCurrentState 从当前帧接续，终态以最后一次调用为准：
    /// 完成回调只复位仍隐藏行的 alpha，被新动画接管的行不碰。
    /// 键盘升起时移除／回包：正文帧变矮可能把光标挤出可视区，动画落定后
    /// 若正文仍是第一响应者把选区滚回可见（已可见时为 no-op，不动外层偏移、
    /// 不与键盘 inset 逻辑抢滚动）。
    func applyQuoteSectionVisibility(card: Bool, deleted: Bool, unavailable: Bool, fetchFailed: Bool) {
        let rows: [(view: UIView, visible: Bool)] = [
            (quoteCardWrap, card),
            (quoteDeletedRow, deleted),
            (quoteUnavailableRow, unavailable),
            (quoteFetchFailedRow, fetchFailed),
        ]
        let sectionVisible = card || deleted || unavailable || fetchFailed
        // 2026-11-22 纵向位置修（问题 A）：引用区插在图片块后面（见 buildQuoteSection），
        // 无引用时四行全藏、区高塌为 0，但 setCustomSpacing(12, after: quoteSection) 的 12pt
        // 仍照算——UIStackView 里塌掉的 arranged 子项两侧间距照算，下面的内容被多顶下 12pt
        // （旧位置 134 实测：标题分隔线→正文首行 36pt，设计值约 24pt）。
        // 故区空时间距归 0、有内容时才留 12；与显隐同动画块，间距随高度一起长／收。
        let applySpacing = { [self] in
            contentStack.setCustomSpacing(sectionVisible ? 12 : 0, after: quoteSection)
            // 引用卡/状态行显隐改内容栈高（选引用、清引用、删引用、验权回包都走这里）：
            // 正文高按旧 othersHeight 滞留，底部留空；与显隐同块重算才同时钟让位。
            updateTextViewHeight()
        }
        let applyLayout = { [self] in
            for row in rows {
                row.view.isHidden = !row.visible
                row.view.alpha = row.visible ? 1 : 0
            }
            applySpacing()
        }
        // 同态重复 refresh（回包重刷、trait 变化等）不重播动画、也不碰
        // alpha，只补间距／正文高；显隐真变才走高度生长。
        let visibilityChanged = rows.contains { $0.view.isHidden == $0.visible }
        guard BearyMotion.animated(true), view.window != nil, visibilityChanged else {
            if visibilityChanged {
                applyLayout()
                for row in rows { row.view.alpha = 1 }
            } else {
                applySpacing()
            }
            return
        }
        // 新亮起的行从透明起淡；已在屏／正淡出的行不预置 alpha
        // （动画外改 alpha 会 snap 呈现帧），靠 beginFromCurrentState 接续。
        for row in rows where row.visible && row.view.isHidden && row.view.alpha == 1 {
            row.view.alpha = 0
        }
        // 移除行先快照再藏：旧写法卡先消失、空白高度再缩；
        // 快照叠层同钟淡出，高度照常收起，不留空缩。
        var outgoingSnapshots: [UIView] = []
        for row in rows where !row.visible && !row.view.isHidden {
            if let snapshot = row.view.snapshotView(afterScreenUpdates: false) {
                snapshot.frame = row.view.convert(row.view.bounds, to: view)
                snapshot.isUserInteractionEnabled = false
                view.addSubview(snapshot)
                outgoingSnapshots.append(snapshot)
            }
        }
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: { [self] in
            applyLayout()
            contentStack.layoutIfNeeded()
            for snapshot in outgoingSnapshots { snapshot.alpha = 0 }
        }, completion: { [weak self] finished in
            for snapshot in outgoingSnapshots { snapshot.removeFromSuperview() }
            guard let self = self else { return }
            // 隐藏行 alpha 复位 1，下次亮起由上方逻辑重新置 0 起淡。只在
            // 本段完整播完时复位：被打断时新动画已接管，动画外改 alpha
            // 会把呈现帧 snap 回 1；未复位的隐藏行下次亮起走动画块内
            // alpha 0→1 同样淡入，不依赖复位。
            if finished {
                for row in rows where row.view.isHidden {
                    row.view.alpha = 1
                }
            }
            if finished, self.textView.isFirstResponder {
                self.textView.scrollRangeToVisible(self.textView.selectedRange)
            }
        })
    }

    /// C1：引用入口为工具栏引用钮（见 didTapQuoteTool）与时间线卡片右滑「引用」（见 presetQuote）；正文中部挑钮已删。

    /// lite 卡右上 × / 已删行“移除”：清除已选引用（网页 quoteChipX 口径；C6：编辑模式
    /// 同样可删，PUT 时 lockedQuote 为空即清旧引用；新建模式清除后立即落盘）。
    @objc func didTapRemoveQuote() {
        if isEditMode {
            lockedQuote = nil
            editQuoteClearedByUser = true
            clearPendingCheckpointQuoteRetry()
        } else {
            selectedQuote = nil
            saveDraftNow()
        }
        refreshQuoteSection()
        updatePublishState()
    }

    // MARK: - 引用面板 qp-mode（网页 qpEnterMode/qpExitMode 同款整编形态：

    // 打开时只留面板、发布钮隐藏、取消变“返回”只退面板、进出保存/恢复滚动位置）

    func buildQuotePanel() {
        quotePanel.translatesAutoresizingMaskIntoConstraints = false
        quotePanelSpinner.translatesAutoresizingMaskIntoConstraints = false
        quotePanelLoadingLabel.translatesAutoresizingMaskIntoConstraints = false
        quotePanelLoadingLabel.font = BearyDynamicType.secondaryFont()
        quotePanelLoadingLabel.adjustsFontForContentSizeCategory = true
        quotePanelLoadingLabel.textColor = BearyColors.gray
        quotePanelLoadingLabel.textAlignment = .center
        quotePanelLoadingLabel.numberOfLines = 0
        quotePanelLoadingLabel.text = NSLocalizedString("composer.quote.loading_candidates", comment: "")
        BearyMotion.setHidden(true, on: quotePanelLoadingLabel)
        quotePanelEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        // 第一轮 11：裸 15pt 改 scaledFont，跟随系统字号（重试钮同口径）。
        quotePanelEmptyLabel.font = BearyDynamicType.secondaryFont()
        quotePanelEmptyLabel.adjustsFontForContentSizeCategory = true
        quotePanelEmptyLabel.textColor = BearyColors.gray
        quotePanelEmptyLabel.textAlignment = .center
        quotePanelEmptyLabel.numberOfLines = 0
        quotePanelEmptyLabel.text = NSLocalizedString("composer.quote.no_candidates", comment: "")
        BearyMotion.setHidden(true, on: quotePanelEmptyLabel)
        quotePanelRetryButton.translatesAutoresizingMaskIntoConstraints = false
        quotePanelRetryButton.setTitle(NSLocalizedString("common.load_failed", comment: ""), for: .normal)
        quotePanelRetryButton.setTitleColor(BearyColors.ink, for: .normal)
        // 按钮普查：裸 15pt 改 scaledFont，跟随系统字号。
        quotePanelRetryButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        quotePanelRetryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        BearyMotion.setHidden(true, on: quotePanelRetryButton)
        quotePanelRetryButton.addTarget(self, action: #selector(didTapQuotePanelRetry), for: .touchUpInside)
        quotePanelRetryButton.bearyAddPressFeedback()
        // 审计 R9 A：三态（加载／空／失败）收进互斥状态容器——容器纵向参与
        // 布局，有数据时行栈撑高、三态时状态容器撑高，不再各自绝对定位；
        // 转圈只在加载态出现（stopSpinning 只置 alpha 不藏视图，包一层按
        // 加载文案显隐收起，停转后不占 20pt 高）。
        quotePanelStateStack.translatesAutoresizingMaskIntoConstraints = false
        quotePanelStateStack.axis = .vertical
        quotePanelStateStack.alignment = .fill
        quotePanelStateStack.spacing = BearySpace.sm // beary-lint: allow
        quotePanelStateStack.isHidden = true
        quotePanelSpinnerWrap.translatesAutoresizingMaskIntoConstraints = false
        quotePanelRows.translatesAutoresizingMaskIntoConstraints = false
        quotePanelRows.axis = .vertical
        quotePanelRows.spacing = 0
        // 列表栈与面板同一面背板：面板已搬进系统底 sheet（通顶底 sheet），
        // sheet 按 2026-11-25 Li 定走无色液态玻璃（BearySystemSheet 铺的
        // systemUltraThinMaterial）；列表栈与面板一律透明，整弹只露同一层玻璃，
        // 不再各铺 surface1、与 sheet 顶区拼色。行底同理见 renderQuotePanelRows。
        quotePanelRows.backgroundColor = .clear
        quotePanelSectionLabel.translatesAutoresizingMaskIntoConstraints = false
        quotePanelSectionLabel.font = BearyDynamicType.secondaryFont()
        quotePanelSectionLabel.adjustsFontForContentSizeCategory = true
        quotePanelSectionLabel.textColor = BearyColors.gray
        quotePanelSectionLabel.text = NSLocalizedString("composer.quote.recent_label", comment: "")
        contentStack.addArrangedSubview(quotePanel)
        // 通顶底 sheet：记下面板在内容栈里的原位置，关闭时插回此处。
        quotePanelStackIndex = contentStack.arrangedSubviews.firstIndex(of: quotePanel) ?? 0
        quotePanel.addSubview(quotePanelSectionLabel)
        quotePanel.addSubview(quotePanelRows)
        quotePanel.addSubview(quotePanelStateStack)
        quotePanelStateStack.addArrangedSubview(quotePanelSpinnerWrap)
        quotePanelSpinnerWrap.addSubview(quotePanelSpinner)
        quotePanelStateStack.addArrangedSubview(quotePanelLoadingLabel)
        quotePanelStateStack.addArrangedSubview(quotePanelEmptyLabel)
        quotePanelStateStack.addArrangedSubview(quotePanelRetryButton)
        quotePanelRowsBottomConstraint = quotePanelRows.bottomAnchor.constraint(equalTo: quotePanel.bottomAnchor)
        quotePanelStateTopToPanelConstraint = quotePanelStateStack.topAnchor.constraint(equalTo: quotePanel.topAnchor, constant: 16)
        quotePanelStateTopToRowsConstraint = quotePanelStateStack.topAnchor.constraint(equalTo: quotePanelRows.bottomAnchor, constant: 12)
        quotePanelStateBottomConstraint = quotePanelStateStack.bottomAnchor.constraint(equalTo: quotePanel.bottomAnchor, constant: -16)
        NSLayoutConstraint.activate([
            // 2026-10-29 第 26 项：列表顶贴导航栏、无顶隙——tab 条顶距面板顶 0
            //（原 10）、行顶距 tab 条底 0（原 4）；左右 16 仍由 contentStack 边距提供，
            // 容器在面板内居中（网页 qp-seg justify-content:center）。
            quotePanelSpinner.centerXAnchor.constraint(equalTo: quotePanelSpinnerWrap.centerXAnchor),
            quotePanelSpinner.centerYAnchor.constraint(equalTo: quotePanelSpinnerWrap.centerYAnchor),
            quotePanelSpinner.widthAnchor.constraint(equalToConstant: 20),
            quotePanelSpinner.heightAnchor.constraint(equalToConstant: 20),
            quotePanelSpinnerWrap.heightAnchor.constraint(equalToConstant: 20),
            // 审计 R9 A：重试钮实高 44pt——命中区完整落在按钮自身 bounds
            // 内，不靠 point(inside:) 外扩越过面板底。
            quotePanelRetryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            quotePanelSectionLabel.topAnchor.constraint(equalTo: quotePanel.topAnchor, constant: 8),
            quotePanelSectionLabel.leadingAnchor.constraint(equalTo: quotePanel.leadingAnchor, constant: 16),
            quotePanelSectionLabel.trailingAnchor.constraint(lessThanOrEqualTo: quotePanel.trailingAnchor, constant: -16),
            quotePanelRows.topAnchor.constraint(equalTo: quotePanelSectionLabel.bottomAnchor, constant: 4),
            quotePanelRows.leadingAnchor.constraint(equalTo: quotePanel.leadingAnchor),
            quotePanelRows.trailingAnchor.constraint(equalTo: quotePanel.trailingAnchor),
            quotePanelStateStack.leadingAnchor.constraint(equalTo: quotePanel.leadingAnchor),
            quotePanelStateStack.trailingAnchor.constraint(equalTo: quotePanel.trailingAnchor),
        ])
        quotePanelRowsBottomConstraint?.isActive = true
        quotePanelStateTopToPanelConstraint?.isActive = true
        // 审计 R9 A：面板不再让三态提示画在 0 高容器外——内容全部收进
        // 有高度的容器内，溢出直接裁掉。
        quotePanel.clipsToBounds = true
        // 引用面板背板透明（2026-11-25 Li 定：底部弹窗走无色液态玻璃）：
        // 面板已搬进系统底 sheet，底色由 BearySystemSheet 的无色玻璃背板提供；
        // 2026-11-17 定的 surface1 是面板还在页内时的口径，搬进 sheet 后作废，
        // 再铺实色会把玻璃盖住、与 sheet 顶区拼色。tab 条仍为独立控制行、未动。
        quotePanel.backgroundColor = .clear
        quotePanel.isHidden = true
        // 面板关着（isHidden）时 16pt 间距照算，底部多一段空；藏起来归 0（同 refreshQuoteSection 口径）。
        contentStack.setCustomSpacing(quotePanel.isHidden ? 0 : 16, after: quotePanel)
    }

    /// 审计 R9 A：状态容器与行栈互斥撑高——任一状态可见时状态容器参与
    /// 纵向布局（底锚面板底）；有缓存行又有失败态时状态区落到行下方，
    /// 不覆盖行；无状态时只留行栈撑高。凡改动三态显隐处都要调一次。
    func refreshQuotePanelStateLayout() {
        let loadingVisible = !quotePanelLoadingLabel.isHidden
        BearyMotion.setHidden(!loadingVisible, on: quotePanelSpinnerWrap)
        let stateVisible = loadingVisible || !quotePanelEmptyLabel.isHidden || !quotePanelRetryButton.isHidden
        BearyMotion.setHidden(!stateVisible, on: quotePanelStateStack)
        let hasRows = !quotePanelRows.arrangedSubviews.isEmpty
        // 约束切换与状态栈淡入同时钟（micro）：旧写法约束在动画外瞬切，
        // 加载→空／失败／列表时状态区高度先跳、淡入随后；现约束改动走
        // layout 动画，面板内高度平滑生长／收起。未进窗口（建面板、关面板
        // 卸载后）BearyMotion.layout 直设终值，不播。行列表本身的错峰
        // 入场（renderQuotePanelRows）不动，滚动区内容高随行落栈更新。
        BearyMotion.layout(quotePanel, duration: BearyMotion.micro) {
            quotePanelStateBottomConstraint?.isActive = stateVisible
            quotePanelStateTopToPanelConstraint?.isActive = stateVisible && !hasRows
            quotePanelStateTopToRowsConstraint?.isActive = stateVisible && hasRows
            quotePanelRowsBottomConstraint?.isActive = !(stateVisible && hasRows)
        }
    }

    /// 选择引用现为通顶底部弹窗（2026-11-17 Li 定：内嵌面板改底 sheet）：
    /// 内容（行列表＋加载/空态/重试）仍是编辑器自有的 quotePanel 视图，打开时装进 BearyQuoteSheetViewController 呈现，
    /// 关闭时搬回原位；行渲染／加载／选行逻辑全不动。编辑器 chrome 不再因
    /// 面板开关而隐藏／恢复（旧 qp-mode 整编态已删）；标题不再改“选择引用”
    ///（sheet 自带标题）。#1756 的内嵌面板开关动画随呈现方式走 sheet 转场，
    /// 合入变基时再对。编辑模式同样可用（C6），不再早退。
    /// completion 仅关闭路用：选引用后等 sheet 退场完再 refreshQuoteSection，
    /// 引用卡高度生长发生在编辑器已露面时（预览②），不在 sheet 底下播完；
    /// 已关／转场中早退时也回调，调用方的落位刷新不丢。
    func setQuotePanelOpen(_ open: Bool, completion: (() -> Void)? = nil) {
        if open == quotePanelOpen {
            completion?()
            return
        }
        if quoteSheetTransitioning {
            completion?()
            return
        }
        if open {
            guard presentedViewController == nil else { return }
            // 审计 P2-24：面板新开时入场键集清零（关闭重开再播）。
            quotePanelAnimatedRowKeys.removeAll()
            quoteSheetEntranceSettled = false
            view.endEditing(true)
            // 天气 callout 与定位 popover 在 #1985 已删（天气自动显示、
            // 定位走底 sheet，受 presentedViewController == nil 守卫），无可收。
            quotePanelSearchQuery = ""
            quotePanelAllEntries = nil
            quotePanelCachedEntries = nil
            quotePanelSearchHits = []
            quotePanelRenderedLimit = 50
            let sheet = BearyQuoteSheetViewController()
            sheet.onRequestClose = { [weak self] in self?.setQuotePanelOpen(false) }
            sheet.onSearchChanged = { [weak self] query in self?.quotePanelSearchChanged(query) }
            sheet.onLoadMore = { [weak self] in self?.loadMoreQuoteSearchResults() }
            sheet.loadViewIfNeeded()
            installQuotePanel(into: sheet)
            quoteSheet = sheet
            quotePanelOpen = true
            quoteSheetTransitioning = true
            // 系统 sheet 呈现（见 BearySystemSheet）：present 即置 presentedViewController，
            // 重入仍由上方守卫挡住，在途标记随即清掉。
            BearySystemSheet.present(sheet, from: self) { [weak self] in
                self?.quoteSheetEntranceSettled = true
            }
            quoteSheetTransitioning = false
            loadQuotePanelTab()
        } else {
            quotePanelOpen = false
            // 录屏批 (b/e) 同款：关闭即停转圈、藏加载文案（在途请求的回包另有面板守卫，
            // 不会把转圈顶回已关闭的面板）。
            quotePanelSpinner.stopSpinning()
            BearyMotion.setHidden(true, on: quotePanelLoadingLabel)
            refreshQuotePanelStateLayout()
            // 面板关闭：行天气播放器停播摘掉（isHidden 不离窗，播放器自身不停）。
            clearQuoteWeatherEmotes()
            guard let sheet = quoteSheet else {
                quoteSheetTransitioning = false
                completion?()
                return
            }
            quoteSheetTransitioning = true
            if sheet.presentingViewController == nil {
                // 系统手势／点外已关掉 sheet（didDismiss 已回编辑器）：无须再 dismiss，直接卸载。
                uninstallQuotePanelFromSheet()
                quoteSheet = nil
                quoteSheetTransitioning = false
                completion?()
                return
            }
            sheet.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                self?.uninstallQuotePanelFromSheet()
                self?.quoteSheet = nil
                self?.quoteSheetTransitioning = false
                completion?()
            }
        }
    }

    /// 打开：把 quotePanel 装进 sheet 的面板滚动区；视图内部约束不动
    /// （面板在内容栈里的位置记下，关闭时原样搬回）。
    /// 2026-12-06 本地优先收窄：tab 条已删（赞过／收藏 tab 随社交死），
    /// 面板只列本人日记，不再装 tab 条进 sheet。
    func installQuotePanel(into sheet: BearyQuoteSheetViewController) {
        // 面板：从内容栈摘下，挂进 sheet 滚动区（宽跟滚动区走，高由行／状态内在高定）。
        quotePanelStackIndex = contentStack.arrangedSubviews.firstIndex(of: quotePanel) ?? quotePanelStackIndex
        contentStack.removeArrangedSubview(quotePanel)
        quotePanel.removeFromSuperview()
        quotePanel.isHidden = false
        sheet.panelScrollView.addSubview(quotePanel)
        quotePanel.translatesAutoresizingMaskIntoConstraints = false
        quotePanelSheetConstraints = [
            quotePanel.topAnchor.constraint(equalTo: sheet.panelScrollView.contentLayoutGuide.topAnchor),
            quotePanel.leadingAnchor.constraint(equalTo: sheet.panelScrollView.contentLayoutGuide.leadingAnchor),
            quotePanel.trailingAnchor.constraint(equalTo: sheet.panelScrollView.contentLayoutGuide.trailingAnchor),
            quotePanel.bottomAnchor.constraint(equalTo: sheet.panelScrollView.contentLayoutGuide.bottomAnchor),
            quotePanel.widthAnchor.constraint(equalTo: sheet.panelScrollView.frameLayoutGuide.widthAnchor),
        ]
        NSLayoutConstraint.activate(quotePanelSheetConstraints)
    }

    /// 关闭完成：把面板搬回编辑器原位（插回内容栈原位置、栈间距补回、
    /// 隐藏），sheet 实例随后丢弃。
    func uninstallQuotePanelFromSheet() {
        NSLayoutConstraint.deactivate(quotePanelSheetConstraints)
        quotePanelSheetConstraints = []
        quotePanel.removeFromSuperview()
        quotePanel.isHidden = true
        contentStack.insertArrangedSubview(quotePanel, at: min(quotePanelStackIndex, contentStack.arrangedSubviews.count))
        // 面板已关回栈里仍是隐藏态，16pt 间距照算即底部多一段空；藏起来归 0（同 buildQuotePanel）。
        contentStack.setCustomSpacing(quotePanel.isHidden ? 0 : 16, after: quotePanel)
    }

    /// C1：scrollView 底锚——准备发布行已删，滚动区底恒锚选择条顶
    /// （条高恒为 0，即工具栏顶）。
    func updateScrollBottomAnchoring() {
        scrollBottomToStripConstraint?.isActive = true
        scrollBottomToViewConstraint?.isActive = false
    }








    /// A retained menu action or nested create sheet may outlive its
    /// original account or the document that was displayed when it opened.
    private struct BookMenuOwner: Equatable {
        let accountId: Int?
        let authEpoch: Int
        let sessionGeneration: Int
        let documentGeneration: Int
        let entryId: String?
    }

    private func currentBookMenuOwner() -> BookMenuOwner {
        BookMenuOwner(accountId: currentAccountIdForPublish(),
                      authEpoch: SessionManager.shared.currentAuthEpoch,
                      sessionGeneration: SessionManager.shared.currentSessionGeneration,
                      documentGeneration: draftDocumentIdentity.generation,
                      entryId: editingEntry?.id)
    }

    private func canAcceptBookSelection(owner: BookMenuOwner) -> Bool {
        guard viewIfLoaded?.window != nil, !isBeingDismissed,
              !isClosing, !isPublishing, !isDraftExitSaving, !editOriginFrozen,
              !isPublishOriginMismatch(), !isEditOriginMismatch() else { return false }
        // This provider is uncached, so reopening the menu takes a new
        // scope and selected checkmark without a throwaway first tap.
        guard owner == currentBookMenuOwner() else { return false }
        return true
    }

    /// User selections only: restoration/default loading keeps using the raw
    /// selectedBookId setter (marks identity, never starts autosave).
    private func commitUserBookSelection(_ bookId: String?, owner: BookMenuOwner) {
        guard canAcceptBookSelection(owner: owner) else { return }
        guard selectedBookId != bookId else { return }
        if let bookId = bookId {
            // A deleted or unreadable book cannot be selected from an old
            // menu or an old sheet receipt.
            let accountId = SessionManager.shared.currentUser?.id ?? -1
            guard let state = BearyDiaryBookStore.completeExportState(accountId: accountId),
                  state.books.contains(where: { $0.id == bookId }) else {
                refreshBookMenu()
                return
            }
        }
        selectedBookId = bookId
        bookSelectionChanged = true
        if !isEditMode { noteLastUsedBook(bookId) }
        // The existing path writes a new draft or an edit checkpoint and
        // does not create an empty draft for a book-only selection.
        scheduleDraftSave()
        refreshBookMenu()
        updatePublishState()
    }

    /// 日记本菜单：未分类＋各本（当前本打勾）＋新建日记本；菜单随本列表重建。
    func makeBookMenu() -> UIMenu {
        // UIKit requests uncached elements at each presentation; no stale
        // scope is captured at view load or before draft restoration.
        let deferred = UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self = self else { completion([]); return }
            let owner = self.currentBookMenuOwner()
            guard self.canAcceptBookSelection(owner: owner) else { completion([]); return }
            completion(self.currentBookMenuActions(owner: owner))
        }
        return UIMenu(title: NSLocalizedString("books.title", comment: ""), children: [deferred])
    }

    private func currentBookMenuActions(owner: BookMenuOwner) -> [UIMenuElement] {
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        let books = BearyDiaryBookStore.completeExportState(accountId: accountId)?.books ?? []
        // Only project the fallback in the menu. Mutating selectedBookId here
        // would invalidate the committed draft fingerprint on a retry.
        let uncategorized = selectedBookId.map { id in
            !books.contains(where: { $0.id == id }) &&
                BearyDiaryBookStore.deletedDraftBook(accountId: accountId, bookId: id) {
                    self.canAcceptBookSelection(owner: owner)
                }
        } ?? true
        var actions: [UIMenuElement] = []
        actions.append(UIAction(title: NSLocalizedString("books.uncategorized", comment: ""), state: uncategorized ? .on : .off) { [weak self] _ in
            self?.commitUserBookSelection(nil, owner: owner)
        })
        for book in books {
            actions.append(UIAction(title: book.name, state: book.id == selectedBookId ? .on : .off) { [weak self] _ in
                self?.commitUserBookSelection(book.id, owner: owner)
            })
        }
        actions.append(UIAction(title: NSLocalizedString("books.create", comment: "")) { [weak self] _ in
            guard let self = self, self.canAcceptBookSelection(owner: owner) else { return }
            self.presentCreateBookSheet()
        })
        return actions
    }

    /// 日记本钮菜单重建：新建／删本／改名后菜单里的本列表会变，调用方在
    /// 新建 sheet 回调里调一次；选本后也调一次（打勾跟上）。
    func refreshBookMenu() {
        bookButton.menu = makeBookMenu()
    }

    /// 菜单里的新建日记本：弹新建 sheet，建好即选进这本、菜单打勾跟上。
    func presentCreateBookSheet() {
        let owner = currentBookMenuOwner()
        guard canAcceptBookSelection(owner: owner) else { return }
        // 与合集／列表新建同口径：超额弹 Plus 页，presented 非空不静默吞
        // 点按（BearySystemSheet.present 自走链顶、退场中补弹），链顶已是
        // 编辑 sheet 时才拦连点叠弹。
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        // 计数只数默认本外的本（extraBookCount），与抽屉新建同口径。
        if BearyDiaryBookStore.extraBookCount(in: BearyDiaryBookStore.loadBooks(accountId: accountId),
                                              lifeName: NSLocalizedString("books.default.life", comment: ""),
                                              workName: NSLocalizedString("books.default.work", comment: ""))
               >= BearyPlusGate.freeDiaryBookLimit,
           !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            BearyPlusGate.presentPlusPage(from: self)
            return
        }
        guard !(BearyPlusGate.topPresenter(from: self) is BearyDiaryBookEditViewController) else { return }
        let sheet = BearyDiaryBookEditViewController(book: nil)
        sheet.onSaved = { [weak self] book in
            self?.commitUserBookSelection(book.id, owner: owner)
        }
        BearySystemSheet.present(sheet, from: self)
    }

    @objc func didTapQuotePanelRetry() {
        quotePanelCachedEntries = nil
        loadQuotePanelTab()
    }

    func loadQuotePanelTab() {
        // 纯本地（2026-12-19 Li 定）：引用候选只读本地日记，有就直接
        // 显示、没有就空态，不转圈、不等服务器。原先本地为空时转圈
        // 等 fetchEntries 回包（慢网/401 等满超时），本地有篇也要先
        // 全量解码全部日文件才出首屏。现只读最近日文件凑 50 篇，
        // 后台读、主线程渲染；服务器列表不再参与（本地桶即全集）。
        guard quotePanelOpen else {
            quotePanelSpinner.stopSpinning()
            BearyMotion.setHidden(true, on: quotePanelLoadingLabel)
            return
        }
        if let cached = quotePanelCachedEntries {
            quotePanelLoading = false
            quotePanelFailed = false
            quotePanelSpinner.stopSpinning()
            BearyMotion.setHidden(true, on: quotePanelLoadingLabel)
            renderQuotePanelRows(entries: cached)
            return
        }
        quotePanelLoading = false
        quotePanelFailed = false
        quotePanelSpinner.stopSpinning()
        BearyMotion.setHidden(true, on: quotePanelLoadingLabel)
        BearyMotion.setHidden(true, on: quotePanelRetryButton)
        refreshQuotePanelStateLayout()
        quotePanelSeq += 1
        let seq = quotePanelSeq
        let selfId = editingEntry?.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let local = BearyEntrySyncStore.loadRecentVisibleEntries(
                accountId: SessionManager.localAccountId, limit: 50,
                excludingId: (selfId?.isEmpty == false) ? selfId : nil)
            DispatchQueue.main.async {
                guard let self = self, seq == self.quotePanelSeq,
                      self.quotePanelOpen else { return }
                self.quotePanelCachedEntries = local
                self.quotePanelFailed = false
                self.renderQuotePanelRows(entries: local)
            }
        }
    }

    /// 引用搜索（2026-12-20 Li 点头）：空词回最近 50 篇默认；有词搜
    /// 全部可见日记（滤暗格/上锁/排除本篇，与默认列表同口径），
    /// 标题、标签或正文命中即入选（评论不搜，与主搜索同口径），
    /// 标题命中排前、其余按新到旧取前 50 篇渲染。全量篇首次
    /// 搜索后台读一次并缓存，之后敲键只在内存过滤。
    func quotePanelSearchChanged(_ query: String) {
        guard quotePanelOpen, query != quotePanelSearchQuery else { return }
        quotePanelSearchQuery = query
        quotePanelSeq += 1
        let seq = quotePanelSeq
        if query.isEmpty {
            quotePanelSearchHits = []
            quotePanelRenderedLimit = 50
            if let cached = quotePanelCachedEntries {
                renderQuotePanelRows(entries: cached)
            } else {
                loadQuotePanelTab()
            }
            return
        }
        let selfId = editingEntry?.id
        let cachedAll = quotePanelAllEntries
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let all = cachedAll ?? BearyQuoteSearchLogic.candidates(
                from: BearyEntrySyncStore.loadReadableEntries(
                    accountId: SessionManager.localAccountId, requireCompletionMarker: false) ?? [],
                excludingId: selfId)
            // 标题／正文／标签同口径命中（过滤与高亮同为大小写＋去音符，
            // 搜得到就高亮得到；评论不搜）；标签命中在行内显标签名，见
            // renderQuotePanelRows。标题命中加权（D8）排前，同档显式
            // 新到旧排序，不依赖加载序（07 一般 8／轻微 12）。判定在纯逻辑里。
            let hits = BearyQuoteSearchLogic.hits(in: all, query: query)
            DispatchQueue.main.async {
                guard let self = self, seq == self.quotePanelSeq,
                      self.quotePanelOpen, self.quotePanelSearchQuery == query else { return }
                self.quotePanelAllEntries = all
                self.quotePanelSearchHits = hits
                self.quotePanelRenderedLimit = 50
                self.renderQuotePanelRows(entries: Array(hits.prefix(50)), totalCount: hits.count)
            }
        }
    }

    /// 关键词橙字高亮：标题/正文富文本里命中段染深橙文字档，其余不动。
    func quotePanelHighlighted(_ text: NSAttributedString) -> NSAttributedString {
        let query = quotePanelSearchQuery
        guard !query.isEmpty else { return text }
        let result = NSMutableAttributedString(attributedString: text)
        let haystack = result.string as NSString
        var range = NSRange(location: 0, length: haystack.length)
        while range.length > 0 {
            let found = haystack.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: range)
            guard found.location != NSNotFound else { break }
            result.addAttribute(.foregroundColor, value: BearyColors.deepOrangeText, range: found)
            let next = found.location + max(found.length, 1)
            range = NSRange(location: next, length: haystack.length - next)
        }
        return result
    }

    /// 面板行空态文案：面板只列本人日记，无 tab 之分。
    /// 2026-12-06 本地优先收窄：赞过／收藏 tab 已删，空态只剩这一句。
    func quotePanelEmptyText() -> String {
        if !quotePanelSearchQuery.isEmpty {
            return NSLocalizedString("search.empty.no_results.title", comment: "")
        }
        return NSLocalizedString("composer.quote.no_candidates", comment: "")
    }

    /// 面板行：完整 lite 卡（网页 diaryCardLite 同款：头像 40 + 名 + 日期 + 全文 +
    /// 118 图片条 + 天气图标；名截断优先；Plus 皇冠已按清单取消显示；iCity：无 pill）。
    /// 112：行内无动作行（无赞/收藏/分享入口），唯一点按目标是整行选引用；
    /// 头行 stack 与分隔线设不可交互、图条点按走同一选篇路径，行内不留
    /// 第二触摸目标（看不见又能点的半截热区）。
    /// 引用搜索滚动到底：再渲染下一批 50（无新控件，行自然续上）。
    func loadMoreQuoteSearchResults() {
        guard quotePanelOpen, !quotePanelSearchQuery.isEmpty,
              quotePanelRenderedLimit < quotePanelSearchHits.count else { return }
        quotePanelRenderedLimit += 50
        renderQuotePanelRows(entries: Array(quotePanelSearchHits.prefix(quotePanelRenderedLimit)),
                             totalCount: quotePanelSearchHits.count)
    }

    func renderQuotePanelRows(entries: [Entry], totalCount: Int? = nil) {
        // 第一轮 19：按 ID 复用行——旧行先按 id 建表；新列表同 id 且可见字段、
        // 选中态均未变者复用行视图（不重建、不重载图、不重播入场）；字段变了、
        // 选中态翻了、无 id 者重建；旧列表多余的行在循环后摘掉并停掉它的天气动效。
        // （缓存→网络交接、预览→网络补齐、取消选中重渲染三路都走这里。）
        // 关键词变了高亮要刷新：旧行不复用，整表重建。
        let queryChanged = quotePanelRenderedQuery != quotePanelSearchQuery
        quotePanelRenderedQuery = quotePanelSearchQuery
        if quotePanelSearchQuery.isEmpty {
            quotePanelSectionLabel.text = NSLocalizedString("composer.quote.recent_label", comment: "")
        } else {
            quotePanelSectionLabel.text = NSString.localizedStringWithFormat(
                NSLocalizedString("composer.quote.results_format", comment: "") as NSString,
                totalCount ?? entries.count) as String
        }
        BearyMotion.setHidden(entries.isEmpty, on: quotePanelSectionLabel)
        var oldRowsById: [String: (button: UIButton, entry: Entry)] = [:]
        for (index, button) in quotePanelRowButtons.enumerated() where !queryChanged && index < quotePanelRowEntries.count {
            if let id = quotePanelRowEntries[index].id {
                oldRowsById[id] = (button, quotePanelRowEntries[index])
            }
        }
        let previousButtons = quotePanelRowButtons
        quotePanelRowEntries = []
        quotePanelRowButtons = []
        // 录屏批 (e/f)：行渲染即加载结束，转圈与加载文案到此为止，不留残影。
        quotePanelSpinner.stopSpinning()
        BearyMotion.setHidden(true, on: quotePanelLoadingLabel)
        quotePanelEmptyLabel.text = quotePanelEmptyText()
        BearyMotion.setHidden(!entries.isEmpty, on: quotePanelEmptyLabel)
        BearyMotion.setHidden(!quotePanelFailed, on: quotePanelRetryButton)
        // 预览选中态（重进面板时淡橙底 + 右侧对勾；编辑态比 lockedQuote，
        // 新建态比 selectedQuote），循环内共用同一值。
        let currentSelectedQuoteId = isEditMode ? lockedQuote?.entryId : selectedQuote?.entryId
        for entry in entries {
            // 第一轮 19：同 id 行复用——可见字段与选中态均未变者只调换栈内位置，
            // 不重建、不重载图、不重播入场；字段变了、选中态翻了、无 id 者走下建行。
            let isSelectedRow = currentSelectedQuoteId != nil && entry.id == currentSelectedQuoteId
            if let id = entry.id, let old = oldRowsById[id],
               !quotePanelRowNeedsRebuild(old: old.entry, new: entry),
               old.button.isSelected == isSelectedRow {
                oldRowsById.removeValue(forKey: id)
                quotePanelRows.removeArrangedSubview(old.button)
                quotePanelRows.addArrangedSubview(old.button)
                quotePanelRowEntries.append(entry)
                quotePanelRowButtons.append(old.button)
                // 复用行底色同步刷：建行时才设底色，复用不重建；底色口径改后
                // （bg→透明）旧行须跟新口径走，否则黑底残留、与 sheet 拼色。
                old.button.backgroundColor = isSelectedRow ? BearyColors.alpha(BearyColors.ink, 0.08) : .clear
                continue
            }
            // 审计 P0-2：选择引用加卡片同款 viewer 门控——他人日记不得出全文：
            // 只显占位行、不可选（作者本人或有效公开才出全文行）。
            // 审计 26-12：仅好友档无例外——本地版面板只进本人日记，非作者非公开行
            // 一律只显占位行、不可选（fail-closed），不再走互关校验。
            // 占位主句与引用卡新口径一致（私密档“该日记已设为私密”；仅好友档走 10a 定版
            // “该日记仅好友可见”；picker 行无 published_at 可靠区分，不挂“已转”提醒句）。
            if entry.placeholder == true {
                let lockedButton = UIButton(type: .custom)
                lockedButton.translatesAutoresizingMaskIntoConstraints = false
                lockedButton.isEnabled = false
                // 占位行底色透明：与可选行一致，整列表只露同一层 sheet 玻璃。
                lockedButton.backgroundColor = .clear
                let lockedLabel = UILabel()
                lockedLabel.translatesAutoresizingMaskIntoConstraints = false
                lockedLabel.font = BearyDynamicType.secondaryFont()
                lockedLabel.adjustsFontForContentSizeCategory = true
                lockedLabel.textColor = BearyColors.gray
                lockedLabel.text = NSLocalizedString("composer.quote.private_entry", comment: "")
                let lockedSeparator = BearyDividerView.make()
                lockedButton.addSubview(lockedLabel)
                lockedButton.addSubview(lockedSeparator)
                NSLayoutConstraint.activate([
                    lockedLabel.topAnchor.constraint(equalTo: lockedButton.topAnchor, constant: 16),
                    lockedLabel.leadingAnchor.constraint(equalTo: lockedButton.leadingAnchor, constant: 16),
                    lockedLabel.trailingAnchor.constraint(equalTo: lockedButton.trailingAnchor, constant: -16),
                    lockedSeparator.topAnchor.constraint(equalTo: lockedLabel.bottomAnchor, constant: 16),
                    lockedSeparator.leadingAnchor.constraint(equalTo: lockedButton.leadingAnchor, constant: 16),
                    lockedSeparator.trailingAnchor.constraint(equalTo: lockedButton.trailingAnchor, constant: -16),
                    lockedSeparator.bottomAnchor.constraint(equalTo: lockedButton.bottomAnchor),
                ])
                quotePanelRows.addArrangedSubview(lockedButton)
                // 平行映射保持对齐（占位行无点按目标，绝不触发选择；入场动画同行）。
                quotePanelRowEntries.append(entry)
                quotePanelRowButtons.append(lockedButton)
                continue
            }
            // 预览选中态见循环顶（isSelectedRow 已算好）：选中行淡橙底 + 右侧对勾，
            // 未选行仍走页面底色。
            let rowButton = UIButton(type: .custom)
            let paper = BearyPaperFace.install(in: rowButton, id: entry.id)
            paper.alpha = isSelectedRow ? 0.45 : 0.82
            rowButton.translatesAutoresizingMaskIntoConstraints = false
            // 行底色透明：面板已在系统底 sheet 里，整列表只露同一层无色玻璃；
            // 旧口径走页面底色 bg（深色 11,11,13 近纯黑）是面板还在页内时的写法，
            // 搬进 sheet 后每行一块黑、与 sheet 顶区灰底拼色。选中行仍是 8% 墨色半透明，
            // 在玻璃上照常显选中态。日期、正文、分割线、点按行为均不动。
            rowButton.backgroundColor = isSelectedRow ? BearyColors.alpha(BearyColors.ink, 0.08) : .clear
            // 头行：标题（有才显，截断优先）+ 日期 + 天气，横向 stack。
            // 本地版引用只引自己，选篇行不显头像昵称，只留日记本身。
            let headerStack = UIStackView()
            headerStack.translatesAutoresizingMaskIntoConstraints = false
            headerStack.axis = .horizontal
            headerStack.spacing = BearySpace.sm // beary-lint: allow
            headerStack.alignment = .center
            // 112：UIStackView 默认可交互，挂在行钮里会截留标题/日期区的点按
            // （点按落到 stack 本身、行钮收不到，行内出现点按无反应的半截区）；
            // 行内唯一点按目标是选引用，故头行 stack 本身不可交互，点按透传行钮。
            headerStack.isUserInteractionEnabled = false
            if let title = entry.title?.trimmed, !title.isEmpty {
                let titleLabel = UILabel()
                titleLabel.translatesAutoresizingMaskIntoConstraints = false
                titleLabel.font = BearyDynamicType.cardTitleFont()
                titleLabel.textColor = BearyColors.ink
                // 长标题允许两行：头行栈长高、行高自适应（正文锚栈底），
                // 日期/天气抗压不变，超两行才尾截。
                titleLabel.numberOfLines = 2
                titleLabel.lineBreakMode = .byTruncatingTail
                titleLabel.attributedText = quotePanelHighlighted(NSAttributedString(
                    string: title,
                    attributes: [.font: BearyDynamicType.cardTitleFont(), .foregroundColor: BearyColors.ink]))
                titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                headerStack.addArrangedSubview(titleLabel)
            }
            // 崩溃 2（21:38 引用面板 mutuallyExclusiveConstraints）：此前这里建一个
            // isHidden=true 的皇冠图，加进横向 headerStack 后再激活 required 宽 19。
            // UIStackView 给隐藏 arranged 子项激活 required 的 'UISV-hiding' 宽 0 约束，
            // 再激活宽 19 即与系统约束互斥抛错（栈帧：直接 activate ← renderQuotePanelRows，
            // 无 UIStackView 帧，因冲突约束在 addArrangedSubview 时已激活）。
            // 皇冠按清单本就一律隐藏（零像素贡献），故直接不建该视图——资产与
            // 只删这个永不显示的视图；显式尺寸 + 隐藏入栈
            // 的组合今后也不许再出现（要藏就别入栈，要入栈就别给 required 尺寸）。
            // 22:44 订正：皇冠删后 71 包仍同栈崩，证实真因不在皇冠——是下方
            // separator 只创建未挂载（见 rowButton.addSubview(separator) 处注释）。
            let dateLabel = UILabel()
            dateLabel.translatesAutoresizingMaskIntoConstraints = false
            // 第一轮 11：裸 13pt 改 scaledFont，跟随系统字号。
            dateLabel.font = BearyDynamicType.secondaryFont()
            dateLabel.adjustsFontForContentSizeCategory = true
            dateLabel.textColor = BearyColors.gray
            dateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            if let ms = entry.createdAt {
                dateLabel.text = quoteRowDate(ms: ms, timeZone: entry.diaryTimeZone)
            } else {
                dateLabel.text = nil
            }
            headerStack.addArrangedSubview(dateLabel)
            if let weather = entry.weather {
                let weatherView = BearyIconImageView.make(
                    image: BearyWeatherLottie.image(BearyText.weatherArtwork(weather, createdAt: entry.createdAt, timeZone: entry.diaryTimeZone), pointSize: 15))
                weatherView.setContentCompressionResistancePriority(.required, for: .horizontal)
                headerStack.addArrangedSubview(weatherView)
                NSLayoutConstraint.activate([
                    weatherView.widthAnchor.constraint(equalToConstant: 15),
                    weatherView.heightAnchor.constraint(equalToConstant: 15),
                ])
                // 引用行天气图标贴动态 Lottie（底层静态图作 fallback；面板关闭／
                // 行重渲染时由 clearQuoteWeatherEmotes 统一停播摘掉）。
                if let staticImage = weatherView.image {
                    let overlay = BearyEmoteView(key: BearyText.weatherLottieKey(for: BearyText.weatherArtwork(weather, createdAt: entry.createdAt, timeZone: entry.diaryTimeZone)), animated: true, fallbackImage: staticImage, pausesForPowerState: true)
                    overlay.translatesAutoresizingMaskIntoConstraints = false
                    weatherView.image = nil
                    weatherView.addSubview(overlay)
                    NSLayoutConstraint.activate([
                        overlay.topAnchor.constraint(equalTo: weatherView.topAnchor),
                        overlay.leadingAnchor.constraint(equalTo: weatherView.leadingAnchor),
                        overlay.trailingAnchor.constraint(equalTo: weatherView.trailingAnchor),
                        overlay.bottomAnchor.constraint(equalTo: weatherView.bottomAnchor),
                    ])
                    quoteWeatherEmoteViews.append(overlay)
                }
            }
            // iCity 倒计时 pill 已废，但 112 v2 起选篇行挂状态 pill（见头行 statusPill，
            // 非倒计时）；私密与公开行此前无 pill，现按真实可见性补齐三态。
            let contentLabel = UILabel()
            contentLabel.translatesAutoresizingMaskIntoConstraints = false
            // 5A 搜索行摘录：有词时正文最多 3 行、命中段居中摘录
            // （BearySearchSnippet 与主搜索同口径）；最近列表仍全文。
            let isSearchRow = !quotePanelSearchQuery.isEmpty
            contentLabel.numberOfLines = isSearchRow ? 3 : 0
            contentLabel.lineBreakMode = isSearchRow ? .byTruncatingTail : .byWordWrapping
            contentLabel.font = BearyDynamicType.diaryBodyFont()
            contentLabel.textColor = BearyColors.ink
            let panelParagraph = NSMutableParagraphStyle()
            panelParagraph.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
            // 2026-11-14 引用行表情修：此前纯文本 NSAttributedString 不解析
            // [mood:xxx] 记号，行里直接露出原文；改走卡片／详情同款共享解析器
            // BearyText.inlineAttributedText，记号转回小熊表情（节日款走 Lottie
            // 静态帧，GIF 记号按本篇 images 找回 key、首帧占位由覆盖层播动画）。
            let rowContent = isSearchRow
                ? BearySearchSnippet.snippet(for: entry.content ?? "", query: quotePanelSearchQuery, limit: 90, context: 42)
                : (entry.content ?? "")
            contentLabel.attributedText = quotePanelHighlighted(BearyText.inlineAttributedText(from: rowContent, font: BearyDynamicType.diaryBodyFont(), color: BearyColors.ink, paragraphStyle: panelParagraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images))
            // 引用行正文内联 GIF 覆盖层（卡片同款）：无本层时 [gif:] 只显首帧静图。
            let quoteRowGIFOverlay = BearyInlineGIFOverlay()
            quoteRowGIFOverlay.attach(to: contentLabel, gifKeys: entry.images ?? [])
            quotePanelRowGIFOverlays[ObjectIdentifier(rowButton)] = quoteRowGIFOverlay
            // 5A 标签命中显标签名：只显命中的标签（#名，命中段橙字），
            // 不可交互，点按透传行钮选引用。
            let matchedTags = isSearchRow
                ? (entry.tags ?? []).filter {
                    $0.range(of: quotePanelSearchQuery, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                  }
                : []
            var matchedTagsLabel: UILabel?
            if !matchedTags.isEmpty {
                let tagLabel = UILabel()
                tagLabel.translatesAutoresizingMaskIntoConstraints = false
                tagLabel.font = BearyDynamicType.secondaryFont()
                tagLabel.adjustsFontForContentSizeCategory = true
                tagLabel.textColor = BearyColors.gray
                tagLabel.numberOfLines = 1
                tagLabel.lineBreakMode = .byTruncatingTail
                tagLabel.isUserInteractionEnabled = false
                tagLabel.attributedText = quotePanelHighlighted(NSAttributedString(
                    string: matchedTags.map { "\($0)" }.joined(separator: "  "),
                    attributes: [.font: BearyDynamicType.secondaryFont(), .foregroundColor: BearyColors.gray]))
                matchedTagsLabel = tagLabel
            }
            let separator = BearyDividerView.make()
            // 112：同头行 stack——普通 UIView 默认可交互，2pt 分隔线带会截留点按；
            // 行内唯一点按目标是选引用，分隔线不可交互，点按透传行钮。
            separator.isUserInteractionEnabled = false
            rowButton.addSubview(headerStack)
            rowButton.addSubview(contentLabel)
            if let matchedTagsLabel {
                rowButton.addSubview(matchedTagsLabel)
                NSLayoutConstraint.activate([
                    matchedTagsLabel.topAnchor.constraint(equalTo: contentLabel.bottomAnchor, constant: BearySpace.xs),
                    matchedTagsLabel.leadingAnchor.constraint(equalTo: rowButton.leadingAnchor, constant: 16),
                    matchedTagsLabel.trailingAnchor.constraint(equalTo: rowButton.trailingAnchor, constant: isSelectedRow ? -48 : -16),
                ])
            }
            // 22:44 引用闪退真因：separator 此前只创建未挂载，约束却锚向 rowButton 子树，
            // 无公共祖先致 activate 在首行当场抛错（与条目内容、Plus、天气、图片全无关）；
            // 必须先挂载再激活，否则每渲染必崩。
            rowButton.addSubview(separator)
            if isSelectedRow {
                let checkView = UIView()
                checkView.translatesAutoresizingMaskIntoConstraints = false
                checkView.backgroundColor = BearyColors.ink
                checkView.layer.cornerRadius = BearyCorners.single
                checkView.layer.masksToBounds = true
                checkView.isUserInteractionEnabled = false
                // r21-A13 跟进：引用行选中徽标改官方 icon_check，不再用文字“✓”
                //（与通知复选同口径：底是 ink、对勾取反色 bg）。
                let checkImageView = BearyIconImageView.make(
                    image: BearyIconImages.image(named: "icon_check", pointSize: 14),
                    tintColor: BearyColors.bg)
                checkView.addSubview(checkImageView)
                rowButton.addSubview(checkView)
                NSLayoutConstraint.activate([
                    checkView.topAnchor.constraint(equalTo: rowButton.topAnchor, constant: 16),
                    checkView.trailingAnchor.constraint(equalTo: rowButton.trailingAnchor, constant: -16),
                    checkView.widthAnchor.constraint(equalToConstant: 24),
                    checkView.heightAnchor.constraint(equalToConstant: 24),
                    checkImageView.centerXAnchor.constraint(equalTo: checkView.centerXAnchor),
                    checkImageView.centerYAnchor.constraint(equalTo: checkView.centerYAnchor),
                ])
            }
            var lastBottomAnchor: NSLayoutYAxisAnchor = matchedTagsLabel?.bottomAnchor ?? contentLabel.bottomAnchor
            var lastBottomConstant: CGFloat = 14
            let entryImages = entry.images ?? []
            if !entryImages.isEmpty {
                let imagesScrollView = UIScrollView()
                imagesScrollView.translatesAutoresizingMaskIntoConstraints = false
                imagesScrollView.showsHorizontalScrollIndicator = false
                // 112：图条是行钮的子视图 UIScrollView，点按默认被滑条截留、
                // 落不到行钮（图区点按无反应）；补点按手势走同一选篇路径，
                // 横滑仍由 pan 手势接管，点按与滑动不冲突——行内从此只有
                // 一个点按结果：选引用，不存在第二触摸目标。
                let stripTap = UITapGestureRecognizer(target: self, action: #selector(didTapQuotePanelImageStrip(_:)))
                imagesScrollView.addGestureRecognizer(stripTap)
                let imagesStack = UIStackView()
                imagesStack.translatesAutoresizingMaskIntoConstraints = false
                imagesStack.axis = .horizontal
                imagesStack.spacing = BearySpace.sm // beary-lint: allow
                imagesStack.alignment = .center
                rowButton.addSubview(imagesScrollView)
                imagesScrollView.addSubview(imagesStack)
                for key in entryImages {
                    let imageView = UIImageView()
                    imageView.translatesAutoresizingMaskIntoConstraints = false
                    imageView.contentMode = .scaleAspectFill
                    imageView.clipsToBounds = true
                    imageView.layer.cornerRadius = BearyCorners.single
                    imageView.layer.masksToBounds = true
                    if let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                        // B3-2：面板行图与引用条同规格（高 118、宽 65–262），取上限 262。
                        imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 262 * UIScreen.main.scale)
                    }
                    imagesStack.addArrangedSubview(imageView)
                    // 高 118、宽按原图比例（网页 stripW 口径：65–262 夹取）；无尺寸时兜底 153。
                    var thumbWidth: CGFloat = 153
                    if let dims = entry.imgDims, let pair = dims[key], pair.count >= 2, pair[0] > 0, pair[1] > 0 {
                        thumbWidth = min(262, max(65, round(118 * CGFloat(pair[0]) / CGFloat(pair[1]))))
                    }
                    imageView.widthAnchor.constraint(equalToConstant: thumbWidth).isActive = true
                    imageView.heightAnchor.constraint(equalToConstant: 118).isActive = true
                }
                NSLayoutConstraint.activate([
                    imagesScrollView.topAnchor.constraint(equalTo: matchedTagsLabel?.bottomAnchor ?? contentLabel.bottomAnchor, constant: BearySpace.compactInset),
                    imagesScrollView.leadingAnchor.constraint(equalTo: rowButton.leadingAnchor, constant: 16),
                    imagesScrollView.trailingAnchor.constraint(equalTo: rowButton.trailingAnchor, constant: -16),
                    imagesScrollView.heightAnchor.constraint(equalToConstant: 118),
                    imagesStack.topAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.topAnchor),
                    imagesStack.bottomAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.bottomAnchor),
                    imagesStack.leadingAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.leadingAnchor),
                    imagesStack.trailingAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.trailingAnchor),
                    imagesStack.heightAnchor.constraint(equalTo: imagesScrollView.frameLayoutGuide.heightAnchor),
                ])
                lastBottomAnchor = imagesScrollView.bottomAnchor
                lastBottomConstant = 14
            }
            NSLayoutConstraint.activate([
                headerStack.topAnchor.constraint(equalTo: rowButton.topAnchor, constant: 16),
                headerStack.leadingAnchor.constraint(equalTo: rowButton.leadingAnchor, constant: 16),
                headerStack.trailingAnchor.constraint(lessThanOrEqualTo: rowButton.trailingAnchor, constant: isSelectedRow ? -48 : -16),
                contentLabel.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 4),
                contentLabel.leadingAnchor.constraint(equalTo: rowButton.leadingAnchor, constant: 16),
                contentLabel.trailingAnchor.constraint(equalTo: rowButton.trailingAnchor, constant: isSelectedRow ? -48 : -16),
                separator.topAnchor.constraint(equalTo: lastBottomAnchor, constant: lastBottomConstant),
                // 分隔线 leading 与正文左边缘对齐（均为 16）。
                separator.leadingAnchor.constraint(equalTo: rowButton.leadingAnchor, constant: 16),
                separator.trailingAnchor.constraint(equalTo: rowButton.trailingAnchor, constant: -16),
                // 2026-10-29 第 26 项：行间分隔线按详情页口径用 2pt（原 1pt）；
                // leading/trailing 不动。
                // 第二轮增量审计第 10 项：统一为 1pt（Li 点选）；只改高度，其余不动。
                // 全站分隔线统一 dividerHeight 0.5pt（2026-12-20 Li 定），此行随之。
                separator.bottomAnchor.constraint(equalTo: rowButton.bottomAnchor),
            ])
            rowButton.addTarget(self, action: #selector(didTapQuotePanelRow(_:)), for: .touchUpInside)
            rowButton.bearyAddPressFeedback()
            // 候选行无障碍名按「标题、正文摘要、图片数量」组成；
            // 选中态同步读屏（isSelected + .selected 特征）。
            rowButton.isSelected = isSelectedRow
            if isSelectedRow {
                rowButton.accessibilityTraits.insert(.selected)
            } else {
                rowButton.accessibilityTraits.remove(.selected)
            }
            rowButton.accessibilityLabel = quoteRowAccessibilityLabel(entry: entry, imageCount: entryImages.count)
            rowButton.accessibilityHint = NSLocalizedString("composer.quote.select_hint", comment: "")
            quotePanelRows.addArrangedSubview(rowButton)
            // 行与日记的并行映射：渲染时同步重建，点行时按按钮身份取对应日记。
            quotePanelRowEntries.append(entry)
            quotePanelRowButtons.append(rowButton)
        }
        // 第一轮 19：摘掉旧列表里多余的行（无新 id、字段变了重建、选中态翻了
        // 重建所产生的旧钮），只停掉这些行的天气动效，复用行的动效不动。
        for oldButton in previousButtons where !quotePanelRowButtons.contains(where: { $0 === oldButton }) {
            quotePanelRows.removeArrangedSubview(oldButton)
            oldButton.removeFromSuperview()
            clearQuoteWeatherEmotes(in: oldButton)
            quotePanelRowGIFOverlays[ObjectIdentifier(oldButton)]?.clear()
            quotePanelRowGIFOverlays[ObjectIdentifier(oldButton)] = nil
        }
        // M6：行入场错峰淡入＋8pt 上滑（减动效跳过；审计 P2-24：只播新 key 行——换 tab
        // 重建时已播过的行不重播，错峰序号按本轮新行动，不按绝对行号）。
        // 动效叠加修复（2026-12-21）：sheet 进场转场未落定时渲染的行
        // 只记已播、落终值随 sheet 升入，不再叠一层上浮错峰（异步
        // 读盘回包落在转场中同理）；落位后的搜索/加载更多新行照常错峰。
        if !quoteSheetEntranceSettled {
            for (index, _) in quotePanelRowButtons.enumerated() {
                let key = index < quotePanelRowEntries.count ? (quotePanelRowEntries[index].id ?? "row-\(index)") : "row-\(index)"
                quotePanelAnimatedRowKeys.insert(key)
            }
        } else if UIAccessibility.isReduceMotionEnabled == false {
            var animIndex = 0
            for (index, button) in quotePanelRowButtons.enumerated() {
                let key = index < quotePanelRowEntries.count ? (quotePanelRowEntries[index].id ?? "row-\(index)") : "row-\(index)"
                guard !quotePanelAnimatedRowKeys.contains(key) else { continue }
                quotePanelAnimatedRowKeys.insert(key)
                button.alpha = 0
                button.transform = CGAffineTransform(translationX: 0, y: 8)
                UIView.animate(withDuration: BearyMotion.normal, delay: min(Double(animIndex) * 0.03, 0.24), options: [], animations: {
                    button.alpha = 1
                    button.transform = .identity
                }, completion: nil)
                animIndex += 1
            }
        }
        // 审计 R9 A：行全部落栈后再定状态区位置——有行又有失败态时状态区
        // 落到行下方（行底约束随之停用），不覆盖行。
        refreshQuotePanelStateLayout()
        updatePreferredContentSize()
    }

    /// 第一轮 19：引用行复用判定——行渲染读到的可见字段任一不同即重建该行。
    /// （选中态另由调用处比对：行钮 isSelected 翻了也重建。）
    func quotePanelRowNeedsRebuild(old: Entry, new: Entry) -> Bool {
        old.title != new.title
            || old.content != new.content
            || old.images != new.images
            || old.imgDims != new.imgDims
            || old.weather != new.weather
            || old.tags != new.tags
            || old.createdAt != new.createdAt
            || old.visibility != new.visibility
            || old.isPublic != new.isPublic
            || old.isMine != new.isMine
    }

    /// 第一轮 19：只停掉某行内的天气动效（行复用时其余行的动效不动；
    /// 面板关闭仍走全量 clearQuoteWeatherEmotes）。
    func clearQuoteWeatherEmotes(in rowButton: UIButton) {
        var remaining: [BearyEmoteView] = []
        remaining.reserveCapacity(quoteWeatherEmoteViews.count)
        for overlay in quoteWeatherEmoteViews {
            if overlay.isDescendant(of: rowButton) {
                var weatherOverlay: BearyEmoteView? = overlay
                BearyWeatherLottie.stop(overlay: &weatherOverlay)
            } else {
                remaining.append(overlay)
            }
        }
        quoteWeatherEmoteViews = remaining
    }

    /// 112：图条点按 → 按宿主行钮走同一选篇路径（图条是 UIScrollView 子视图，
    /// 点按默认落不到行钮；横滑仍由 pan 接管，点按与滑动不冲突）。
    @objc func didTapQuotePanelImageStrip(_ gesture: UITapGestureRecognizer) {
        guard let strip = gesture.view, let rowButton = strip.superview as? UIButton else { return }
        selectQuotePanelRow(rowButton)
    }

    @objc func didTapQuotePanelRow(_ sender: UIButton) {
        selectQuotePanelRow(sender)
    }

    /// 引用行唯一点按结果：选引用。行内不挂赞/收藏/分享等任何动作入口
    /// （lite 行本来就没有动作行；头行 stack 与分隔线另设不可交互，见渲染处，
    /// 点按不再被行内子视图截留或分流）。
    func selectQuotePanelRow(_ button: UIButton) {
        var picked: Entry?
        for index in 0..<quotePanelRowButtons.count {
            if index < quotePanelRowEntries.count && quotePanelRowButtons[index] == button {
                picked = quotePanelRowEntries[index]
            }
        }
        guard let entryId = picked?.id else { return }
        // 预览“再点取消”口径：点已选中的行即取消引用、留在面板里可另选；
        // 点未选中的行仍走现行唯一路径（应用 + 关面板）。不改行内动作（行内本无赞/收藏钮）。
        let currentSelectedQuoteId = isEditMode ? lockedQuote?.entryId : selectedQuote?.entryId
        if currentSelectedQuoteId != nil && entryId == currentSelectedQuoteId {
            if isEditMode {
                lockedQuote = nil
                editQuoteClearedByUser = true
                clearPendingCheckpointQuoteRetry()
            } else {
                selectedQuote = nil
                saveDraftNow()
            }
            refreshQuoteSection()
            updatePublishState()
            if let cached = quotePanelCachedEntries {
                renderQuotePanelRows(entries: cached)
            } else {
                loadQuotePanelTab()
            }
            return
        }
        let quote = resolvedLocalQuote(quoteId: entryId)
        guard !quote.isUnavailable else { return }
        if isEditMode {
            lockedQuote = quote
            editQuoteClearedByUser = false
            clearPendingCheckpointQuoteRetry()
        } else {
            selectedQuote = quote
            // 网页选篇后 saveDraftQuiet 立即落盘，不走防抖。
            saveDraftNow()
        }
        // 落卡刷新等 sheet 退场完（见 setQuotePanelOpen completion）：
        // 高度生长在编辑器露面后播；发布态与落盘不等退场，立即更新。
        setQuotePanelOpen(false) { [weak self] in
            self?.refreshQuoteSection()
        }
        updatePublishState()
    }

    /// 时间线卡片右滑「引用」（2026-12-07 Li 定）：新建编辑器预挂指定日记为引用卡。
    /// 与工具栏引用钮选篇同款（见 selectQuotePanelRow），只差来源——不走选篇面板，
    /// 直接按整条 Entry 构造 SelectedQuote；id 或正文缺失时不挂（与选篇守卫同口径）。
    /// 调用方在 present 完成后调（见 SceneDelegate.presentComposer），此时视图已加载，
    /// refreshQuoteSection 可直接画卡；随后立即落盘，与选篇后同款。
    func presetQuote(from entry: Entry) {
        guard !isEditMode, let entryId = entry.id else { return }
        let quote = resolvedLocalQuote(quoteId: entryId)
        guard !quote.isUnavailable else { return }
        selectedQuote = quote
        saveDraftNow()
        refreshQuoteSection()
        updatePublishState()
    }

    /// 引用候选行无障碍名，按「标题、正文摘要、图片数量」顺序组成；
    /// 正文只读摘要（换行压平、前 60 字，超长截断加省略号），不全文读出；
    /// 无标题／无正文的段直接跳过，纯图片行仍有图片数。
    func quoteRowAccessibilityLabel(entry: Entry, imageCount: Int) -> String {
        var parts: [String] = []
        // 读屏不读 [mood:]/[gif:] 记号原文：心情换名、动图去掉，
        // 正文先净化再截 60 字，截断口不留半个记号。
        if let title = entry.title?.trimmed, !title.isEmpty {
            let spokenTitle = BearyText.accessibilityPlainText(title)
            if !spokenTitle.isEmpty { parts.append(spokenTitle) }
        }
        if let content = entry.content?.trimmed, !content.isEmpty {
            let flattened = content.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            let spokenBody = BearyText.accessibilityPlainText(flattened)
            if !spokenBody.isEmpty { parts.append(spokenBody.truncated(to: 60)) }
        }
        if !quotePanelSearchQuery.isEmpty {
            let matchedTags = (entry.tags ?? []).filter {
                $0.range(of: quotePanelSearchQuery, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            if !matchedTags.isEmpty {
                parts.append(matchedTags.map { "\($0)" }.joined(separator: " "))
            }
        }
        if imageCount > 0 {
            parts.append(NSString.localizedStringWithFormat(NSLocalizedString("composer.quote.image_count", comment: "") as NSString, imageCount) as String)
        }
        return parts.joined(separator: "，")
    }

    /// 面板行日期（2026-11-30 Li 定，广场外一律绝对）：一律“/”绝对日期（见 BearyVisibilityText.diaryAbsoluteTimeString）。
    /// 2026-11-21 日期完全本地化：走共享 helper，跟 App 语言；兜底沿用
    /// 原来的“/”绝对日期（不带年时分）；时区按被引篇的日记时区显示。
    func quoteRowDate(ms: Int, timeZone: TimeZone? = nil) -> String {
        if let absolute = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: ms, timeZone: timeZone) {
            return absolute
        }
        return BearyDiaryCardCell.feedTimeString(ms: ms, timeZone: timeZone)
    }
}


extension BearyComposerViewController.SelectedQuote {
    init?(visibleSource entry: Entry) {
        guard let quote = Quote(localEntry: entry),
              let id = quote.id, let content = quote.content else { return nil }
        self.init(entryId: id, content: content, createdAt: quote.createdAt,
                  authorName: quote.authorName, authorAvatar: quote.authorAvatar,
                  authorId: quote.authorId, isMine: quote.isMine, authorHandle: quote.authorHandle,
                  images: quote.images ?? [], isPublic: quote.isPublic, publishAt: entry.publishAt,
                  imgDims: quote.imgDims, isDeleted: false, visibility: quote.visibility)
    }

    static func reference(quoteId: String, deleted: Bool = false) -> Self {
        Self(entryId: quoteId, content: "", createdAt: nil, authorName: nil, authorAvatar: nil,
             authorId: nil, isMine: nil, authorHandle: nil, images: [], isPublic: nil,
             publishAt: nil, imgDims: nil, isDeleted: deleted, isUnavailable: !deleted)
    }
}
